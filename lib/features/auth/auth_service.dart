import 'package:supabase_flutter/supabase_flutter.dart';

import '../../core/backup/backup_service.dart';
import '../../core/config/device_id.dart';
import '../../core/crypto/key_manager.dart';
import '../../core/storage/secure_store.dart';
import '../../core/supabase/supabase_service.dart';

/// Sign-in + tenant onboarding. We use passwordless email OTP (no password to leak, no
/// phone number required). Tenant membership is created via SECURITY DEFINER RPCs so the
/// client can never assign itself an arbitrary tenant.
class AuthService {
  AuthService(this._supabase);
  final SupabaseService _supabase;

  SupabaseClient get _db => _supabase.client;

  Stream<AuthState> get authChanges => _db.auth.onAuthStateChange;
  bool get isSignedIn => _supabase.isSignedIn;

  /// Create an account with email + password only — no email code, no email confirmation step.
  /// The email is just a login identifier; it is never contacted, so there is no email-based
  /// attack surface. (Requires "Confirm email" to be OFF in the Supabase project.)
  Future<void> signUp(String email, String password) async {
    final e = email.trim();
    await _db.auth.signUp(email: e, password: password);
    // If the project still requires confirmation, a session won't exist yet — try an immediate
    // password sign-in so the user can proceed without touching email.
    if (_db.auth.currentSession == null) {
      await _db.auth.signInWithPassword(email: e, password: password);
    }
    await BackupService.instance.onAuthenticated(password);
  }

  /// Password sign-in for returning users. On success we unlock the encrypted backup and (once
  /// per install) restore chats + vault — this is what brings everything back after a reinstall.
  Future<void> signInWithPassword(String email, String password) async {
    await _db.auth.signInWithPassword(email: email.trim(), password: password);
    await BackupService.instance.onAuthenticated(password);
  }

  /// Set or change the account password (requires an active session). Re-wraps the backup key so
  /// backups stay readable, creating the backup identity on first use.
  Future<void> setPassword(String password) async {
    await _db.auth.updateUser(UserAttributes(password: password));
    if (BackupService.instance.isUnlocked) {
      await BackupService.instance.onPasswordChanged(password);
    } else {
      await BackupService.instance.onAuthenticated(password);
    }
  }

  /// Does the signed-in user already belong to a tenant (has a profile)?
  Future<bool> hasProfile() async {
    final uid = _supabase.currentUser?.id;
    if (uid == null) return false;
    final row =
        await _db.from('profiles').select('id').eq('id', uid).maybeSingle();
    return row != null;
  }

  /// Create a brand-new tenant (workspace) and become its first member.
  Future<void> createTenant({
    required String slug,
    required String name,
    required String handle,
  }) async {
    await _db.rpc('create_tenant', params: {
      'p_slug': slug,
      'p_name': name,
      'p_handle': handle,
    });
    await _afterOnboarding();
  }

  /// Join an existing tenant using an invite code.
  Future<void> joinTenant({
    required String slug,
    required String inviteCode,
    required String handle,
  }) async {
    await _db.rpc('join_tenant', params: {
      'p_slug': slug,
      'p_invite_code': inviteCode,
      'p_handle': handle,
    });
    await _afterOnboarding();
  }

  /// After a profile exists, publish this device's Signal key bundle (public keys only).
  Future<void> _afterOnboarding() async {
    final deviceId = await DeviceId.get();
    final km = KeyManager(SecureStore.instance, _supabase);
    await km.ensureRegistered(deviceId: deviceId);
  }

  /// Called on normal app start when already signed in + onboarded, to make sure keys exist
  /// (e.g. after a reinstall that kept the auth session but lost local keys).
  Future<void> ensureKeysIfOnboarded() async {
    if (!isSignedIn) return;
    if (await hasProfile()) {
      await _afterOnboarding();
    }
  }

  Future<void> signOut() => _supabase.signOut();
}
