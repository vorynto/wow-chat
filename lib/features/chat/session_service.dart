import 'dart:convert';
import 'package:libsignal_protocol_dart/libsignal_protocol_dart.dart';

import '../../core/crypto/e2e_service.dart';
import '../../core/supabase/supabase_service.dart';

/// Establishes a Signal (X3DH) session with a recipient device by fetching their published
/// public prekey bundle from Supabase and processing it. One-time prekeys are consumed
/// (marked used) so each is handed out once.
class SessionService {
  SessionService(this._supabase, this._store);
  final SupabaseService _supabase;
  final SignalProtocolStore _store;

  /// Deterministic Signal address for a (user, device) pair. Must match on both sides.
  SignalProtocolAddress addressFor(String userId, String deviceId) =>
      SignalProtocolAddress(userId, deviceId.hashCode & 0x7fffffff);

  /// Ensure a session exists with [userId]'s [deviceId]. Idempotent: no-op if one exists.
  Future<SignalProtocolAddress> ensureSession(String userId, String deviceId) async {
    final address = addressFor(userId, deviceId);
    if (await _store.containsSession(address)) return address;
    // Building a session writes the same store the ratchet uses, so take the same lock.
    return E2EService.ratchetLock.run(() async {
      if (await _store.containsSession(address)) return address;
      return _buildSession(address, userId, deviceId);
    });
  }

  static const _netTimeout = Duration(seconds: 15);

  Future<SignalProtocolAddress> _buildSession(
      SignalProtocolAddress address, String userId, String deviceId) async {
    final db = _supabase.client;

    // Identity + signed prekey.
    final dk = await db
        .from('device_keys')
        .select()
        .eq('user_id', userId)
        .eq('device_id', deviceId)
        .single()
        .timeout(_netTimeout);

    // Claim one unused one-time prekey. The RPC marks it used atomically, so no two senders get
    // the same one (a device deletes a prekey after first use). If the claim fails we go without:
    // sessions still work from the signed prekey alone, whereas a reused prekey never decrypts.
    Map<String, dynamic>? otp;
    try {
      final claimed = await db.rpc('claim_prekey',
          params: {'p_user': userId, 'p_device': deviceId}).timeout(_netTimeout);
      if (claimed is List && claimed.isNotEmpty) otp = claimed.first as Map<String, dynamic>;
    } catch (_) {}

    final bundle = PreKeyBundle(
      dk['registration_id'] as int,
      address.getDeviceId(),
      otp == null ? null : otp['prekey_id'] as int,
      otp == null
          ? null
          : Curve.decodePoint(base64.decode(otp['prekey_pub'] as String), 0),
      dk['signed_prekey_id'] as int,
      Curve.decodePoint(base64.decode(dk['signed_prekey_pub'] as String), 0),
      base64.decode(dk['signed_prekey_sig'] as String),
      IdentityKey.fromBytes(base64.decode(dk['identity_key'] as String), 0),
    );

    final builder = SessionBuilder.fromSignalStore(_store, address);
    await builder.processPreKeyBundle(bundle);
    return address;
  }
}
