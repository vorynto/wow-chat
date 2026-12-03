import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_animate/flutter_animate.dart';

import '../../core/providers.dart';
import '../../core/theme/app_theme.dart';

enum _Mode { login, signup }

/// Account access is password-only. The email is just a login identifier — it is never
/// contacted (no email code, no email confirmation, no email password reset), so there is no
/// email-based way into the account.
///  - login: email + password (returning users).
///  - signup: email + password (account created immediately).
class SignInScreen extends ConsumerStatefulWidget {
  const SignInScreen({super.key});
  @override
  ConsumerState<SignInScreen> createState() => _SignInScreenState();
}

class _SignInScreenState extends ConsumerState<SignInScreen> {
  _Mode _mode = _Mode.login;
  final _email = TextEditingController();
  final _password = TextEditingController();
  final _confirm = TextEditingController();
  bool _busy = false;
  String? _error;

  static final _emailRe = RegExp(r'^[^@\s]+@[^@\s]+\.[^@\s]+$');

  void _setMode(_Mode m) => setState(() {
        _mode = m; _error = null;
      });

  Future<void> _run(Future<void> Function() action) async {
    setState(() { _busy = true; _error = null; });
    try {
      await action();
    } catch (e) {
      setState(() => _error = _humanize(e));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  String _humanize(Object e) {
    final s = e.toString().toLowerCase();
    if (s.contains('invalid login') || s.contains('invalid credentials')) {
      return 'Wrong email or password. New here? Create an account.';
    }
    if (s.contains('already registered') || s.contains('already exists') || s.contains('user_already')) {
      return 'That email already has an account. Sign in instead.';
    }
    if (s.contains('not confirmed') || s.contains('email_not_confirmed')) {
      return 'This project still requires email confirmation. Turn off "Confirm email" in Supabase Auth settings.';
    }
    if (s.contains('rate') || s.contains('limit') || s.contains('429')) {
      return 'Too many attempts. Wait a minute and try again.';
    }
    if (s.contains('weak') || s.contains('password')) {
      return 'Please choose a stronger password (at least 6 characters).';
    }
    return e.toString();
  }

  bool get _validEmail => _emailRe.hasMatch(_email.text.trim());

  // ───────────────────────── actions ─────────────────────────
  Future<void> _login() async {
    if (!_validEmail || _password.text.isEmpty) {
      setState(() => _error = 'Enter your email and password.');
      return;
    }
    await _run(() => ref.read(authServiceProvider).signInWithPassword(_email.text, _password.text));
  }

  Future<void> _signup() async {
    if (!_validEmail) { setState(() => _error = 'Enter a valid email.'); return; }
    if (_password.text.length < 6) { setState(() => _error = 'Password must be at least 6 characters.'); return; }
    if (_password.text != _confirm.text) { setState(() => _error = 'Passwords do not match.'); return; }
    await _run(() => ref.read(authServiceProvider).signUp(_email.text, _password.text));
  }

  // ───────────────────────── UI ─────────────────────────
  @override
  Widget build(BuildContext context) {
    return Scaffold(
      body: Container(
        width: double.infinity,
        decoration: AppTheme.heroGradient(context),
        child: SafeArea(
          child: SingleChildScrollView(
            padding: const EdgeInsets.all(24),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: _buildFor(_mode)
                  .animate()
                  .fadeIn(duration: 300.ms)
                  .slideY(begin: 0.08),
            ),
          ),
        ),
      ),
    );
  }

  List<Widget> _buildFor(_Mode m) {
    final t = Theme.of(context).textTheme;
    final emailField = TextField(
      controller: _email,
      keyboardType: TextInputType.emailAddress,
      decoration: const InputDecoration(labelText: 'Email'),
    );
    final errorWidget = _error == null
        ? const SizedBox.shrink()
        : Padding(
            padding: const EdgeInsets.only(top: 12),
            child: Text(_error!, style: const TextStyle(color: Colors.redAccent)),
          );

    switch (m) {
      case _Mode.login:
        return [
          Text('Sign in', style: t.headlineSmall),
          const SizedBox(height: 6),
          Text('Welcome back. Use your email and password.', style: t.bodySmall),
          const SizedBox(height: 20),
          emailField,
          const SizedBox(height: 12),
          TextField(
            controller: _password,
            obscureText: true,
            decoration: const InputDecoration(labelText: 'Password'),
          ),
          errorWidget,
          const SizedBox(height: 16),
          FilledButton(onPressed: _busy ? null : _login, child: _busyOr('Sign in')),
          TextButton(onPressed: _busy ? null : () => _setMode(_Mode.signup), child: const Text('Create an account')),
        ];

      case _Mode.signup:
        return [
          Text('Create account', style: t.headlineSmall),
          const SizedBox(height: 6),
          Text('Choose an email and password. No email verification — your email is just your '
              'login and is never contacted.', style: t.bodySmall),
          const SizedBox(height: 20),
          emailField,
          const SizedBox(height: 12),
          TextField(controller: _password, obscureText: true,
              decoration: const InputDecoration(labelText: 'Password (min 6 chars)')),
          const SizedBox(height: 12),
          TextField(controller: _confirm, obscureText: true,
              decoration: const InputDecoration(labelText: 'Confirm password')),
          errorWidget,
          const SizedBox(height: 16),
          FilledButton(onPressed: _busy ? null : _signup, child: _busyOr('Create account')),
          TextButton(onPressed: _busy ? null : () => _setMode(_Mode.login), child: const Text('I already have an account')),
        ];
    }
  }

  Widget _busyOr(String label) => _busy
      ? const SizedBox(height: 18, width: 18, child: CircularProgressIndicator(strokeWidth: 2))
      : Text(label);
}
