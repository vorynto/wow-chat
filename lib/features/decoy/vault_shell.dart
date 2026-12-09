import 'package:flutter/material.dart';

import '../../core/presence/presence_service.dart';
import '../../core/storage/app_lock.dart';
import '../stealth/stealth_gate.dart';
import '../auth/auth_gate.dart';

/// Wraps the hidden chat app. Two jobs:
///  1. Turns on screenshot protection (FLAG_SECURE) while the vault is open and clears it when
///     the user returns to the To-Do decoy (a to-do app that blocks screenshots would be a tell).
///  2. Auto-locks: when "lock when I leave" is on (Settings), leaving the app — switching apps,
///     going home, or locking the phone — pops straight back to the To-Do screen, so a glance
///     at recent apps or an unlocked phone never shows the chat.
class VaultShell extends StatefulWidget {
  const VaultShell({super.key});
  @override
  State<VaultShell> createState() => _VaultShellState();
}

class _VaultShellState extends State<VaultShell> with WidgetsBindingObserver {
  bool _locked = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    StealthGate.enableSecureFlag();
    // In the messenger = online: start heartbeating our presence.
    PresenceService.instance.beginHeartbeat();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    // Mark ourselves online while actively in the messenger; stop when it leaves the foreground.
    if (state == AppLifecycleState.resumed) {
      PresenceService.instance.beginHeartbeat();
    } else if (state == AppLifecycleState.paused || state == AppLifecycleState.hidden) {
      PresenceService.instance.endHeartbeat();
    }
    // `paused`/`hidden` mean the vault left the foreground (app switcher, home, screen lock).
    // We deliberately skip `inactive`, which also fires for transient overlays like permission
    // dialogs and the keyboard. Screenshot protection already hides the recents thumbnail.
    final lock = AppLockService.instance;
    final leaving = state == AppLifecycleState.paused || state == AppLifecycleState.hidden;
    if (!leaving) return;
    // Don't lock out from under an active call (e.g. the screen turning off mid-call).
    if (lock.callActive) return;
    // An in-app flow that leaves for a whole external activity (camera/picker) holds the lock
    // across every lifecycle event until it returns.
    if (lock.externalHeld) return;
    // A one-shot in-app flow (open file, open link) suppresses the next single leave.
    if (lock.consumeSuppress()) return;
    if (!_locked && lock.lockOnExit.value && mounted) {
      _locked = true;
      // Pop everything above the decoy (this route and any chat pushed over it).
      Navigator.of(context).popUntil((r) => r.isFirst);
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    StealthGate.disableSecureFlag();
    PresenceService.instance.endHeartbeat();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    // Back from the vault returns to the decoy (pops this route).
    return const AuthGate();
  }
}
