import '../storage/secure_store.dart';

/// A stable, random per-install device id used for Signal device addressing. Generated once
/// and kept in secure storage. Not derived from any hardware identifier (privacy).
class DeviceId {
  static const storageKey = 'device_id';

  static Future<String> get() => SecureStore.instance
      .readOrCreate(storageKey, () => SecureStore.randomToken(16).replaceAll('=', ''));
}
