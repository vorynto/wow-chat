import 'dart:convert';
import 'dart:math';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';

import '../util/async_lock.dart';

/// Keystore-backed secure storage for secrets that must never leave the device:
///  - the Signal identity private key / session state,
///  - the SQLCipher database key,
///  - the app-lock PIN hash and decoy/panic settings.
///
/// On Android this is backed by the hardware Keystore (AES-GCM, StrongBox where available).
class SecureStore {
  SecureStore._();
  static final instance = SecureStore._();

  static const _opts = AndroidOptions(
    encryptedSharedPreferences: true,
  );
  final _s = const FlutterSecureStorage(aOptions: _opts);

  static const _dbKeyName = 'db_cipher_key';

  Future<void> write(String key, String value) => _s.write(key: key, value: value, aOptions: _opts);
  Future<String?> read(String key) => _s.read(key: key, aOptions: _opts);
  Future<void> delete(String key) => _s.delete(key: key, aOptions: _opts);

  /// Returns the SQLCipher key, creating a strong random one on first run.
  Future<String> databaseKey() => readOrCreate(_dbKeyName, () => randomToken(32));

  final _createLock = AsyncLock();

  /// Read [key], creating and saving it on first use. One caller at a time: on a fresh install
  /// several startup tasks ask at once, and without the lock each would generate its own value.
  /// For the database key that meant encrypting with one key and saving another, so the database
  /// could never be opened again after a restart.
  Future<String> readOrCreate(String key, String Function() create) => _createLock.run(() async {
        final existing = await read(key);
        if (existing != null) return existing;
        final value = create();
        await write(key, value);
        return value;
      });

  /// [bytes] random bytes as URL-safe base64.
  static String randomToken(int bytes) {
    final rnd = Random.secure();
    return base64Url.encode(List<int>.generate(bytes, (_) => rnd.nextInt(256)));
  }

  /// Panic wipe: erase all local secrets. The caller should also drop the encrypted DB file
  /// and sign out. Without the Keystore key, the ciphertext DB is unrecoverable.
  Future<void> wipe() => _s.deleteAll(aOptions: _opts);
}
