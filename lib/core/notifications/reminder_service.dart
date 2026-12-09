import 'dart:math';

import 'package:flutter/foundation.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:timezone/data/latest_all.dart' as tzdata;
import 'package:timezone/timezone.dart' as tz;

/// Local, on-device task reminders ("alarms"). Schedules a loud, high-priority notification at
/// a task's time. Everything is local — nothing leaves the device. Best-effort: any failure is
/// swallowed so it never blocks saving a task.
class ReminderService {
  ReminderService._();
  static final instance = ReminderService._();

  final _plugin = FlutterLocalNotificationsPlugin();
  bool _ready = false;

  static const _channelId = 'mytodo_reminders';

  Future<void> init() async {
    if (_ready) return;
    try {
      tzdata.initializeTimeZones();

      const android = AndroidInitializationSettings('@mipmap/ic_launcher');
      await _plugin.initialize(const InitializationSettings(android: android));

      final android13 = _plugin.resolvePlatformSpecificImplementation<
          AndroidFlutterLocalNotificationsPlugin>();
      await android13?.requestNotificationsPermission();
      await android13?.requestExactAlarmsPermission();
      // Pre-create the high-importance "reminder" channel with an alarm-style sound.
      await android13?.createNotificationChannel(const AndroidNotificationChannel(
        _channelId,
        'Task reminders',
        description: 'Alerts you when a task is due.',
        importance: Importance.max,
        playSound: true,
        enableVibration: true,
      ));
      _ready = true;
    } catch (e) {
      if (kDebugMode) debugPrint('ReminderService init failed: $e');
    }
  }

  /// A stable 31-bit notification id derived from the task id.
  static int idFor(String taskId) => taskId.hashCode & 0x7fffffff;

  AndroidNotificationDetails get _details => const AndroidNotificationDetails(
        _channelId,
        'Task reminders',
        channelDescription: 'Alerts you when a task is due.',
        importance: Importance.max,
        priority: Priority.high,
        playSound: true,
        enableVibration: true,
        category: AndroidNotificationCategory.alarm,
        fullScreenIntent: true,
      );

  /// Schedule (or reschedule) a reminder for [taskId] at [when]. Past times are skipped.
  Future<void> schedule({
    required String taskId,
    required String title,
    required String body,
    required DateTime when,
  }) async {
    await init();
    if (!_ready) return;
    await cancel(taskId);
    if (!when.isAfter(DateTime.now())) return;
    try {
      // Schedule at the absolute instant of [when] using the device's current UTC offset — no
      // IANA timezone lookup needed. when.toUtc() applies the device offset; firing at that
      // UTC instant lands on the intended local wall-clock time.
      await _plugin.zonedSchedule(
        idFor(taskId),
        title,
        body,
        tz.TZDateTime.from(when.toUtc(), tz.UTC),
        NotificationDetails(android: _details),
        androidScheduleMode: AndroidScheduleMode.exactAllowWhileIdle,
        uiLocalNotificationDateInterpretation:
            UILocalNotificationDateInterpretation.absoluteTime,
      );
    } catch (e) {
      if (kDebugMode) debugPrint('ReminderService schedule failed: $e');
    }
  }

  Future<void> cancel(String taskId) async {
    try {
      await _plugin.cancel(idFor(taskId));
    } catch (_) {}
  }

  // ─────────────── disguised new-message notification ───────────────

  static const _taskChannelId = 'mytodo_tasks';
  static const _disguisedId = 90001; // fixed id so repeats collapse into one notification
  static const _disguised = <String>[
    'Time to finish your task!',
    'You have pending tasks today.',
    'Don’t forget to add a new task.',
    'A task needs your attention.',
    'Reminder: review your to-do list.',
    'Your tasks are waiting for you.',
    'Stay on track — check your tasks.',
    'A new task is ready to be added.',
  ];

  static const _presenceId = 90002; // separate id so a presence nudge doesn't collapse a msg one

  /// Posts a notification that looks like an ordinary To-Do reminder. Used to alert the user to
  /// a new chat message without revealing anything — tapping it just opens the To-Do app.
  /// Dismissible (can be cleared) and uses a fixed id so it never stacks.
  Future<void> showDisguisedMessageAlert() => _showDisguised(_disguisedId);

  /// Same disguised To-Do look, used when a contact comes online.
  Future<void> showDisguisedPresenceAlert() => _showDisguised(_presenceId);

  Future<void> _showDisguised(int id) async {
    await init();
    if (!_ready) return;
    final body = _disguised[Random().nextInt(_disguised.length)];
    try {
      await _plugin.show(
        id,
        'My Todo',
        body,
        const NotificationDetails(
          android: AndroidNotificationDetails(
            _taskChannelId,
            'Tasks',
            channelDescription: 'Task reminders from My Todo.',
            importance: Importance.high,
            priority: Priority.high,
            playSound: true,
            // Not ongoing: the user can swipe it away.
            ongoing: false,
            autoCancel: true,
          ),
        ),
      );
    } catch (e) {
      if (kDebugMode) debugPrint('disguised alert failed: $e');
    }
  }
}
