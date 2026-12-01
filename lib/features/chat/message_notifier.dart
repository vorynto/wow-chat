import 'dart:async';

import 'package:flutter/foundation.dart';

import '../../core/notifications/reminder_service.dart';
import '../../core/storage/app_lock.dart';
import '../../core/supabase/supabase_service.dart';

/// Watches for incoming chat messages while the app process is alive and posts a DISGUISED
/// To-Do notification (e.g. "Time to finish your task!"), so an onlooker never learns a message
/// arrived. The intended user recognises the cue. Tapping the notification only opens the To-Do
/// app — never the chat.
///
/// Rate limit: at most one notification per 10 minutes, so a burst of messages produces a single
/// alert; the next message after the window produces one more.
///
/// NOTE: this only fires while the app is running (foreground or recently backgrounded). Reliable
/// delivery when the app is fully killed would require push (FCM) — a separate, server-side piece.
class MessageNotifier {
  MessageNotifier._();
  static final instance = MessageNotifier._();

  StreamSubscription? _sub;
  StreamSubscription? _authSub;
  bool _started = false;
  DateTime _startedAt = DateTime.now();
  DateTime? _lastAlertAt;
  final _seen = <String>{};

  static const _window = Duration(minutes: 10);

  /// The conversation currently open on screen — messages for it are not notified (the user is
  /// already looking). Set by [ChatScreen].
  String? activeConversationId;

  void start() {
    if (_started) return;
    _started = true;
    _startedAt = DateTime.now();
    final sb = SupabaseService.instance;
    // (Re)subscribe when auth changes (e.g. after the hidden account signs in post-setup).
    _authSub = sb.client.auth.onAuthStateChange.listen((_) => _resubscribe());
    _resubscribe();
  }

  void _resubscribe() {
    _sub?.cancel();
    _sub = null;
    final sb = SupabaseService.instance;
    if (sb.currentUser == null) return;
    _startedAt = DateTime.now();
    try {
      _sub = sb.client
          .from('messages')
          .stream(primaryKey: ['id']) // RLS limits rows to the user's own conversations
          .listen(_onRows, onError: (_) {});
    } catch (e) {
      if (kDebugMode) debugPrint('MessageNotifier subscribe failed: $e');
    }
  }

  void _onRows(List<Map<String, dynamic>> rows) {
    final me = SupabaseService.instance.currentUser?.id;
    if (me == null) return;
    for (final r in rows) {
      final id = r['id'] as String?;
      if (id == null || _seen.contains(id)) continue;
      _seen.add(id);
      final sender = r['sender_id'] as String?;
      if (sender == null || sender == me) continue; // our own message
      final createdStr = r['created_at'] as String?;
      final created = createdStr == null ? null : DateTime.tryParse(createdStr);
      // Ignore the initial snapshot / old rows — only alert for messages that arrive after start.
      if (created == null || !created.isAfter(_startedAt)) continue;
      // Don't alert for the chat the user is currently viewing.
      if (r['conversation_id'] == activeConversationId) continue;
      _maybeAlert();
    }
  }

  void _maybeAlert() {
    if (!AppLockService.instance.messageAlerts.value) return; // turned off in Settings
    final now = DateTime.now();
    if (_lastAlertAt != null && now.difference(_lastAlertAt!) < _window) return;
    _lastAlertAt = now;
    ReminderService.instance.showDisguisedMessageAlert();
  }
}
