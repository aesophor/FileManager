import 'dart:async';
import 'dart:math';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import '../../services/vault_service.dart';
import 'vault_explorer_screen.dart';

enum _Step {
  loading,

  /// First use: choose a passphrase
  create,

  /// Vault from before passphrases: enter the old PIN once
  oldPin,

  /// Old PIN accepted: choose a passphrase, then old files are re-encrypted
  upgrade,

  /// Normal unlock
  unlock,

  /// Re-encrypting old files
  migrating,
}

class VaultLockScreen extends StatefulWidget {
  const VaultLockScreen({super.key});

  @override
  State<VaultLockScreen> createState() => _VaultLockScreenState();
}

class _VaultLockScreenState extends State<VaultLockScreen> with SingleTickerProviderStateMixin {
  _Step _step = _Step.loading;
  final _field = TextEditingController();
  final _confirm = TextEditingController();
  final _fieldFocus = FocusNode();
  bool _obscure = true;
  bool _busy = false;
  String? _error;
  String _oldPin = '';
  int _migrateDone = 0;
  int _migrateTotal = 0;

  Duration _lockout = Duration.zero;
  Timer? _lockoutTimer;

  late final AnimationController _shakeController;

  @override
  void initState() {
    super.initState();
    _shakeController = AnimationController(vsync: this, duration: const Duration(milliseconds: 350));
    _init();
  }

  @override
  void dispose() {
    _lockoutTimer?.cancel();
    _shakeController.dispose();
    _field.dispose();
    _confirm.dispose();
    _fieldFocus.dispose();
    super.dispose();
  }

  Future<void> _init() async {
    final state = await VaultService.state();
    await _refreshLockout();
    if (!mounted) return;
    setState(() {
      _step = switch (state) {
        VaultState.none => _Step.create,
        VaultState.legacyPin => _Step.oldPin,
        VaultState.passphrase => _Step.unlock,
      };
    });
    _fieldFocus.requestFocus();
  }

  Future<void> _refreshLockout() async {
    final left = await VaultService.lockoutRemaining();
    if (!mounted) return;
    setState(() => _lockout = left);
    _lockoutTimer?.cancel();
    if (left > Duration.zero) {
      _lockoutTimer = Timer.periodic(const Duration(seconds: 1), (t) async {
        final left = await VaultService.lockoutRemaining();
        if (!mounted) return;
        setState(() => _lockout = left);
        if (left == Duration.zero) {
          t.cancel();
          _fieldFocus.requestFocus();
        }
      });
    }
  }

  void _fail(String message) {
    if (!mounted) return;
    HapticFeedback.heavyImpact();
    _shakeController.forward(from: 0);
    setState(() {
      _error = message;
      _busy = false;
    });
    _field.clear();
    _fieldFocus.requestFocus();
  }

  Future<void> _wrongTry(String message) async {
    final wait = await VaultService.recordFailure();
    if (!mounted) return;
    _fail(message);
    if (wait > Duration.zero) await _refreshLockout();
  }

  /// Checks a new passphrase + confirmation; returns it or null (error shown).
  String? _newPassphrase() {
    final a = _field.text;
    if (a.length < VaultService.minPassphraseLength) {
      _fail('Use at least ${VaultService.minPassphraseLength} characters');
      _confirm.clear();
      return null;
    }
    if (a != _confirm.text) {
      _fail("Passphrases don't match");
      _confirm.clear();
      return null;
    }
    return a;
  }

  Future<void> _submit() async {
    if (_busy || _lockout > Duration.zero) return;
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      switch (_step) {
        case _Step.create:
          final pass = _newPassphrase();
          if (pass == null) return;
          final vault = await VaultService.create(pass);
          if (mounted) _open(vault);
        case _Step.oldPin:
          final ok = await VaultService.verifyLegacyPin(_field.text);
          if (!mounted) return;
          if (ok) {
            await VaultService.recordSuccess();
            if (!mounted) return;
            _oldPin = _field.text;
            _field.clear();
            setState(() {
              _step = _Step.upgrade;
              _busy = false;
            });
            _fieldFocus.requestFocus();
          } else {
            await _wrongTry('Incorrect PIN');
          }
        case _Step.upgrade:
          final pass = _newPassphrase();
          if (pass == null) return;
          final vault = await VaultService.upgradeFromPin(_oldPin, pass);
          _oldPin = '';
          if (mounted) await _migrateThenOpen(vault);
        case _Step.unlock:
          try {
            final vault = await VaultService.unlock(_field.text);
            await VaultService.recordSuccess();
            if (!mounted) return;
            if (await VaultService.hasOldFiles()) {
              await _migrateThenOpen(vault);
            } else {
              _open(vault);
            }
          } on WrongPassphraseException {
            await _wrongTry('Wrong passphrase');
          }
        case _Step.loading:
        case _Step.migrating:
          break;
      }
    } on VaultLockedException {
      // Delay still running (e.g. the screen was reopened): show the countdown
      _fail('');
      await _refreshLockout();
    } catch (e) {
      _fail('Error: $e');
    }
  }

  Future<void> _migrateThenOpen(VaultKey vault) async {
    setState(() => _step = _Step.migrating);
    String? problem;
    try {
      final failed = await VaultService.migrateOldFiles(vault, onProgress: (done, total) {
        if (mounted) {
          setState(() {
            _migrateDone = done;
            _migrateTotal = total;
          });
        }
      });
      if (failed > 0) problem = "$failed old file(s) couldn't be converted to AES yet; they'll be retried next time.";
    } catch (e) {
      // The vault itself is fine (old files stay as they were): open it anyway
      problem = 'Converting old files failed ($e); they will be retried next time.';
    }
    if (!mounted) return;
    if (problem != null) {
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(problem), behavior: SnackBarBehavior.floating));
    }
    _open(vault);
  }

  void _open(VaultKey vault) {
    if (!mounted) return;
    _field.clear();
    _confirm.clear();
    Navigator.pushReplacement(
      context,
      PageRouteBuilder(
        transitionDuration: const Duration(milliseconds: 400),
        pageBuilder: (context, animation, secondaryAnimation) => VaultExplorerScreen(vault: vault),
        transitionsBuilder: (context, animation, secondaryAnimation, child) {
          return FadeTransition(
            opacity: animation,
            child: ScaleTransition(
              scale: Tween<double>(begin: 0.95, end: 1.0).animate(CurvedAnimation(parent: animation, curve: Curves.easeOutCubic)),
              child: child,
            ),
          );
        },
      ),
    );
  }

  String get _message => switch (_step) {
        _Step.create => 'Choose a passphrase for the vault',
        _Step.oldPin => 'Enter your old 4-digit PIN',
        _Step.upgrade => 'PINs are replaced by passphrases: choose one. Your files will be re-encrypted with AES-256.',
        _Step.unlock => 'Enter your passphrase',
        _Step.migrating => 'Encrypting your files with AES-256…',
        _Step.loading => '',
      };

  String get _buttonLabel => switch (_step) {
        _Step.create || _Step.upgrade => 'Create Vault Passphrase',
        _ => 'Unlock',
      };

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final isDark = theme.brightness == Brightness.dark;
    final muted = theme.colorScheme.onSurface.withValues(alpha: 0.6);

    Widget body;
    if (_step == _Step.loading) {
      body = const Center(child: CircularProgressIndicator());
    } else {
      final newPass = _step == _Step.create || _step == _Step.upgrade;
      final pin = _step == _Step.oldPin;
      final locked = _lockout > Duration.zero;
      body = Center(
        child: SingleChildScrollView(
          padding: const EdgeInsets.symmetric(horizontal: 32, vertical: 16),
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 420),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Container(
                  padding: const EdgeInsets.all(14),
                  decoration: BoxDecoration(
                    color: theme.colorScheme.primary.withValues(alpha: 0.12),
                    shape: BoxShape.circle,
                  ),
                  child: Icon(Icons.lock_outline, size: 36, color: theme.colorScheme.primary),
                ),
                const SizedBox(height: 12),
                Text(
                  'Secure Vault',
                  style: theme.textTheme.headlineSmall?.copyWith(fontWeight: FontWeight.bold, letterSpacing: 0.5),
                ),
                const SizedBox(height: 8),
                Text(
                  _message,
                  textAlign: TextAlign.center,
                  style: TextStyle(fontSize: 14, fontWeight: FontWeight.w600, color: muted),
                ),
                const SizedBox(height: 20),
                if (_step == _Step.migrating) ...[
                  LinearProgressIndicator(
                    value: _migrateTotal == 0 ? null : _migrateDone / _migrateTotal,
                  ),
                  const SizedBox(height: 8),
                  Text('$_migrateDone of $_migrateTotal', style: TextStyle(color: muted)),
                ] else ...[
                  ShakeWidget(
                    controller: _shakeController,
                    child: TextField(
                      controller: _field,
                      focusNode: _fieldFocus,
                      enabled: !_busy && !locked,
                      obscureText: _obscure,
                      enableSuggestions: false,
                      autocorrect: false,
                      keyboardType: pin ? TextInputType.number : TextInputType.visiblePassword,
                      inputFormatters: pin ? [_PinFormatter()] : null,
                      textInputAction: newPass ? TextInputAction.next : TextInputAction.done,
                      onSubmitted: (_) => newPass ? null : _submit(),
                      // Old PIN: checked as soon as all 4 digits are in, like before
                      onChanged: pin ? (v) => v.length == 4 ? _submit() : null : null,
                      decoration: InputDecoration(
                        labelText: pin ? 'PIN' : (newPass ? 'New passphrase' : 'Passphrase'),
                        border: OutlineInputBorder(borderRadius: BorderRadius.circular(14)),
                        // Not in the focus order: Enter / Tab go from field to field
                        suffixIcon: ExcludeFocus(
                          child: IconButton(
                            tooltip: _obscure ? 'Show' : 'Hide',
                            icon: Icon(_obscure ? Icons.visibility_outlined : Icons.visibility_off_outlined),
                            onPressed: () => setState(() => _obscure = !_obscure),
                          ),
                        ),
                      ),
                    ),
                  ),
                  if (newPass) ...[
                    const SizedBox(height: 12),
                    TextField(
                      controller: _confirm,
                      enabled: !_busy,
                      obscureText: _obscure,
                      enableSuggestions: false,
                      autocorrect: false,
                      keyboardType: TextInputType.visiblePassword,
                      onSubmitted: (_) => _submit(),
                      decoration: InputDecoration(
                        labelText: 'Confirm passphrase',
                        border: OutlineInputBorder(borderRadius: BorderRadius.circular(14)),
                      ),
                    ),
                    const SizedBox(height: 8),
                    Text(
                      'At least ${VaultService.minPassphraseLength} characters; a few random words is strong. '
                      "There's no way to recover the vault without it.",
                      textAlign: TextAlign.center,
                      style: theme.textTheme.bodySmall?.copyWith(color: muted),
                    ),
                  ],
                  const SizedBox(height: 8),
                  SizedBox(
                    height: 20,
                    child: Text(
                      locked ? 'Too many tries. Try again in ${_fmt(_lockout)}' : (_error ?? ''),
                      style: TextStyle(color: theme.colorScheme.error, fontWeight: FontWeight.w600),
                    ),
                  ),
                  const SizedBox(height: 8),
                  SizedBox(
                    width: double.infinity,
                    height: 48,
                    child: FilledButton(
                      onPressed: _busy || locked ? null : _submit,
                      style: FilledButton.styleFrom(
                        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
                      ),
                      child: _busy
                          ? const SizedBox(width: 20, height: 20, child: CircularProgressIndicator(strokeWidth: 2))
                          : Text(_buttonLabel, style: const TextStyle(fontWeight: FontWeight.bold)),
                    ),
                  ),
                ],
              ],
            ),
          ),
        ),
      );
    }

    return PopScope(
      // Don't leave half-way through re-encrypting
      canPop: _step != _Step.migrating && !_busy,
      child: Scaffold(
        body: Container(
          decoration: BoxDecoration(
            gradient: LinearGradient(
              colors: isDark
                  ? [const Color(0xFF0F172A), const Color(0xFF1E293B), const Color(0xFF020617)]
                  : [theme.colorScheme.primaryContainer.withValues(alpha: 0.4), theme.colorScheme.surface, theme.colorScheme.surface],
              begin: Alignment.topLeft,
              end: Alignment.bottomRight,
            ),
          ),
          child: SafeArea(
            child: Stack(
              children: [
                body,
                if (_step != _Step.migrating && !_busy)
                  Positioned(
                    left: 12,
                    top: 12,
                    child: IconButton(
                      icon: const Icon(Icons.arrow_back, size: 26),
                      onPressed: () => Navigator.pop(context),
                    ),
                  ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  static String _fmt(Duration d) {
    final s = d.inSeconds + (d.inMilliseconds % 1000 > 0 ? 1 : 0);
    return '${s ~/ 60}:${(s % 60).toString().padLeft(2, '0')}';
  }
}

/// Old PIN on the Q25 keyboard: digits, or the number layer's letters without Alt
/// (W E R / S D F / Z X C = 1-9); max 4.
class _PinFormatter extends TextInputFormatter {
  static const _letters = {'w': '1', 'e': '2', 'r': '3', 's': '4', 'd': '5', 'f': '6', 'z': '7', 'x': '8', 'c': '9'};

  @override
  TextEditingValue formatEditUpdate(TextEditingValue oldValue, TextEditingValue newValue) {
    final out = StringBuffer();
    for (final ch in newValue.text.toLowerCase().split('')) {
      final d = '0123456789'.contains(ch) ? ch : _letters[ch];
      if (d != null && out.length < 4) out.write(d);
    }
    final text = out.toString();
    return TextEditingValue(text: text, selection: TextSelection.collapsed(offset: text.length));
  }
}

// Shake Animation Helper Widget
class ShakeWidget extends StatefulWidget {
  final Widget child;
  final Duration duration;
  final double shakeCount;
  final double shakeOffset;
  final AnimationController controller;

  const ShakeWidget({
    super.key,
    required this.child,
    required this.controller,
    this.duration = const Duration(milliseconds: 350),
    this.shakeCount = 3,
    this.shakeOffset = 16.0,
  });

  @override
  State<ShakeWidget> createState() => _ShakeWidgetState();
}

class _ShakeWidgetState extends State<ShakeWidget> {
  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: widget.controller,
      builder: (context, child) {
        final sineValue = sin(widget.shakeCount * 2 * pi * widget.controller.value);
        return Transform.translate(
          offset: Offset(sineValue * widget.shakeOffset, 0),
          child: child,
        );
      },
      child: widget.child,
    );
  }
}
