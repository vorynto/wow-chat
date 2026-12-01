import 'package:flutter/foundation.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:flutter_timezone/flutter_timezone.dart';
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
      // Resolve the device's IANA zone so a reminder fires at the right wall-clock time.
      // flutter_timezone's return type differs across versions, so read it defensively.
      try {
        final dynamic info = await FlutterTimezone.getLocalTimezone();
        final String name = info is String ? info as String : (info.identifier as String);
        tz.setLocalLocation(tz.getLocation(name));
      } catch (_) {
        // Fall back to UTC-ish default; scheduling still works, just less precise.
      }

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
      await _plugin.zonedSchedule(
        idFor(taskId),
        title,
        body,
        tz.TZDateTime.from(when, tz.local),
        NotificationDetails(android: _details),
        androidScheduleMode: AndroidScheduleMode.exactAllowWhileIdle,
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
}
