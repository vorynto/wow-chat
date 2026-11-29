import 'package:flutter/material.dart';

import 'core/theme/app_theme.dart';
import 'features/decoy/decoy_home.dart';

/// Root widget. The app always opens as the "My Todo" decoy — nothing on screen reveals the
/// hidden messenger. The owner reaches the one-time setup by typing "start" as a task name
/// (see AddTaskScreen), and the chat by typing their secret code the same way.
class WowChatApp extends StatelessWidget {
  const WowChatApp({super.key});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'My Todo',
      debugShowCheckedModeBanner: false,
      theme: AppTheme.light(),
      darkTheme: AppTheme.dark(),
      themeMode: ThemeMode.dark,
      home: const DecoyHome(),
    );
  }
}
