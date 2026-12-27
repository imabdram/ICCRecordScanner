import 'dart:convert';
import 'dart:async';
import 'dart:math' as math;
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter/material.dart';
import 'package:local_auth/local_auth.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';

/// App lock state management using ChangeNotifier
class AppLockController extends ChangeNotifier {
  // Persisted settings
  bool _lockEnabled = false;
  int _lockAfterMinutes = 15;
  bool _unlockWithBiometric = false;
  String _pinSalt = '';
  String _pinHash = '';
  DateTime _lastBackground = DateTime.now();

  // Runtime state
  int _wrongPinAttempts = 0;
  bool _isLocked = false;
  bool _isLockingInProgress = false;
  Timer? _backgroundTimer;

  static const maxWrongAttempts = 5;
  static const lockoutDurationSeconds = 30;

  static const _keyLockEnabled = 'app_lock_enabled';
  static const _keyLockAfterMinutes = 'app_lock_after_minutes';
  static const _keyUnlockBiometric = 'app_unlock_biometric';
  static const _keyPinSalt = 'app_pin_salt';
  static const _keyPinHash = 'app_pin_hash';
  static const _keyLastBackgroundTime = 'app_last_background_time';
  static const _keyWrongAttempts = 'app_wrong_attempts';

  AppLockController({required FlutterSecureStorage storage}) : _storage = storage {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _loadFromStorage().then((_) => _startBackgroundTimer());
    });
  }

  final FlutterSecureStorage _storage;

  bool get lockEnabled => _lockEnabled;
  int get lockAfterMinutes => _lockAfterMinutes;
  bool get unlockWithBiometric => _unlockWithBiometric;
  bool get isLocked => _isLocked;
  Future<bool> getCanUseBiometric() async {
    if (!_unlockWithBiometric) return false;
    return await _checkBiometricAvailability();
  }
  int get wrongPinAttempts => _wrongPinAttempts;
  bool get isLockingInProgress => _isLockingInProgress;

  Future<void> _loadFromStorage() async {
    try {
      final lockEnabledF = _storage.read(key: _keyLockEnabled);
      final lockAfterStrF = _storage.read(key: _keyLockAfterMinutes);
      final unlockBioStrF = _storage.read(key: _keyUnlockBiometric);
      final pinSaltF = _storage.read(key: _keyPinSalt);
      final pinHashF = _storage.read(key: _keyPinHash);
      final lastBgStrF = _storage.read(key: _keyLastBackgroundTime);
      final wrongAttemptsF = _storage.read(key: _keyWrongAttempts);

      final lockEnabled = (await lockEnabledF) ?? 'false';
      final lockAfterStr = (await lockAfterStrF) ?? '15';
      final unlockBioStr = (await unlockBioStrF) ?? 'false';
      _pinSalt = (await pinSaltF) ?? '';
      _pinHash = (await pinHashF) ?? '';
      final lastBgStr = await lastBgStrF;
      _lastBackground = lastBgStr != null ? DateTime.parse(lastBgStr) : DateTime.now();
      _wrongPinAttempts = int.parse(await wrongAttemptsF ?? '0');

      _lockEnabled = lockEnabled == 'true';
      _lockAfterMinutes = int.parse(lockAfterStr);
      _unlockWithBiometric = unlockBioStr == 'true';
      notifyListeners();
    } catch (_) {
      _resetToDefaults();
    }
  }

  void _resetToDefaults() {
    _lockEnabled = false;
    _lockAfterMinutes = 15;
    _unlockWithBiometric = false;
    _pinSalt = _generateSalt();
    _pinHash = '';
    _wrongPinAttempts = 0;
    _isLocked = false;
    _lastBackground = DateTime.now();
    _saveToStorage(reset: true);
    notifyListeners();
  }

  String _generateSalt() {
    final random = math.Random.secure();
    final bytes = List<int>.generate(16, (_) => random.nextInt(256));
    return base64Encode(bytes);
  }

  Future<void> _saveToStorage({bool reset = false}) async {
    try {
      if (reset) {
        await _storage.write(key: _keyLockEnabled, value: 'false');
        await _storage.write(key: _keyLockAfterMinutes, value: '15');
        await _storage.write(key: _keyUnlockBiometric, value: 'false');
        await _storage.write(key: _keyPinSalt, value: '');
        await _storage.write(key: _keyPinHash, value: '');
        await _storage.write(key: _keyWrongAttempts, value: '0');
        await _storage.write(key: _keyLastBackgroundTime, value: '');
      } else {
        final lockVal = _lockEnabled ? 'true' : 'false';
        await _storage.write(key: _keyLockEnabled, value: lockVal);
        await _storage.write(key: _keyLockAfterMinutes, value: _lockAfterMinutes.toString());
        final bioVal = _unlockWithBiometric ? 'true' : 'false';
        await _storage.write(key: _keyUnlockBiometric, value: bioVal);
        await _storage.write(key: _keyPinSalt, value: _pinSalt);
        await _storage.write(key: _keyPinHash, value: _pinHash);
        await _storage.write(key: _keyWrongAttempts, value: _wrongPinAttempts.toString());
        await _storage.write(key: _keyLastBackgroundTime, value: _lastBackground.toIso8601String());
      }
    } catch (_) {
      debugPrint('AppLock: Failed to save to storage');
    }
  }

  Future<void> lock({bool fromBackground = false}) async {
    if (_isLockingInProgress) return;
    _isLockingInProgress = true;
    _isLocked = true;
    _wrongPinAttempts = 0;
    await _saveToStorage();
    notifyListeners();
    _isLockingInProgress = false;
  }

  Future<void> unlock() async {
    _wrongPinAttempts = 0;
    _isLocked = false;
    _lastBackground = DateTime.now();
    await _saveToStorage();
    notifyListeners();
  }

  void _incrementWrongAttempts() {
    _wrongPinAttempts++;
    if (_wrongPinAttempts >= maxWrongAttempts) {
      _isLocked = true;
      Future.delayed(const Duration(seconds: lockoutDurationSeconds), () {
        _isLocked = false;
        _wrongPinAttempts = 0;
        notifyListeners();
      });
    }
    notifyListeners();
  }

  // Used by the lock screen to track wrong attempts
  void recordWrongPinAttempt() {
    _incrementWrongAttempts();
  }

  Future<bool> shouldAutoLock() async {
    if (!_lockEnabled) return false;
    if (_lockAfterMinutes == 0) return true;

    final now = DateTime.now();
    final delay = Duration(minutes: _lockAfterMinutes);
    final elapsed = now.difference(_lastBackground);
    return elapsed >= delay;
  }

  void _startBackgroundTimer() {
    _backgroundTimer?.cancel();
    _backgroundTimer = Timer.periodic(const Duration(minutes: 5), (_) {
      notifyListeners();
    });
  }

  Future<void> setLockEnabled(bool enabled) async {
    _lockEnabled = enabled;
    if (!enabled) {
      _isLocked = false;
      _wrongPinAttempts = 0;
      _unlockWithBiometric = false;
    }
    await _saveToStorage();
    notifyListeners();
  }

  Future<void> setLockAfterMinutes(int minutes) async {
    _lockAfterMinutes = minutes;
    await _saveToStorage();
    notifyListeners();
    if (minutes == 0 && !_isLocked) {
      await lock(fromBackground: false);
    }
  }

  Future<void> setUnlockWithBiometric(bool enabled) async {
    _unlockWithBiometric = enabled;
    await _saveToStorage();
    notifyListeners();
  }

  Future<bool> verifyPin(String pin) async {
    if (pin.length < 4 || pin.length > 6) return false;
    if (_pinHash.isEmpty) return false;

    final computedHash = _hashPin(pin);
    return computedHash == _pinHash;
  }

  String _hashPin(String pin) {
    final data = utf8.encode(_pinSalt + pin);
    final digest = sha256.convert(data);
    return digest.toString();
  }

  Future<bool> setNewPin(String newPin, String confirmPin,
      {bool requireOldPin = false, String? oldPin}) async {
    if (newPin.length < 4 || newPin.length > 6) return false;
    if (newPin != confirmPin) return false;

    if (requireOldPin && oldPin == null) return false;
    if (requireOldPin && !await verifyPin(oldPin!)) return false;

    _pinSalt = _generateSalt();
    _pinHash = _hashPin(newPin);
    _wrongPinAttempts = 0;
    _isLocked = false;
    await _saveToStorage();
    notifyListeners();
    return true;
  }

  Future<bool> _checkBiometricAvailability() async {
    if (!Platform.isAndroid && !Platform.isIOS) return false;
    final auth = LocalAuthentication();
    try {
      return await auth.canCheckBiometrics;
    } catch (_) {
      return false;
    }
  }

  Future<bool> authenticate({required BuildContext context}) async {
    if (_unlockWithBiometric && await _checkBiometricAvailability()) {
      final auth = LocalAuthentication();
      try {
        final bool didAuthenticate = await auth.authenticate(
          localizedReason: 'Unlock the app with biometric',
        );
        if (didAuthenticate) {
          await unlock();
          return true;
        }
      } catch (_) {
        debugPrint('AppLock: Biometric authentication failed');
      }
    }
    return false;
  }
}