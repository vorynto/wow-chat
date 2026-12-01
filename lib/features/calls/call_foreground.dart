import 'package:flutter_foreground_task/flutter_foreground_task.dart';

/// Keeps a voice/video call running when the app is backgrounded or the phone is locked, via an
/// Android foreground service. Android only allows sustained background microphone/camera use
/// from a foreground service, so without this the OS tears the call down.
///
/// The ongoing notification is deliberately disguised as the decoy: title "My Todo", plain
/// task-style wording, and a neutral "End" button (not a red call button) to hang up.
class CallForeground {
  CallForeground._();

  static bool _inited = false;

  static void ensureInit() {
    if (_inited) return;
    _inited = true;
    FlutterForegroundTask.init(
      androidNotificationOptions: AndroidNotificationOptions(
        channelId: 'mytodo_task',
        channelName: 'My Todo',
        channelDescription: 'Keeps a running task active.',
        onlyAlertOnce: true,
      ),
      iosNotificationOptions: const IOSNotificationOptions(
        showNotification: true,
        playSound: false,
      ),
      foregroundTaskOptions: ForegroundTaskOptions(
        eventAction: ForegroundTaskEventAction.nothing(),
        autoRunOnBoot: false,
        autoRunOnMyPackageReplaced: false,
        allowWakeLock: true,
        allowWifiLock: true,
      ),
    );
  }

  /// Start the ongoing notification + foreground service for an active call.
  static Future<void> start({required bool video}) async {
    ensureInit();
    try {
      final perm = await FlutterForegroundTask.checkNotificationPermission();
      if (perm != NotificationPermission.granted) {
        await FlutterForegroundTask.requestNotificationPermission();
      }
    } catch (_) {}
    try {
      if (await FlutterForegroundTask.isRunningService) {
        await FlutterForegroundTask.updateService(
          notificationTitle: 'My Todo',
          notificationText: 'Task in progress',
        );
        return;
      }
      await FlutterForegroundTask.startService(
        serviceId: 4729,
        notificationTitle: 'My Todo',
        notificationText: 'Task in progress',
        notificationButtons: const [NotificationButton(id: 'end_call', text: 'End')],
        serviceTypes: video
            ? [ForegroundServiceTypes.microphone, ForegroundServiceTypes.camera]
            : [ForegroundServiceTypes.microphone],
        callback: callTaskCallback,
      );
    } catch (_) {
      // Best-effort: if the service can't start, the in-app call still works.
    }
  }

  static Future<void> stop() async {
    try {
      if (await FlutterForegroundTask.isRunningService) {
        await FlutterForegroundTask.stopService();
      }
    } catch (_) {}
  }
}

/// Runs in the foreground-service isolate. Relays the "End" notification button back to the
/// main isolate (where CallService hangs up), and reopens the app if the notification is tapped.
@pragma('vm:entry-point')
void callTaskCallback() {
  FlutterForegroundTask.setTaskHandler(_CallTaskHandler());
}

class _CallTaskHandler extends TaskHandler {
  @override
  Future<void> onStart(DateTime timestamp, TaskStarter starter) async {}

  @override
  void onRepeatEvent(DateTime timestamp) {}

  @override
  Future<void> onDestroy(DateTime timestamp, bool isTimeout) async {}

  @override
  void onNotificationButtonPressed(String id) {
    if (id == 'end_call') {
      FlutterForegroundTask.sendDataToMain('end_call');
    }
  }

  @override
  void onNotificationPressed() {
    FlutterForegroundTask.launchApp();
  }
}
