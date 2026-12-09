import 'dart:async';

import 'package:flutter/foundation.dart';

import '../notifications/reminder_service.dart';
import '../storage/app_lock.dart';
import '../supabase/supabase_service.dart';

/// Tracks who is active in the messenger ("last seen" / online) and, when a contact comes online,
/// posts a DISGUISED To-Do notification to the other users — same cover as message alerts, so an
/// onlooker just sees a to-do nudge. Entirely client-driven (no FCM): it works while the app
/// process is alive, mirroring [MessageNotifier].
///
/// Presence model:
///  - While the user is actually in the hidden messenger, we heartbeat `memberships.last_seen_at`
///    every 30s (the VaultShell starts/stops the heartbeat on its lifecycle). Leaving freezes the
///    timestamp, so others see "last seen <time>".
///  - Every client watches same-tenant membership rows over Realtime. A peer whose last_seen jumps
///    forward after a gap (> the online window) has "come online" → one disguised alert.
class PresenceService {
  PresenceService._();
  static final instance = PresenceService._();

  static const _online = Duration(seconds: 60); // considered online if seen within this
  static const _window = Duration(minutes: 10); // at most one "came online" alert per peer-burst
  static const _beat = Duration(seconds: 30);

  StreamSubscription? _sub;
  StreamSubscription? _authSub;
  Timer? _heartbeat;
  Timer? _ui; // periodic bump so the chat header re-evaluates freshness without a DB event
  bool _started = false;
  bool _seeded = false;
  DateTime _startedAt = DateTime.now();
  final _lastSeen = <String, DateTime>{};
  final _lastAlertAt = <String, DateTime>{};

  /// Bumps whenever presence changes, so widgets (the chat header) can rebuild.
  final tick = ValueNotifier<int>(0);

  /// Last seen time for a peer (local), or null if unknown.
  DateTime? lastSeenOf(String userId) => _lastSeen[userId];

  /// Whether a peer is currently considered online.
  bool isOnline(String userId) {
    final ls = _lastSeen[userId];
    return ls != null && DateTime.now().difference(ls) < _online;
  }

  void start() {
    if (_started) return;
    _started = true;
    final sb = SupabaseService.instance;
    _authSub = sb.client.auth.onAuthStateChange.listen((_) => _resubscribe());
    _resubscribe();
    _ui = Timer.periodic(const Duration(seconds: 20), (_) => tick.value++);
  }

  void _resubscribe() {
    _sub?.cancel();
    _sub = null;
    _seeded = false;
    final sb = SupabaseService.instance;
    if (sb.currentUser == null) return;
    _startedAt = DateTime.now();
    try {
      _sub = sb.client
          .from('memberships')
          .stream(primaryKey: ['user_id', 'tenant_id']) // RLS limits rows to the same tenant
          .listen(_onRows, onError: (_) {});
    } catch (e) {
      if (kDebugMode) debugPrint('PresenceService subscribe failed: $e');
    }
  }

  void _onRows(List<Map<String, dynamic>> rows) {
    final me = SupabaseService.instance.currentUser?.id;
    if (me == null) return;
    var changed = false;
    for (final r in rows) {
      final uid = r['user_id'] as String?;
      if (uid == null || uid == me) continue;
      final raw = r['last_seen_at'] as String?;
      final ls = raw == null ? null : DateTime.tryParse(raw)?.toLocal();
      if (ls == null) continue;
      final prev = _lastSeen[uid];
      // "Came online": first sighting while online, or a jump forward after being away.
      final cameOnline = prev == null || ls.difference(prev) > _online;
      if (_seeded && cameOnline && ls.isAfter(_startedAt)) _maybeAlert(uid);
      if (prev == null || ls != prev) {
        _lastSeen[uid] = ls;
        changed = true;
      }
    }
    _seeded = true;
    if (changed) tick.value++;
  }

  void _maybeAlert(String uid) {
    if (!AppLockService.instance.presenceAlerts.value) return; // turned off in Settings
    final now = DateTime.now();
    final last = _lastAlertAt[uid];
    if (last != null && now.difference(last) < _window) return;
    _lastAlertAt[uid] = now;
    ReminderService.instance.showDisguisedPresenceAlert();
  }

  // ─────────── own heartbeat (driven by the messenger's lifecycle) ───────────

  void beginHeartbeat() {
    _touch();
    _heartbeat?.cancel();
    _heartbeat = Timer.periodic(_beat, (_) => _touch());
  }

  void endHeartbeat() {
    _heartbeat?.cancel();
    _heartbeat = null;
  }

  void _touch() {
    final sb = SupabaseService.instance;
    if (sb.currentUser == null) return;
    sb.client.rpc('touch_presence').then((_) {}, onError: (_) {});
  }
}
