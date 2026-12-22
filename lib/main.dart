import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_foreground_task/flutter_foreground_task.dart';

import 'core/backup/backup_service.dart';
import 'core/config/app_config.dart';
import 'core/notifications/reminder_service.dart';
import 'core/presence/presence_service.dart';
import 'core/storage/app_lock.dart';
import 'core/supabase/supabase_service.dart';
import 'features/chat/message_notifier.dart';
import 'features/decoy/todo_profile.dart';
import 'app.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();

  // Communication channel for the call foreground service's "End" button.
  FlutterForegroundTask.initCommunicationPort();

  // NOTE: screenshot protection (FLAG_SECURE) is applied only once the hidden chat is open
  // (see VaultShell), not on the To-Do decoy — a to-do app that blocks screenshots would be
  // a tell.

  // Load the "lock when I leave the app" preference up front so the vault can enforce it the
  // moment it opens.
  await AppLockService.instance.load();
  // Load the To-Do profile (incl. dark-mode choice) so the decoy opens in the right theme.
  await TodoProfile.instance.ensureLoaded();

  // Local task reminders/alarms for the to-do app (best-effort; failure never blocks startup).
  await ReminderService.instance.init();

  if (AppConfig.isConfigured) {
    await SupabaseService.init();
    // Restore the cached backup key (survives app restarts, not reinstalls).
    await BackupService.instance.loadCached();
    // If the key is present (returning user), pull any backed-up messages this device is missing
    // so chat history is complete even without a fresh password login. Best-effort/background.
    if (BackupService.instance.isUnlocked) {
      unawaited(BackupService.instance.syncMessagesFromBackup());
      unawaited(BackupService.instance.syncVault());
    }
    // Watch for incoming chat messages and surface disguised To-Do notifications.
    MessageNotifier.instance.start();
    // Track contacts' presence (last seen / came-online disguised alerts).
    PresenceService.instance.start();
  }

  runApp(const ProviderScope(child: WowChatApp()));
}
