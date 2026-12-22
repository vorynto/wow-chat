import 'dart:convert';
import 'package:libsignal_protocol_dart/libsignal_protocol_dart.dart';

import '../storage/encrypted_db.dart';
import '../storage/secure_store.dart';
import 'key_manager.dart';
import 'persistent_signal_store.dart';

/// Builds the SQLCipher-backed Signal protocol store, seeded from the persisted identity.
/// Sessions and prekeys now survive app restarts.
class SignalStoreFactory {
  static Future<PersistentSignalStore> build() async {
    // First: opening may repair the database, which also replaces the identity read below.
    final db = await EncryptedDb.instance();
    final store = SecureStore.instance;
    final rawIdentity = await store.read(KeyManager.identityKeyName);
    final rawReg = await store.read(KeyManager.registrationIdName);
    if (rawIdentity == null || rawReg == null) {
      throw StateError('Signal identity not initialised; run KeyManager.ensureRegistered.');
    }
    final identity = IdentityKeyPair.fromSerialized(base64.decode(rawIdentity));
    final registrationId = int.parse(rawReg);

    final signalStore = PersistentSignalStore(identity, registrationId, db);
    await signalStore.load();
    return signalStore;
  }
}
