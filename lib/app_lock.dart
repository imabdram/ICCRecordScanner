// App lock: PIN (4-6 digits, salted SHA-256) + optional biometric, auto-lock delay.
import 'dart:async';
import 'dart:convert';
import 'dart:math' as math;

import 'package:crypto/crypto.dart';
import 'package:flutter/material.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:local_auth/local_auth.dart';

const appLockDelayChoices = <int>[0, 1, 5, 15, 30];

String appLockDelayLabel(int minutes) {
  if (minutes == 0) return 'Immediately';
  if (minutes == 1) return 'After 1 minute';
  return 'After $minutes minutes';
}

class AppLockController extends ChangeNotifier {
  static const _kEnabled = 'app_lock_enabled';
  static const _kDelay = 'app_lock_after_minutes';
  static const _kBiometric = 'app_unlock_biometric';
  static const _kSalt = 'app_pin_salt';
  static const _kHash = 'app_pin_hash';
  static const _kAttempts = 'app_wrong_attempts';
  static const _kLockoutUntil = 'app_lockout_until';
  static const _kLastBackground = 'app_last_background_time';

  static const maxWrongAttempts = 5;
  static const lockoutSeconds = 30;

  final FlutterSecureStorage _storage = const FlutterSecureStorage(
    aOptions: AndroidOptions(encryptedSharedPreferences: true),
  );
  final LocalAuthentication _auth = LocalAuthentication();

  bool _enabled = false;
  int _delayMinutes = 5;
  bool _biometric = false;
  String _salt = '';
  String _hash = '';
  bool _locked = false;
  int _wrongAttempts = 0;
  DateTime? _lockoutUntil;
  DateTime _lastBackground = DateTime.now();
  bool _loaded = false;
  Timer? _tick;

  bool get enabled => _enabled;
  bool get biometricEnabled => _biometric;
  bool get isLocked => _locked;
  bool get pinIsSet => _hash.isNotEmpty;
  int get delayMinutes => _delayMinutes;
  int get wrongAttempts => _wrongAttempts;
  bool get loaded => _loaded;

  int get remainingLockoutSeconds {
    final until = _lockoutUntil;
    if (until == null) return 0;
    final left = until.difference(DateTime.now()).inSeconds;
    return left > 0 ? left + 1 : 0;
  }

  /// Reads the stored settings. If the lock is on, the app starts locked.
  Future<void> init() async {
    try {
      _enabled = (await _storage.read(key: _kEnabled)) == 'true';
      _delayMinutes = int.tryParse(await _storage.read(key: _kDelay) ?? '') ?? 5;
      _biometric = (await _storage.read(key: _kBiometric)) == 'true';
      _salt = await _storage.read(key: _kSalt) ?? '';
      _hash = await _storage.read(key: _kHash) ?? '';
      _wrongAttempts = int.tryParse(await _storage.read(key: _kAttempts) ?? '') ?? 0;
      final until = await _storage.read(key: _kLockoutUntil);
      _lockoutUntil = until == null ? null : DateTime.tryParse(until);
      _locked = _enabled && _hash.isNotEmpty;
    } catch (_) {
      _enabled = false;
      _hash = '';
      _locked = false;
    }
    _loaded = true;
    notifyListeners();
  }

  Future<void> _save() async {
    try {
      await _storage.write(key: _kEnabled, value: _enabled ? 'true' : 'false');
      await _storage.write(key: _kDelay, value: _delayMinutes.toString());
      await _storage.write(key: _kBiometric, value: _biometric ? 'true' : 'false');
      await _storage.write(key: _kSalt, value: _salt);
      await _storage.write(key: _kHash, value: _hash);
      await _storage.write(key: _kAttempts, value: _wrongAttempts.toString());
      await _storage.write(key: _kLockoutUntil, value: _lockoutUntil?.toIso8601String() ?? '');
      await _storage.write(key: _kLastBackground, value: _lastBackground.toIso8601String());
    } catch (_) {
      // Storage failures leave the in-memory state working for this session.
    }
  }

  String _newSalt() {
    final r = math.Random.secure();
    return base64Encode(List<int>.generate(16, (_) => r.nextInt(256)));
  }

  String _hashPin(String pin) => sha256.convert(utf8.encode('$_salt$pin')).toString();

  /// Sets or changes the PIN. When a PIN already exists the old one is required.
  Future<String?> setPin(String newPin, String confirm, {String? oldPin}) async {
    if (_hash.isNotEmpty) {
      if (oldPin == null || oldPin.isEmpty) return 'Enter your current PIN.';
      if (_hashPin(oldPin) != _hash) return 'Current PIN is wrong.';
    }
    if (!RegExp(r'^[0-9]{4,6}$').hasMatch(newPin)) return 'PIN must be 4 to 6 digits.';
    if (newPin != confirm) return 'The two PINs do not match.';
    _salt = _newSalt();
    _hash = _hashPin(newPin);
    _wrongAttempts = 0;
    _lockoutUntil = null;
    await _save();
    notifyListeners();
    return null;
  }

  Future<void> setEnabled(bool on) async {
    if (on && !pinIsSet) return;
    _enabled = on;
    if (!on) {
      _locked = false;
      _biometric = false;
      _wrongAttempts = 0;
      _lockoutUntil = null;
    }
    await _save();
    notifyListeners();
  }

  Future<void> setDelay(int minutes) async {
    if (!appLockDelayChoices.contains(minutes)) return;
    _delayMinutes = minutes;
    await _save();
    notifyListeners();
  }

  Future<void> setBiometric(bool on) async {
    _biometric = on;
    await _save();
    notifyListeners();
  }

  Future<bool> deviceSupportsBiometric() async {
    try {
      return await _auth.isDeviceSupported() && await _auth.canCheckBiometrics;
    } catch (_) {
      return false;
    }
  }

  Future<void> lockNow() async {
    if (!_enabled || !pinIsSet) return;
    _locked = true;
    notifyListeners();
  }

  /// Called when the app goes to the background.
  Future<void> onBackground() async {
    if (!_enabled || !pinIsSet) return;
    _lastBackground = DateTime.now();
    if (_delayMinutes == 0) _locked = true;
    await _save();
    notifyListeners();
  }

  /// Called when the app returns to the foreground. Locks if the delay passed.
  Future<void> onResume() async {
    if (!_enabled || !pinIsSet) return;
    final elapsed = DateTime.now().difference(_lastBackground);
    if (_delayMinutes == 0 || elapsed >= Duration(minutes: _delayMinutes)) {
      if (!_locked) {
        _locked = true;
        notifyListeners();
      }
    }
  }

  /// Checks a PIN from the lock screen. Returns true when it was correct.
  Future<bool> unlockWithPin(String pin) async {
    if (remainingLockoutSeconds > 0) return false;
    if (_hash.isNotEmpty && _hashPin(pin) == _hash) {
      await _unlock();
      return true;
    }
    _wrongAttempts += 1;
    if (_wrongAttempts >= maxWrongAttempts) {
      _lockoutUntil = DateTime.now().add(const Duration(seconds: lockoutSeconds));
      _wrongAttempts = maxWrongAttempts;
      _startTick();
    }
    await _save();
    notifyListeners();
    return false;
  }

  void _startTick() {
    _tick?.cancel();
    _tick = Timer.periodic(const Duration(seconds: 1), (t) {
      if (remainingLockoutSeconds <= 0) {
        t.cancel();
        _lockoutUntil = null;
        _wrongAttempts = 0;
        _save();
      }
      notifyListeners();
    });
  }

  Future<void> _unlock() async {
    _locked = false;
    _wrongAttempts = 0;
    _lockoutUntil = null;
    _lastBackground = DateTime.now();
    await _save();
    notifyListeners();
  }

  /// Fingerprint / face unlock, only when enabled and the device supports it.
  Future<bool> unlockWithBiometric() async {
    if (!_biometric || remainingLockoutSeconds > 0) return false;
    if (!await deviceSupportsBiometric()) return false;
    try {
      final ok = await _auth.authenticate(
        localizedReason: 'Unlock SIM Registry',
        options: const AuthenticationOptions(biometricOnly: true, stickyAuth: true),
      );
      if (ok) await _unlock();
      return ok;
    } catch (_) {
      return false;
    }
  }

  /// Forgot PIN: the only way is signing out and setting a new PIN after login.
  Future<void> resetOnForgotPin() async {
    _enabled = false;
    _biometric = false;
    _hash = '';
    _salt = '';
    _wrongAttempts = 0;
    _lockoutUntil = null;
    _locked = false;
    await _save();
    notifyListeners();
  }

  @override
  void dispose() {
    _tick?.cancel();
    super.dispose();
  }
}

/// One controller for the whole app (read by Settings and the lock screen).
final AppLockController appLock = AppLockController();

/// Wraps the whole MaterialApp: watches the lifecycle and draws the lock screen
/// above every page and dialog while locked.
class AppLockGate extends StatefulWidget {
  const AppLockGate({super.key, required this.child});
  final Widget child;

  @override
  State<AppLockGate> createState() => _AppLockGateState();
}

class _AppLockGateState extends State<AppLockGate> with WidgetsBindingObserver {
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    appLock.addListener(_changed);
  }

  @override
  void dispose() {
    appLock.removeListener(_changed);
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  void _changed() {
    if (mounted) setState(() {});
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.paused || state == AppLifecycleState.hidden) {
      appLock.onBackground();
    } else if (state == AppLifecycleState.resumed) {
      appLock.onResume();
    }
  }

  @override
  Widget build(BuildContext context) {
    return Stack(
      children: [
        widget.child,
        if (appLock.isLocked && appLock.enabled && appLock.pinIsSet)
          const Positioned.fill(child: _LockScreen()),
      ],
    );
  }
}

class _LockScreen extends StatefulWidget {
  const _LockScreen();
  @override
  State<_LockScreen> createState() => _LockScreenState();
}

class _LockScreenState extends State<_LockScreen> {
  final _pin = TextEditingController();
  String? _error;
  bool _checking = false;
  bool _bioPossible = false;

  @override
  void initState() {
    super.initState();
    appLock.addListener(_changed);
    appLock.deviceSupportsBiometric().then((ok) {
      if (mounted) setState(() => _bioPossible = ok);
    });
  }

  @override
  void dispose() {
    appLock.removeListener(_changed);
    _pin.dispose();
    super.dispose();
  }

  void _changed() {
    if (mounted) setState(() {});
  }

  Future<void> _submit() async {
    final pin = _pin.text.trim();
    if (pin.length < 4) {
      setState(() => _error = 'Enter your 4 to 6 digit PIN.');
      return;
    }
    setState(() {
      _checking = true;
      _error = null;
    });
    final ok = await appLock.unlockWithPin(pin);
    if (!mounted) return;
    setState(() {
      _checking = false;
      if (!ok) {
        _pin.clear();
        final left = appLock.remainingLockoutSeconds;
        _error = left > 0
            ? 'Too many attempts. Try again in $left seconds.'
            : 'Wrong PIN — try again.';
      }
    });
  }

  Future<void> _bio() async {
    final ok = await appLock.unlockWithBiometric();
    if (!ok && mounted) {
      setState(() => _error = 'Fingerprint not recognised — use your PIN.');
    }
  }

  @override
  Widget build(BuildContext context) {
    final left = appLock.remainingLockoutSeconds;
    final lockedOut = left > 0;
    return DecoratedBox(
      decoration: const BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: [Color(0xFF4A0A11), Color(0xFF250A10), Color(0xFF120A0D)],
        ),
      ),
      child: SafeArea(
        child: Center(
          child: SingleChildScrollView(
            padding: const EdgeInsets.all(24),
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 360),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Container(
                    width: 76,
                    height: 76,
                    decoration: BoxDecoration(
                      color: Colors.white.withValues(alpha: .10),
                      shape: BoxShape.circle,
                      border: Border.all(color: Colors.white24),
                    ),
                    child: const Icon(Icons.lock_outline, color: Colors.white, size: 36),
                  ),
                  const SizedBox(height: 12),
                  const Text('SIM Registry is locked',
                      style: TextStyle(color: Colors.white, fontSize: 20, fontWeight: FontWeight.w700)),
                  const SizedBox(height: 6),
                  const Text('Enter your PIN to continue',
                      style: TextStyle(color: Color(0xFFB8C0CC), fontSize: 13)),
                  const SizedBox(height: 22),
                  TextField(
                    controller: _pin,
                    obscureText: true,
                    keyboardType: TextInputType.number,
                    maxLength: 6,
                    enabled: !lockedOut && !_checking,
                    autofocus: true,
                    textAlign: TextAlign.center,
                    style: const TextStyle(color: Colors.white, fontSize: 24, letterSpacing: 10),
                    onSubmitted: (_) => _submit(),
                    decoration: InputDecoration(
                      counterText: '',
                      hintText: '••••',
                      hintStyle: const TextStyle(color: Color(0xFFA68A91)),
                      filled: true,
                      fillColor: const Color(0xFF2A1A21),
                      border: OutlineInputBorder(borderRadius: BorderRadius.circular(12), borderSide: BorderSide.none),
                    ),
                  ),
                  if (_error != null) ...[
                    const SizedBox(height: 10),
                    Text(_error!, textAlign: TextAlign.center,
                        style: const TextStyle(color: Color(0xFFFFB4B9), fontSize: 12.5)),
                  ],
                  const SizedBox(height: 16),
                  SizedBox(
                    width: double.infinity,
                    height: 48,
                    child: FilledButton(
                      style: FilledButton.styleFrom(
                          backgroundColor: const Color(0xFFB30009),
                          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12))),
                      onPressed: lockedOut || _checking ? null : _submit,
                      child: _checking
                          ? const SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2, color: Colors.white))
                          : const Text('Unlock', style: TextStyle(color: Colors.white, fontWeight: FontWeight.w700)),
                    ),
                  ),
                  if (appLock.biometricEnabled && _bioPossible) ...[
                    const SizedBox(height: 10),
                    TextButton.icon(
                      onPressed: lockedOut ? null : _bio,
                      icon: const Icon(Icons.fingerprint, color: Colors.white),
                      label: const Text('Use fingerprint / face', style: TextStyle(color: Colors.white)),
                    ),
                  ],
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}
