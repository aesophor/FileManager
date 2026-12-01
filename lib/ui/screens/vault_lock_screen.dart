import 'dart:async';
import 'dart:math';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import '../../services/vault_service.dart';
import 'vault_explorer_screen.dart';

class VaultLockScreen extends StatefulWidget {
  const VaultLockScreen({super.key});

  @override
  State<VaultLockScreen> createState() => _VaultLockScreenState();
}

class _VaultLockScreenState extends State<VaultLockScreen> with SingleTickerProviderStateMixin {
  bool _isPasswordSet = false;
  bool _checkingPasswordStatus = true;
  
  // Setup Flow State
  bool _isConfirmMode = false;
  String _tempPassword = '';
  
  // Input State
  String _inputBuffer = '';
  String _message = 'Enter Password to Unlock';
  bool _isError = false;

  late final AnimationController _shakeController;

  @override
  void initState() {
    super.initState();
    _shakeController = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 350),
    );
    _checkPasswordStatus();
  }

  @override
  void dispose() {
    _shakeController.dispose();
    super.dispose();
  }

  Future<void> _checkPasswordStatus() async {
    final isSet = await VaultService.isPasswordSet();
    if (mounted) {
      setState(() {
        _isPasswordSet = isSet;
        _checkingPasswordStatus = false;
        _message = isSet ? 'Enter PIN to unlock the vault' : 'Set your 4-digit vault PIN';
      });
    }
  }

  void _onKeyPress(String key) {
    if (_inputBuffer.length >= 8) return;
    HapticFeedback.lightImpact();
    setState(() {
      _isError = false;
      _inputBuffer += key;
    });

    if (_inputBuffer.length == 4 && !_isPasswordSet && !_isConfirmMode) {
      // First time set password: proceed to confirm
      Future.delayed(const Duration(milliseconds: 200), () {
        setState(() {
          _tempPassword = _inputBuffer;
          _inputBuffer = '';
          _isConfirmMode = true;
          _message = 'Confirm your 4-digit PIN';
        });
      });
    } else if (_inputBuffer.length == 4 && !_isPasswordSet && _isConfirmMode) {
      // Confirm password matching check
      Future.delayed(const Duration(milliseconds: 200), () async {
        if (_inputBuffer == _tempPassword) {
          HapticFeedback.mediumImpact();
          await VaultService.setPassword(_inputBuffer);
          if (mounted) {
            setState(() {
              _isPasswordSet = true;
              _isConfirmMode = false;
              _message = 'PIN Set Successfully!';
            });
            _unlockWallet(_inputBuffer);
          }
        } else {
          HapticFeedback.heavyImpact();
          _shakeController.forward(from: 0.0);
          setState(() {
            _inputBuffer = '';
            _isError = true;
            _message = 'PINs do not match. Try again!';
          });
        }
      });
    } else if (_inputBuffer.length == 4 && _isPasswordSet) {
      // Unlock verification check
      Future.delayed(const Duration(milliseconds: 200), () async {
        final success = await VaultService.verifyPassword(_inputBuffer);
        if (success) {
          HapticFeedback.mediumImpact();
          _unlockWallet(_inputBuffer);
        } else {
          HapticFeedback.heavyImpact();
          _shakeController.forward(from: 0.0);
          setState(() {
            _inputBuffer = '';
            _isError = true;
            _message = 'Incorrect PIN. Try again!';
          });
        }
      });
    }
  }

  void _onDelete() {
    if (_inputBuffer.isEmpty) return;
    HapticFeedback.selectionClick();
    setState(() {
      _isError = false;
      _inputBuffer = _inputBuffer.substring(0, _inputBuffer.length - 1);
    });
  }

  void _onClear() {
    HapticFeedback.mediumImpact();
    setState(() {
      _inputBuffer = '';
      _isError = false;
    });
  }

  void _unlockWallet(String password) {
    Navigator.pushReplacement(
      context,
      PageRouteBuilder(
        transitionDuration: const Duration(milliseconds: 400),
        pageBuilder: (context, animation, secondaryAnimation) => VaultExplorerScreen(password: password),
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

  @override
  Widget build(BuildContext context) {
    // Hardware keyboard (Q25): type the PIN digits, Backspace deletes
    return Focus(
      autofocus: true,
      onKeyEvent: _onHardwareKey,
      child: Builder(builder: _buildLock),
    );
  }

  KeyEventResult _onHardwareKey(FocusNode node, KeyEvent event) {
    if (event is! KeyDownEvent && event is! KeyRepeatEvent) return KeyEventResult.ignored;
    if (_checkingPasswordStatus) return KeyEventResult.ignored;
    final key = event.logicalKey;
    if (key == LogicalKeyboardKey.backspace || key == LogicalKeyboardKey.delete) {
      _onDelete();
      return KeyEventResult.handled;
    }
    // Digits typed directly or via the keyboard's number layer (Alt / Sym)
    final ch = event.character;
    if (ch != null && ch.length == 1 && '0123456789'.contains(ch)) {
      if (event is KeyDownEvent) _onKeyPress(ch);
      return KeyEventResult.handled;
    }
    final digitKeys = {
      LogicalKeyboardKey.digit0: '0', LogicalKeyboardKey.digit1: '1', LogicalKeyboardKey.digit2: '2',
      LogicalKeyboardKey.digit3: '3', LogicalKeyboardKey.digit4: '4', LogicalKeyboardKey.digit5: '5',
      LogicalKeyboardKey.digit6: '6', LogicalKeyboardKey.digit7: '7', LogicalKeyboardKey.digit8: '8',
      LogicalKeyboardKey.digit9: '9', LogicalKeyboardKey.numpad0: '0', LogicalKeyboardKey.numpad1: '1',
      LogicalKeyboardKey.numpad2: '2', LogicalKeyboardKey.numpad3: '3', LogicalKeyboardKey.numpad4: '4',
      LogicalKeyboardKey.numpad5: '5', LogicalKeyboardKey.numpad6: '6', LogicalKeyboardKey.numpad7: '7',
      LogicalKeyboardKey.numpad8: '8', LogicalKeyboardKey.numpad9: '9',
    };
    // Q25 (BlackBerry-style) number layer without Alt: W E R / S D F / Z X C = 1-9
    final letterDigits = {
      LogicalKeyboardKey.keyW: '1', LogicalKeyboardKey.keyE: '2', LogicalKeyboardKey.keyR: '3',
      LogicalKeyboardKey.keyS: '4', LogicalKeyboardKey.keyD: '5', LogicalKeyboardKey.keyF: '6',
      LogicalKeyboardKey.keyZ: '7', LogicalKeyboardKey.keyX: '8', LogicalKeyboardKey.keyC: '9',
    };
    final digit = digitKeys[key] ?? letterDigits[key];
    if (digit != null) {
      if (event is KeyDownEvent) _onKeyPress(digit);
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }

  Widget _buildLock(BuildContext context) {
    final theme = Theme.of(context);
    final isDark = theme.brightness == Brightness.dark;

    if (_checkingPasswordStatus) {
      return const Scaffold(
        body: Center(
          child: CircularProgressIndicator(),
        ),
      );
    }

    final compact = MediaQuery.of(context).size.height < 640;

    final header = Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Container(
            padding: EdgeInsets.all(compact ? 14 : 20),
            decoration: BoxDecoration(
              color: theme.colorScheme.primary.withOpacity(0.12),
              shape: BoxShape.circle,
              boxShadow: [
                BoxShadow(
                  color: theme.colorScheme.primary.withOpacity(0.08),
                  blurRadius: 24,
                  spreadRadius: 2,
                ),
              ],
            ),
            child: Icon(
              Icons.lock_outline,
              size: compact ? 36 : 48,
              color: theme.colorScheme.primary,
            ),
          ),
          SizedBox(height: compact ? 12 : 20),
          Text(
            'Secure Vault',
            style: theme.textTheme.headlineMedium?.copyWith(
              fontWeight: FontWeight.bold,
              letterSpacing: 0.5,
            ),
          ),
          const SizedBox(height: 8),
          Text(
            _message,
            style: TextStyle(
              fontSize: 14.5,
              fontWeight: FontWeight.w600,
              color: _isError 
                  ? theme.colorScheme.error 
                  : theme.colorScheme.onSurface.withOpacity(0.6),
            ),
          ),
        ],
      );

    final pinDots = ShakeWidget(
        controller: _shakeController,
        child: Row(
          mainAxisAlignment: MainAxisAlignment.center,
          children: List.generate(4, (index) {
            final isFilled = index < _inputBuffer.length;
            return AnimatedContainer(
              duration: const Duration(milliseconds: 180),
              margin: const EdgeInsets.symmetric(horizontal: 12),
              width: 16,
              height: 16,
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                color: isFilled 
                    ? theme.colorScheme.primary 
                    : Colors.transparent,
                border: Border.all(
                  color: isFilled 
                      ? theme.colorScheme.primary 
                      : theme.colorScheme.onSurface.withOpacity(0.24),
                  width: 2,
                ),
                boxShadow: isFilled
                    ? [
                        BoxShadow(
                          color: theme.colorScheme.primary.withOpacity(0.4),
                          blurRadius: 10,
                          spreadRadius: 1,
                        ),
                      ]
                    : null,
              ),
            );
          }),
        ),
      );

    return Scaffold(
      body: Container(
        decoration: BoxDecoration(
          gradient: LinearGradient(
            colors: isDark
                ? [const Color(0xFF0F172A), const Color(0xFF1E293B), const Color(0xFF020617)]
                : [theme.colorScheme.primaryContainer.withOpacity(0.4), theme.colorScheme.surface, theme.colorScheme.surface],
            begin: Alignment.topLeft,
            end: Alignment.bottomRight,
          ),
        ),
        child: SafeArea(
          child: compact
              // Short / square screens: info on the left, keypad on the right
              ? Column(
                  children: [
                    Align(
                      alignment: Alignment.topLeft,
                      child: Padding(
                        padding: const EdgeInsets.only(left: 12.0, top: 12.0),
                        child: IconButton(
                          icon: const Icon(Icons.arrow_back, size: 26),
                          onPressed: () => Navigator.pop(context),
                        ),
                      ),
                    ),
                    Expanded(
                      child: Row(
                        children: [
                          Expanded(
                            child: Column(
                              mainAxisAlignment: MainAxisAlignment.center,
                              children: [
                                header,
                                const SizedBox(height: 24),
                                pinDots,
                              ],
                            ),
                          ),
                          Padding(
                            padding: const EdgeInsets.only(right: 24, bottom: 16),
                            child: _buildKeypad(theme, compact: true),
                          ),
                        ],
                      ),
                    ),
                  ],
                )
              : Column(
                  children: [
                    Align(
                      alignment: Alignment.topLeft,
                      child: Padding(
                        padding: const EdgeInsets.only(left: 12.0, top: 12.0),
                        child: IconButton(
                          icon: const Icon(Icons.arrow_back, size: 26),
                          onPressed: () => Navigator.pop(context),
                        ),
                      ),
                    ),
                    const Spacer(),
                    header,
                    const SizedBox(height: 36),
                    pinDots,
                    const Spacer(flex: 2),
                    _buildKeypad(theme),
                    const SizedBox(height: 24),
                  ],
                ),
        ),
      ),
    );
  }

  Widget _buildKeypad(ThemeData theme, {bool compact = false}) {
    // Compact: rows sized to the keys with fixed gaps (no full-width stretch)
    Widget row(List<Widget> keys) => compact
        ? Row(mainAxisSize: MainAxisSize.min, children: [keys[0], const SizedBox(width: 20), keys[1], const SizedBox(width: 20), keys[2]])
        : Row(mainAxisAlignment: MainAxisAlignment.spaceBetween, children: keys);
    final gap = SizedBox(height: compact ? 10 : 16);
    return Container(
      padding: EdgeInsets.symmetric(horizontal: compact ? 0 : 48.0),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          row([
              _buildKeyButton('1'),
              _buildKeyButton('2'),
              _buildKeyButton('3'),
          ]),
          gap,
          row([
              _buildKeyButton('4'),
              _buildKeyButton('5'),
              _buildKeyButton('6'),
          ]),
          gap,
          row([
              _buildKeyButton('7'),
              _buildKeyButton('8'),
              _buildKeyButton('9'),
          ]),
          gap,
          row([
              _buildActionKeyButton(
                icon: Icons.clear_rounded,
                onPressed: _onClear,
                tooltip: 'Clear All',
              ),
              _buildKeyButton('0'),
              _buildActionKeyButton(
                icon: Icons.backspace_rounded,
                onPressed: _onDelete,
                tooltip: 'Backspace',
              ),
          ]),
        ],
      ),
    );
  }

  Widget _buildKeyButton(String label) {
    final theme = Theme.of(context);
    final isDark = theme.brightness == Brightness.dark;

    return Material(
      color: Colors.transparent,
      child: InkWell(
        onTap: () => _onKeyPress(label),
        borderRadius: BorderRadius.circular(40),
        splashColor: theme.colorScheme.primary.withOpacity(0.12),
        highlightColor: theme.colorScheme.primary.withOpacity(0.06),
        child: Container(
          width: 72,
          height: 72,
          decoration: BoxDecoration(
            shape: BoxShape.circle,
            border: Border.all(
              color: theme.colorScheme.outline.withOpacity(0.1),
              width: 1.5,
            ),
            color: isDark 
                ? Colors.white.withOpacity(0.02) 
                : Colors.black.withOpacity(0.01),
          ),
          child: Center(
            child: Text(
              label,
              style: const TextStyle(
                fontSize: 28,
                fontWeight: FontWeight.bold,
                letterSpacing: 0.5,
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildActionKeyButton({
    required IconData icon,
    required VoidCallback onPressed,
    required String tooltip,
  }) {
    final theme = Theme.of(context);

    return Material(
      color: Colors.transparent,
      child: InkWell(
        onTap: onPressed,
        borderRadius: BorderRadius.circular(40),
        splashColor: theme.colorScheme.primary.withOpacity(0.12),
        highlightColor: theme.colorScheme.primary.withOpacity(0.06),
        child: Container(
          width: 72,
          height: 72,
          decoration: const BoxDecoration(
            shape: BoxShape.circle,
          ),
          child: Center(
            child: Icon(
              icon,
              size: 24,
              color: theme.colorScheme.onSurface.withOpacity(0.6),
            ),
          ),
        ),
      ),
    );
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
