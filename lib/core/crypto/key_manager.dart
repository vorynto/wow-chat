import 'dart:convert';
import 'package:libsignal_protocol_dart/libsignal_protocol_dart.dart';
import '../storage/encrypted_db.dart';
import '../storage/secure_store.dart';
import '../supabase/supabase_service.dart';
import '../util/async_lock.dart';
import '../config/device_id.dart';
import 'crypto_engine.dart';

/// Generates and persists the device's Signal identity + prekeys, and publishes the
/// PUBLIC half to Supabase so other users can start an X3DH session with us.
///
/// Private keys are stored only in Keystore-backed [SecureStore] and are NEVER uploaded.
class KeyManager {
  KeyManager(this._store, this._supabase);
  final SecureStore _store;
  final SupabaseService _supabase;

  static const identityKeyName = 'signal_identity_keypair';
  static const registrationIdName = 'signal_registration_id';

  static const _signedPreKeyId = 0;

  /// Idempotent, self-healing: generates the identity + prekeys on first run, and ALWAYS makes
  /// sure the public bundle is on the server. If a previous publish failed (so other users see
  /// "no registered device"), this re-publishes from the persisted keys next time it runs.
  /// One run at a time, so overlapping calls can't create two identities.
  Future<void> ensureRegistered({int oneTimeCount = 100}) =>
      _lock.run(() => _ensureRegistered(oneTimeCount));

  static final _lock = AsyncLock();

  Future<void> _ensureRegistered(int oneTimeCount) async {
    // Open the database first: if it has to be repaired, that also drops the old identity and
    // device id, which must be seen here.
    await EncryptedDb.instance();
    final deviceId = await DeviceId.get();
    final hasIdentity = (await _store.read(identityKeyName)) != null;

    if (!hasIdentity) {
      final identityKeyPair = generateIdentityKeyPair();
      final registrationId = generateRegistrationId(false);
      await _store.write(registrationIdName, registrationId.toString());
      await _store.write(identityKeyName, base64.encode(identityKeyPair.serialize()));
    }
    await CryptoEngine.instance.ensureReady(_supabase);
    final store = CryptoEngine.instance.store;
    if (!await store.containsSignedPreKey(_signedPreKeyId)) {
      // First run, or a first run that was interrupted right after saving the identity.
      await store.storeSignedPreKey(
          _signedPreKeyId, generateSignedPreKey(await loadIdentity(), _signedPreKeyId));
    }

    await _ensurePublished(deviceId: deviceId, oneTimeCount: oneTimeCount);
  }

  /// Publish the public bundle if the server has no record for this device. Safe to call on
  /// every startup; it no-ops when keys are already present.
  Future<void> _ensurePublished({required String deviceId, required int oneTimeCount}) async {
    final userId = _supabase.currentUser?.id;
    if (userId == null) return;
    final db = _supabase.client;

    final existing = await db
        .from('device_keys')
        .select('id')
        .eq('user_id', userId)
        .eq('device_id', deviceId)
        .maybeSingle();
    if (existing != null) return; // already published

    final identityKeyPair = await loadIdentity();
    final regId = int.tryParse(await _store.read(registrationIdName) ?? '') ?? generateRegistrationId(false);
    final store = CryptoEngine.instance.store;
    final signedPreKey = await store.loadSignedPreKey(_signedPreKeyId);

    // Fresh one-time prekeys for the re-publish, with a non-colliding start id.
    final start = DateTime.now().millisecondsSinceEpoch % 700000 + 1;
    final oneTimePreKeys = generatePreKeys(start, oneTimeCount);
    for (final pk in oneTimePreKeys) {
      await store.storePreKey(pk.id, pk);
    }

    await _publishBundle(
      deviceId: deviceId,
      registrationId: regId,
      identityKeyPair: identityKeyPair,
      signedPreKey: signedPreKey,
      oneTimePreKeys: oneTimePreKeys,
    );
  }

  Future<void> _publishBundle({
    required String deviceId,
    required int registrationId,
    required IdentityKeyPair identityKeyPair,
    required SignedPreKeyRecord signedPreKey,
    required List<PreKeyRecord> oneTimePreKeys,
  }) async {
    final tenantId = await _supabase.currentTenantId();
    final userId = _supabase.currentUser?.id;
    if (tenantId == null || userId == null) {
      throw StateError('Not signed in / no tenant; cannot publish keys.');
    }
    final db = _supabase.client;

    await db.from('device_keys').upsert({
      'tenant_id': tenantId,
      'user_id': userId,
      'device_id': deviceId,
      'registration_id': registrationId,
      'identity_key': base64.encode(identityKeyPair.getPublicKey().serialize()),
      'signed_prekey_id': signedPreKey.id,
      'signed_prekey_pub': base64.encode(signedPreKey.getKeyPair().publicKey.serialize()),
      'signed_prekey_sig': base64.encode(signedPreKey.signature),
    });

    final rows = oneTimePreKeys
        .map((pk) => {
              'tenant_id': tenantId,
              'user_id': userId,
              'device_id': deviceId,
              'prekey_id': pk.id,
              'prekey_pub': base64.encode(pk.getKeyPair().publicKey.serialize()),
            })
        .toList();
    await db.from('one_time_prekeys').insert(rows);
  }

  Future<IdentityKeyPair> loadIdentity() async {
    final raw = await _store.read(identityKeyName);
    if (raw == null) throw StateError('No identity key; call ensureRegistered first.');
    return IdentityKeyPair.fromSerialized(base64.decode(raw));
  }
}
