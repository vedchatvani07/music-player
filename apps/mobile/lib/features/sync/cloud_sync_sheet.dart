import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../audio/audio_providers.dart';
import '../../core/sync/cloud_sync_models.dart';
import '../../core/theme/oled_tokens.dart';
import '../../core/widgets/smoked_glass_container.dart';
import '../../theme/oled_theme.dart';

Future<void> showCloudSyncSheet(
  BuildContext context,
  WidgetRef ref, {
  bool startInRecovery = false,
}) {
  return showModalBottomSheet<void>(
    context: context,
    useRootNavigator: true,
    isScrollControlled: true,
    backgroundColor: Colors.transparent,
    builder: (_) => CloudSyncSheet(startInRecovery: startInRecovery),
  );
}

class CloudSyncSheet extends ConsumerStatefulWidget {
  const CloudSyncSheet({super.key, this.startInRecovery = false});

  final bool startInRecovery;

  @override
  ConsumerState<CloudSyncSheet> createState() => _CloudSyncSheetState();
}

enum _AuthViewMode { signIn, signUp, forgotPassword, recoveryConfirm }

class _CloudSyncSheetState extends ConsumerState<CloudSyncSheet> {
  late _AuthViewMode _mode = widget.startInRecovery
      ? _AuthViewMode.forgotPassword
      : _AuthViewMode.signIn;
  int _forgotTab = 0; // 0 = Email Code, 1 = Recovery Key

  final TextEditingController _emailCtrl = TextEditingController();
  final TextEditingController _passwordCtrl = TextEditingController();
  final TextEditingController _confirmCtrl = TextEditingController();
  final TextEditingController _otpCtrl = TextEditingController();
  final TextEditingController _recoveryCtrl = TextEditingController();
  final TextEditingController _newPwCtrl = TextEditingController();
  final TextEditingController _currentPwCtrl = TextEditingController();

  bool _busy = false;
  String? _error;
  String? _info;
  String? _createdRecoveryKey;
  bool _savedKeyChecked = false;
  bool _copiedKey = false;
  bool _otpSent = false;
  bool _showChangePw = false;
  bool _trustedConfirm = true;
  bool _rotateKey = false;

  @override
  void dispose() {
    _emailCtrl.dispose();
    _passwordCtrl.dispose();
    _confirmCtrl.dispose();
    _otpCtrl.dispose();
    _recoveryCtrl.dispose();
    _newPwCtrl.dispose();
    _currentPwCtrl.dispose();
    super.dispose();
  }

  String _formatLastSynced(int? tsMs) {
    if (tsMs == null || tsMs <= 0) return 'Never';
    final diffSec =
        ((DateTime.now().millisecondsSinceEpoch - tsMs) / 1000).floor();
    if (diffSec < 60) return 'Just now';
    final mins = diffSec ~/ 60;
    if (mins < 60) return '${mins}m ago';
    final hrs = mins ~/ 60;
    if (hrs < 24) return '${hrs}h ago';
    final dt = DateTime.fromMillisecondsSinceEpoch(tsMs);
    return '${dt.month}/${dt.day}/${dt.year}';
  }

  Future<void> _submitAuth() async {
    if (_busy) return;
    FocusScope.of(context).unfocus();
    final email = _emailCtrl.text.trim();
    final pw = _passwordCtrl.text;
    if (email.isEmpty || !email.contains('@')) {
      setState(() => _error = 'Please enter a valid email address.');
      return;
    }
    if (pw.length < 8) {
      setState(() => _error = 'Password must be at least 8 characters.');
      return;
    }
    if (_mode == _AuthViewMode.signUp && pw != _confirmCtrl.text) {
      setState(() => _error = 'Passwords do not match.');
      return;
    }

    setState(() {
      _busy = true;
      _error = null;
      _info = null;
    });

    final ctrl = ref.read(cloudSyncControllerProvider.notifier);
    if (_mode == _AuthViewMode.signUp) {
      final res = await ctrl.signUp(email: email, password: pw);
      if (!mounted) return;
      setState(() {
        _busy = false;
        if (!res.ok) {
          _error = res.error ?? 'Could not create account.';
        } else if (res.recoveryKey != null && res.recoveryKey!.isNotEmpty) {
          _createdRecoveryKey = res.recoveryKey;
          _savedKeyChecked = false;
          _mode = _AuthViewMode.recoveryConfirm;
        }
      });
    } else {
      final res = await ctrl.signIn(email: email, password: pw);
      if (!mounted) return;
      setState(() {
        _busy = false;
        if (!res.ok) {
          _error = res.error ?? 'Incorrect email or password.';
        } else {
          _info = 'Signed in and synced.';
        }
      });
    }
  }

  Future<void> _sendResetCode() async {
    if (_busy) return;
    FocusScope.of(context).unfocus();
    setState(() {
      _busy = true;
      _error = null;
      _info = null;
    });
    final res = await ref
        .read(cloudSyncControllerProvider.notifier)
        .sendResetCode(_emailCtrl.text.trim());
    if (!mounted) return;
    setState(() {
      _busy = false;
      if (res.ok) {
        _otpSent = true;
        _info = res.message ?? 'If an account matches, a code was sent.';
      } else {
        _error = res.error ?? 'Could not send reset code.';
      }
    });
  }

  Future<void> _submitReset() async {
    if (_busy) return;
    FocusScope.of(context).unfocus();
    final email = _emailCtrl.text.trim();
    final nextPw = _newPwCtrl.text;
    if (nextPw.length < 8) {
      setState(() => _error = 'New password must be at least 8 characters.');
      return;
    }
    setState(() {
      _busy = true;
      _error = null;
      _info = null;
    });
    final ctrl = ref.read(cloudSyncControllerProvider.notifier);
    if (_forgotTab == 0) {
      final res = await ctrl.verifyResetCode(
        email: email,
        otp: _otpCtrl.text.trim(),
        newPassword: nextPw,
      );
      if (!mounted) return;
      setState(() {
        _busy = false;
        if (!res.ok) {
          _error = res.error ?? 'Invalid or expired code.';
        } else {
          _info = 'Password updated cleanly.';
          _mode = _AuthViewMode.signIn;
        }
      });
    } else {
      final res = await ctrl.resetViaRecoveryKey(
        email: email,
        recoveryKey: _recoveryCtrl.text.trim().toUpperCase(),
        newPassword: nextPw,
      );
      if (!mounted) return;
      setState(() {
        _busy = false;
        if (!res.ok) {
          _error = res.error ?? 'Incorrect email or recovery key.';
        } else if (res.recoveryKey != null && res.recoveryKey!.isNotEmpty) {
          _createdRecoveryKey = res.recoveryKey;
          _savedKeyChecked = false;
          _mode = _AuthViewMode.recoveryConfirm;
        }
      });
    }
  }

  Future<void> _submitChangePassword() async {
    if (_busy) return;
    FocusScope.of(context).unfocus();
    if (_newPwCtrl.text.length < 8) {
      setState(() => _error = 'New password must be at least 8 characters.');
      return;
    }
    setState(() {
      _busy = true;
      _error = null;
      _info = null;
    });
    final res = await ref
        .read(cloudSyncControllerProvider.notifier)
        .changePassword(
          currentPassword: _currentPwCtrl.text.trim().isEmpty
              ? null
              : _currentPwCtrl.text.trim(),
          confirmTrustedSession:
              _currentPwCtrl.text.trim().isEmpty && _trustedConfirm,
          newPassword: _newPwCtrl.text,
          rotateRecoveryKey: _rotateKey,
        );
    if (!mounted) return;
    setState(() {
      _busy = false;
      if (!res.ok) {
        _error = res.error ?? 'Could not update password.';
      } else {
        _currentPwCtrl.clear();
        _newPwCtrl.clear();
        _showChangePw = false;
        _info = 'Password updated across devices.';
        if (res.recoveryKey != null && res.recoveryKey!.isNotEmpty) {
          _createdRecoveryKey = res.recoveryKey;
          _savedKeyChecked = false;
          _mode = _AuthViewMode.recoveryConfirm;
        }
      }
    });
  }

  InputDecoration _fieldDecoration(String hint, {Widget? suffixIcon}) {
    return InputDecoration(
      hintText: hint,
      hintStyle: OledTokens.microLabel,
      filled: true,
      fillColor: OledTokens.obsidianSurface,
      isDense: true,
      contentPadding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
      suffixIcon: suffixIcon,
      enabledBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(14),
        borderSide: BorderSide(color: OledTheme.hairlineColor),
      ),
      focusedBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(14),
        borderSide: const BorderSide(color: Colors.white),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final syncState = ref.watch(cloudSyncControllerProvider);
    final syncCtrl = ref.read(cloudSyncControllerProvider.notifier);
    final bottomInset = MediaQuery.of(context).viewInsets.bottom;

    return Padding(
      padding: EdgeInsets.only(bottom: bottomInset),
      child: SmokedGlassContainer(
        borderRadius: const BorderRadius.vertical(top: Radius.circular(28)),
        padding: const EdgeInsets.fromLTRB(20, 14, 20, 26),
        child: SafeArea(
          top: false,
          child: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Center(
                  child: Container(
                    width: 40,
                    height: 4,
                    decoration: BoxDecoration(
                      color: Colors.white.withValues(alpha: 0.22),
                      borderRadius: BorderRadius.circular(999),
                    ),
                  ),
                ),
                const SizedBox(height: 16),
                Row(
                  children: [
                    Container(
                      width: 38,
                      height: 38,
                      decoration: BoxDecoration(
                        color: Colors.white.withValues(alpha: 0.08),
                        borderRadius: BorderRadius.circular(12),
                        border: Border.all(color: OledTheme.hairlineColor),
                      ),
                      child: const Icon(
                        Icons.cloud_outlined,
                        color: Colors.white,
                        size: 20,
                      ),
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          const Text(
                            'MELØ Cloud Sync',
                            style: OledTokens.sectionHeader,
                          ),
                          Text(
                            syncState.isSignedIn
                                ? 'Favorites, playlists, taste & lyric styles'
                                : 'Optional sync across Desktop & Android',
                            style: OledTokens.microLabel,
                          ),
                        ],
                      ),
                    ),
                    IconButton(
                      onPressed: () => Navigator.of(context).pop(),
                      icon: const Icon(
                        Icons.close_rounded,
                        color: OledTokens.textSecondary,
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 16),
                if (_error != null) ...[
                  Container(
                    padding: const EdgeInsets.all(12),
                    decoration: BoxDecoration(
                      color: OledTokens.statusDanger.withValues(alpha: 0.14),
                      borderRadius: BorderRadius.circular(12),
                      border: Border.all(
                        color: OledTokens.statusDanger.withValues(alpha: 0.4),
                      ),
                    ),
                    child: Text(
                      _error!,
                      style: OledTokens.microLabel.copyWith(
                        color: OledTokens.statusDanger,
                      ),
                    ),
                  ),
                  const SizedBox(height: 12),
                ],
                if (_info != null) ...[
                  Container(
                    padding: const EdgeInsets.all(12),
                    decoration: BoxDecoration(
                      color: OledTokens.statusSuccess.withValues(alpha: 0.12),
                      borderRadius: BorderRadius.circular(12),
                      border: Border.all(
                        color: OledTokens.statusSuccess.withValues(alpha: 0.35),
                      ),
                    ),
                    child: Text(
                      _info!,
                      style: OledTokens.microLabel.copyWith(
                        color: OledTokens.statusSuccess,
                      ),
                    ),
                  ),
                  const SizedBox(height: 12),
                ],
                if (_mode == _AuthViewMode.recoveryConfirm &&
                    _createdRecoveryKey != null) ...[
                  Container(
                    padding: const EdgeInsets.all(14),
                    decoration: BoxDecoration(
                      color: OledTokens.obsidianSurface,
                      borderRadius: BorderRadius.circular(16),
                      border: Border.all(color: OledTheme.hairlineColor),
                    ),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        const Text(
                          'Save Your Recovery Key',
                          style: OledTokens.trackTitle,
                        ),
                        const SizedBox(height: 6),
                        const Text(
                          'This one-time key lets you reset your password offline even without email access. Keep it safe.',
                          style: OledTokens.microLabel,
                        ),
                        const SizedBox(height: 12),
                        SelectableText(
                          _createdRecoveryKey!,
                          textAlign: TextAlign.center,
                          style: OledTokens.trackTitle.copyWith(
                            letterSpacing: 1.5,
                            fontFamily: 'MeloMono',
                          ),
                        ),
                        const SizedBox(height: 10),
                        OutlinedButton.icon(
                          onPressed: () {
                            Clipboard.setData(
                              ClipboardData(text: _createdRecoveryKey!),
                            );
                            setState(() => _copiedKey = true);
                          },
                          icon: Icon(
                            _copiedKey
                                ? Icons.check_rounded
                                : Icons.copy_rounded,
                            size: 16,
                          ),
                          label: Text(_copiedKey ? 'Copied' : 'Copy Key'),
                        ),
                      ],
                    ),
                  ),
                  CheckboxListTile(
                    value: _savedKeyChecked,
                    onChanged: (v) =>
                        setState(() => _savedKeyChecked = v ?? false),
                    activeColor: Colors.white,
                    checkColor: OledTokens.oledBlack,
                    contentPadding: EdgeInsets.zero,
                    title: const Text(
                      "I've saved this key",
                      style: OledTokens.trackSubtitle,
                    ),
                  ),
                  FilledButton(
                    onPressed: _savedKeyChecked
                        ? () => setState(() {
                            _createdRecoveryKey = null;
                            _mode = _AuthViewMode.signIn;
                          })
                        : null,
                    style: FilledButton.styleFrom(
                      backgroundColor: Colors.white,
                      foregroundColor: OledTokens.oledBlack,
                    ),
                    child: const Text('Done'),
                  ),
                ] else if (syncState.isSignedIn) ...[
                  Container(
                    padding: const EdgeInsets.all(14),
                    decoration: BoxDecoration(
                      color: OledTokens.obsidianSurface,
                      borderRadius: BorderRadius.circular(16),
                      border: Border.all(color: OledTheme.hairlineColor),
                    ),
                    child: Row(
                      children: [
                        const Icon(
                          Icons.verified_user_rounded,
                          color: OledTokens.statusSuccess,
                        ),
                        const SizedBox(width: 12),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Row(
                                children: [
                                  Flexible(
                                    child: Text(
                                      syncState.email ?? 'Signed in',
                                      overflow: TextOverflow.ellipsis,
                                      style: OledTokens.trackTitle,
                                    ),
                                  ),
                                  const SizedBox(width: 8),
                                  Container(
                                    padding: const EdgeInsets.symmetric(
                                      horizontal: 8,
                                      vertical: 2,
                                    ),
                                    decoration: BoxDecoration(
                                      color: OledTokens.statusSuccess
                                          .withValues(alpha: 0.14),
                                      borderRadius: BorderRadius.circular(
                                        OledTokens.radiusPill,
                                      ),
                                      border: Border.all(
                                        color: OledTokens.statusSuccess
                                            .withValues(alpha: 0.35),
                                      ),
                                    ),
                                    child: Text(
                                      syncState.syncDirty ? 'Pending' : 'Synced',
                                      style: OledTokens.microLabel.copyWith(
                                        color: OledTokens.statusSuccess,
                                        fontWeight: FontWeight.w700,
                                        fontSize: 10,
                                      ),
                                    ),
                                  ),
                                ],
                              ),
                              const SizedBox(height: 2),
                              Text(
                                'Last synced: ${_formatLastSynced(syncState.lastSyncedAtMs)}'
                                '${syncState.syncDirty ? ' · Unsynced changes' : ''}',
                                style: OledTokens.microLabel,
                              ),
                              if (syncState.quota != null) ...[
                                const SizedBox(height: 2),
                                Text(
                                  '${syncState.quota!.manualRemaining} of ${syncState.quota!.manualLimit} manual syncs left today',
                                  style: OledTokens.microLabel.copyWith(
                                    color: OledTokens.textMuted,
                                  ),
                                ),
                              ],
                            ],
                          ),
                        ),
                      ],
                    ),
                  ),
                  if (syncState.statusHint != null &&
                      syncState.statusHint!.isNotEmpty) ...[
                    const SizedBox(height: 8),
                    Text(
                      syncState.statusHint!,
                      textAlign: TextAlign.center,
                      style: OledTokens.microLabel,
                    ),
                  ],
                  const SizedBox(height: 12),
                  FilledButton.icon(
                    key: const Key('cloud_sync_now_button'),
                    onPressed: syncState.isSyncing
                        ? null
                        : () async {
                            HapticFeedback.selectionClick();
                            final res = await syncCtrl.syncNow(
                              trigger: SyncTrigger.manual,
                            );
                            if (!mounted) return;
                            if (!res.ok) {
                              setState(() => _error = res.error ?? 'Could not sync right now.');
                            } else {
                              setState(() {
                                _error = null;
                                _info = 'Library synced across devices.';
                              });
                            }
                          },
                    style: FilledButton.styleFrom(
                      backgroundColor: Colors.white,
                      foregroundColor: OledTokens.oledBlack,
                      padding: const EdgeInsets.symmetric(vertical: 14),
                    ),
                    icon: syncState.isSyncing
                        ? const SizedBox(
                            width: 16,
                            height: 16,
                            child: CircularProgressIndicator(
                              strokeWidth: 2,
                              color: OledTokens.oledBlack,
                            ),
                          )
                        : const Icon(Icons.sync_rounded, size: 18),
                    label: Text(
                      syncState.isSyncing ? 'Syncing...' : 'Sync Now',
                    ),
                  ),
                  const SizedBox(height: 10),
                  SwitchListTile(
                    contentPadding: EdgeInsets.zero,
                    value: syncState.autoSyncEnabled,
                    onChanged: (v) => unawaited(syncCtrl.setAutoSyncEnabled(v)),
                    activeTrackColor: Colors.white,
                    activeThumbColor: OledTokens.oledBlack,
                    title: const Text(
                      'Auto-sync on open & close',
                      style: OledTokens.trackTitle,
                    ),
                    subtitle: const Text(
                      'Keep Desktop & Android in sync quietly in the background',
                      style: OledTokens.microLabel,
                    ),
                  ),
                  TextButton(
                    onPressed: () => setState(() {
                      _showChangePw = !_showChangePw;
                      _error = null;
                      _info = null;
                    }),
                    child: Text(
                      _showChangePw ? 'Hide Change Password' : 'Change Password',
                    ),
                  ),
                  if (_showChangePw) ...[
                    TextField(
                      controller: _currentPwCtrl,
                      obscureText: true,
                      style: OledTokens.trackSubtitle.copyWith(
                        color: Colors.white,
                      ),
                      decoration: _fieldDecoration(
                        'Current password (optional on trusted device)',
                      ),
                    ),
                    const SizedBox(height: 10),
                    TextField(
                      controller: _newPwCtrl,
                      obscureText: true,
                      style: OledTokens.trackSubtitle.copyWith(
                        color: Colors.white,
                      ),
                      decoration: _fieldDecoration('New password (min 8 chars)'),
                    ),
                    if (_currentPwCtrl.text.trim().isEmpty)
                      CheckboxListTile(
                        value: _trustedConfirm,
                        onChanged: (v) =>
                            setState(() => _trustedConfirm = v ?? true),
                        contentPadding: EdgeInsets.zero,
                        title: const Text(
                          'Confirm update from this signed-in device',
                          style: OledTokens.microLabel,
                        ),
                      ),
                    CheckboxListTile(
                      value: _rotateKey,
                      onChanged: (v) =>
                          setState(() => _rotateKey = v ?? false),
                      contentPadding: EdgeInsets.zero,
                      title: const Text(
                        'Generate a new recovery key',
                        style: OledTokens.microLabel,
                      ),
                    ),
                    FilledButton(
                      onPressed: _busy ? null : _submitChangePassword,
                      child: const Text('Update Password'),
                    ),
                  ],
                  const SizedBox(height: 6),
                  OutlinedButton(
                    key: const Key('cloud_sync_sheet_sign_out_button'),
                    onPressed: () async {
                      await syncCtrl.signOut();
                      if (mounted) {
                        setState(() {
                          _info =
                              'Signed out. Your local library stays on this device.';
                        });
                      }
                    },
                    style: OutlinedButton.styleFrom(
                      foregroundColor: OledTokens.statusDanger,
                      side: BorderSide(
                        color: OledTokens.statusDanger.withValues(alpha: 0.4),
                      ),
                    ),
                    child: const Text('Sign Out'),
                  ),
                ] else if (_mode == _AuthViewMode.forgotPassword) ...[
                  SegmentedButton<int>(
                    segments: const [
                      ButtonSegment(value: 0, label: Text('Email Code')),
                      ButtonSegment(value: 1, label: Text('Recovery Key')),
                    ],
                    selected: {_forgotTab},
                    onSelectionChanged: (s) => setState(() {
                      _forgotTab = s.first;
                      _error = null;
                      _info = null;
                    }),
                  ),
                  const SizedBox(height: 12),
                  TextField(
                    controller: _emailCtrl,
                    keyboardType: TextInputType.emailAddress,
                    style: OledTokens.trackSubtitle.copyWith(
                      color: Colors.white,
                    ),
                    decoration: _fieldDecoration('Email address'),
                  ),
                  const SizedBox(height: 10),
                  if (_forgotTab == 0) ...[
                    Row(
                      children: [
                        Expanded(
                          child: TextField(
                            controller: _otpCtrl,
                            keyboardType: TextInputType.number,
                            style: OledTokens.trackSubtitle.copyWith(
                              color: Colors.white,
                            ),
                            decoration: _fieldDecoration('6-digit code'),
                          ),
                        ),
                        const SizedBox(width: 8),
                        OutlinedButton(
                          onPressed: _busy ? null : _sendResetCode,
                          child: Text(_otpSent ? 'Resend' : 'Send Code'),
                        ),
                      ],
                    ),
                  ] else ...[
                    TextField(
                      controller: _recoveryCtrl,
                      style: OledTokens.trackSubtitle.copyWith(
                        color: Colors.white,
                        fontFamily: 'MeloMono',
                      ),
                      decoration: _fieldDecoration('MELO-XXXX-XXXX-XXXX'),
                    ),
                  ],
                  const SizedBox(height: 10),
                  TextField(
                    controller: _newPwCtrl,
                    obscureText: true,
                    style: OledTokens.trackSubtitle.copyWith(
                      color: Colors.white,
                    ),
                    decoration: _fieldDecoration('New password (min 8 chars)'),
                  ),
                  const SizedBox(height: 14),
                  FilledButton(
                    onPressed: _busy ? null : _submitReset,
                    style: FilledButton.styleFrom(
                      backgroundColor: Colors.white,
                      foregroundColor: OledTokens.oledBlack,
                    ),
                    child: const Text('Reset Password'),
                  ),
                  TextButton(
                    onPressed: () =>
                        setState(() => _mode = _AuthViewMode.signIn),
                    child: const Text('Back to Sign In'),
                  ),
                ] else ...[
                  SegmentedButton<_AuthViewMode>(
                    segments: const [
                      ButtonSegment(
                        value: _AuthViewMode.signIn,
                        label: Text('Sign In'),
                      ),
                      ButtonSegment(
                        value: _AuthViewMode.signUp,
                        label: Text('Create Account'),
                      ),
                    ],
                    selected: {_mode},
                    onSelectionChanged: (s) => setState(() {
                      _mode = s.first;
                      _error = null;
                      _info = null;
                    }),
                  ),
                  const SizedBox(height: 14),
                  TextField(
                    key: const Key('cloud_sync_email_field'),
                    controller: _emailCtrl,
                    keyboardType: TextInputType.emailAddress,
                    style: OledTokens.trackSubtitle.copyWith(
                      color: Colors.white,
                    ),
                    decoration: _fieldDecoration('Email address'),
                  ),
                  const SizedBox(height: 10),
                  TextField(
                    key: const Key('cloud_sync_password_field'),
                    controller: _passwordCtrl,
                    obscureText: true,
                    style: OledTokens.trackSubtitle.copyWith(
                      color: Colors.white,
                    ),
                    decoration: _fieldDecoration('Password (min 8 characters)'),
                  ),
                  if (_mode == _AuthViewMode.signUp) ...[
                    const SizedBox(height: 10),
                    TextField(
                      controller: _confirmCtrl,
                      obscureText: true,
                      style: OledTokens.trackSubtitle.copyWith(
                        color: Colors.white,
                      ),
                      decoration: _fieldDecoration('Confirm password'),
                    ),
                  ],
                  const SizedBox(height: 14),
                  FilledButton(
                    key: const Key('cloud_sync_submit_button'),
                    onPressed: _busy ? null : _submitAuth,
                    style: FilledButton.styleFrom(
                      backgroundColor: Colors.white,
                      foregroundColor: OledTokens.oledBlack,
                      padding: const EdgeInsets.symmetric(vertical: 14),
                    ),
                    child: _busy
                        ? const SizedBox(
                            width: 18,
                            height: 18,
                            child: CircularProgressIndicator(
                              strokeWidth: 2,
                              color: OledTokens.oledBlack,
                            ),
                          )
                        : Text(
                            _mode == _AuthViewMode.signUp
                                ? 'Create Sync Account'
                                : 'Sign In & Merge Library',
                          ),
                  ),
                  TextButton(
                    onPressed: () => setState(() {
                      _mode = _AuthViewMode.forgotPassword;
                      _error = null;
                      _info = null;
                    }),
                    child: const Text('Forgot password?'),
                  ),
                ],
              ],
            ),
          ),
        ),
      ),
    );
  }
}
