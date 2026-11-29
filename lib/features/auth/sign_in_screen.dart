import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_animate/flutter_animate.dart';

import '../../core/providers.dart';
import '../../core/theme/app_theme.dart';

enum _Mode { login, signup, otp }

/// Account access:
///  - login: email + password (returning users).
///  - signup: email + password, verified ONCE by an email OTP; the password is then set so
///    future logins use it.
///  - otp: one-time email code (for accounts created before passwords existed).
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
  final _code = TextEditingController();
  bool _codeSent = false;
  bool _busy = false;
  String? _error;
  int _resendIn = 0;
  Timer? _timer;

  static final _emailRe = RegExp(r'^[^@\s]+@[^@\s]+\.[^@\s]+$');

  @override
  void dispose() { _timer?.cancel(); super.dispose(); }

  void _setMode(_Mode m) => setState(() {
        _mode = m; _codeSent = false; _error = null; _code.clear();
      });

  void _cooldown() {
    _resendIn = 30;
    _timer?.cancel();
    _timer = Timer.periodic(const Duration(seconds: 1), (t) {
      if (!mounted) return;
      setState(() => _resendIn--);
      if (_resendIn <= 0) t.cancel();
    });
  }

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
      return 'Wrong email or password. New here? Create an account, or use a one-time code.';
    }
    if (s.contains('expired') || s.contains('otp_expired') || s.contains('invalid')) {
      return 'That code expired or was already used. Tap Resend and enter the fresh code.';
    }
    if (s.contains('rate') || s.contains('limit') || s.contains('429')) {
      return 'Too many attempts. Wait a minute and try again.';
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

  Future<void> _signupSendCode() async {
    if (!_validEmail) { setState(() => _error = 'Enter a valid email.'); return; }
    if (_password.text.length < 6) { setState(() => _error = 'Password must be at least 6 characters.'); return; }
    if (_password.text != _confirm.text) { setState(() => _error = 'Passwords do not match.'); return; }
    await _run(() async {
      await ref.read(authServiceProvider).sendEmailOtp(_email.text);
      setState(() => _codeSent = true);
      _cooldown();
    });
  }

  Future<void> _signupVerify() async {
    await _run(() async {
      final auth = ref.read(authServiceProvider);
      await auth.verifyEmailOtp(_email.text, _code.text);
      await auth.setPassword(_password.text); // set the password for future logins
    });
  }

  Future<void> _otpSendCode() async {
    if (!_validEmail) { setState(() => _error = 'Enter a valid email.'); return; }
    await _run(() async {
      await ref.read(authServiceProvider).sendEmailOtp(_email.text);
      setState(() => _codeSent = true);
      _cooldown();
    });
  }

  Future<void> _otpVerify() async {
    await _run(() => ref.read(authServiceProvider).verifyEmailOtp(_email.text, _code.text));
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
      enabled: !_codeSent,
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
          TextButton(onPressed: _busy ? null : () => _setMode(_Mode.otp), child: const Text('Use a one-time email code')),
        ];

      case _Mode.signup:
        return [
          Text('Create account', style: t.headlineSmall),
          const SizedBox(height: 6),
          Text(_codeSent
              ? 'Enter the code emailed to ${_email.text.trim()} to finish.'
              : "Set a password. We'll verify your email once with a code.", style: t.bodySmall),
          const SizedBox(height: 20),
          emailField,
          if (!_codeSent) ...[
            const SizedBox(height: 12),
            TextField(controller: _password, obscureText: true,
                decoration: const InputDecoration(labelText: 'Password (min 6 chars)')),
            const SizedBox(height: 12),
            TextField(controller: _confirm, obscureText: true,
                decoration: const InputDecoration(labelText: 'Confirm password')),
          ] else ...[
            const SizedBox(height: 12),
            TextField(controller: _code, keyboardType: TextInputType.number,
                decoration: const InputDecoration(labelText: 'Verification code')),
          ],
          errorWidget,
          const SizedBox(height: 16),
          FilledButton(
            onPressed: _busy ? null : (_codeSent ? _signupVerify : _signupSendCode),
            child: _busyOr(_codeSent ? 'Verify & create' : 'Send code'),
          ),
          if (_codeSent)
            TextButton(
              onPressed: (_busy || _resendIn > 0) ? null : _signupSendCode,
              child: Text(_resendIn > 0 ? 'Resend in ${_resendIn}s' : 'Resend code'),
            ),
          TextButton(onPressed: _busy ? null : () => _setMode(_Mode.login), child: const Text('I already have an account')),
        ];

      case _Mode.otp:
        return [
          Text('Email code', style: t.headlineSmall),
          const SizedBox(height: 6),
          Text('Sign in with a one-time code (no password needed).', style: t.bodySmall),
          const SizedBox(height: 20),
          emailField,
          if (_codeSent) ...[
            const SizedBox(height: 12),
            TextField(controller: _code, keyboardType: TextInputType.number,
                decoration: const InputDecoration(labelText: 'Verification code')),
          ],
          errorWidget,
          const SizedBox(height: 16),
          FilledButton(
            onPressed: _busy ? null : (_codeSent ? _otpVerify : _otpSendCode),
            child: _busyOr(_codeSent ? 'Verify' : 'Send code'),
          ),
          if (_codeSent)
            TextButton(
              onPressed: (_busy || _resendIn > 0) ? null : _otpSendCode,
              child: Text(_resendIn > 0 ? 'Resend in ${_resendIn}s' : 'Resend code'),
            ),
          TextButton(onPressed: _busy ? null : () => _setMode(_Mode.login), child: const Text('Back to password sign-in')),
        ];
    }
  }

  Widget _busyOr(String label) => _busy
      ? const SizedBox(height: 18, width: 18, child: CircularProgressIndicator(strokeWidth: 2))
      : Text(label);
}
