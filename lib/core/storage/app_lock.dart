import 'package:flutter/foundation.dart';

import 'secure_store.dart';

/// Controls whether the hidden chat app re-locks (returns to the To-Do decoy) as soon as the
/// user leaves it — switching apps, going to the home screen, or locking the phone. Kept in
/// Keystore-backed secure storage so it survives restarts, reads instantly (no network), and
/// can be toggled from the Settings page. Security-first: on by default.
class AppLockService {
  AppLockService._();
  static final instance = AppLockService._();

  static const _key = 'lock_on_exit';
  static const _alertsKey = 'msg_alerts';
  static const _presenceKey = 'presence_alerts';
  final _store = SecureStore.instance;

  /// Live value so the Settings switch and the vault lifecycle watcher stay in sync.
  final lockOnExit = ValueNotifier<bool>(true);

  /// Whether disguised To-Do notifications are shown for new chat messages. On by default.
  final messageAlerts = ValueNotifier<bool>(true);

  /// Whether a disguised To-Do notification is shown when a contact comes online. On by default.
  final presenceAlerts = ValueNotifier<bool>(true);

  /// Set just before an in-app action deliberately sends the app to the background (image
  /// picker, opening a received file), so returning from it doesn't trip the auto-lock. It is
  /// consumed by the first background event that follows.
  bool _suppressOnce = false;
  void suppressNextLeave() => _suppressOnce = true;

  /// True while a call is active, so backgrounding (e.g. the screen turning off mid-call)
  /// doesn't lock the vault out from under the call.
  bool callActive = false;

  /// Returns true if the pending background event should be ignored (and clears the flag).
  bool consumeSuppress() {
    if (_suppressOnce) {
      _suppressOnce = false;
      return true;
    }
    return false;
  }

  /// A longer hold for an in-app flow that leaves the app for a whole external activity (image
  /// picker, camera, file picker). Unlike the one-shot suppress, this spans multiple lifecycle
  /// events (inactive→paused→resumed, or a couple of pauses) until the operation completes, so
  /// returning from the picker never trips the auto-lock. Wrap the picker call in
  /// beginExternal()/endExternal() (try/finally).
  int _externalHold = 0;
  bool get externalHeld => _externalHold > 0;
  void beginExternal() => _externalHold++;
  void endExternal() {
    if (_externalHold > 0) _externalHold--;
  }

  /// Load the stored preferences once at startup. Absent = default on.
  Future<void> load() async {
    final v = await _store.read(_key);
    lockOnExit.value = v == null ? true : v == '1';
    final a = await _store.read(_alertsKey);
    messageAlerts.value = a == null ? true : a == '1';
    final p = await _store.read(_presenceKey);
    presenceAlerts.value = p == null ? true : p == '1';
  }

  Future<void> setLockOnExit(bool enabled) async {
    lockOnExit.value = enabled;
    await _store.write(_key, enabled ? '1' : '0');
  }

  Future<void> setMessageAlerts(bool enabled) async {
    messageAlerts.value = enabled;
    await _store.write(_alertsKey, enabled ? '1' : '0');
  }

  Future<void> setPresenceAlerts(bool enabled) async {
    presenceAlerts.value = enabled;
    await _store.write(_presenceKey, enabled ? '1' : '0');
  }
}
