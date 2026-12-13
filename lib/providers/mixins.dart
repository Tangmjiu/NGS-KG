import 'dart:async';
import 'package:flutter/foundation.dart';
import 'package:wakelock_plus/wakelock_plus.dart';

mixin SleepTimerMixin on ChangeNotifier {
  Timer? _sleepTimer;
  DateTime? _sleepTimerDeadline;
  Duration? _sleepTimerDuration;

  Duration? get sleepTimerDuration => _sleepTimerDuration;

  Duration? get sleepTimerRemaining {
    final remaining = _sleepTimerDeadline?.difference(DateTime.now());
    return remaining?.isNegative == true ? Duration.zero : remaining;
  }

  void setSleepTimer(Duration duration) {
    if (duration <= Duration.zero) {
      cancelSleepTimer();
      return;
    }
    _sleepTimer?.cancel();
    _sleepTimerDuration = duration;
    _sleepTimerDeadline = DateTime.now().add(duration);
    _sleepTimer = Timer(duration, _expireSleepTimer);
    notifyListeners();
  }

  void cancelSleepTimer() {
    if (_sleepTimerDeadline == null) return;
    disposeSleepTimer();
    notifyListeners();
  }

  void disposeSleepTimer() {
    _sleepTimer?.cancel();
    _sleepTimer = null;
    _sleepTimerDeadline = null;
    _sleepTimerDuration = null;
  }

  /// Recheck when the UI resumes or an audio event is delivered after sleep.
  void checkSleepTimer() {
    if (sleepTimerRemaining == Duration.zero) _expireSleepTimer();
  }

  void _expireSleepTimer() {
    if (_sleepTimerDeadline == null) return;
    disposeSleepTimer();
    onSleepTimerExpired();
    notifyListeners();
  }

  void onSleepTimerExpired();
}

mixin KeepScreenOnMixin on ChangeNotifier {
  bool _isKeepScreenOn = false;

  bool get isKeepScreenOn => _isKeepScreenOn;

  Future<void> setKeepScreenOn(bool on) async {
    _isKeepScreenOn = on;
    if (on) {
      await WakelockPlus.enable();
    } else {
      await WakelockPlus.disable();
    }
    notifyListeners();
  }

  Future<void> disposeKeepScreenOn() async {
    await WakelockPlus.disable();
  }
}
