import 'dart:async';
import 'package:flutter/foundation.dart';
import 'package:wakelock_plus/wakelock_plus.dart';

/// 定时停止模式（对齐酷狗：倒计时 / 播完这首 / 播完列表）
enum SleepTimerMode { off, timed, afterSong, afterPlaylist }

mixin SleepTimerMixin on ChangeNotifier {
  Timer? _sleepTimer;
  Duration? _sleepTimerRemaining;
  Duration? _sleepTimerTotal;
  SleepTimerMode _sleepMode = SleepTimerMode.off;

  Duration? get sleepTimerRemaining => _sleepTimerRemaining;

  /// 倒计时总时长（UI 高亮所选档位用）
  Duration? get sleepTimerTotal => _sleepTimerTotal;

  SleepTimerMode get sleepMode => _sleepMode;

  void setSleepTimer(Duration duration) {
    _sleepTimer?.cancel();
    _sleepTimerRemaining = duration;
    _sleepTimerTotal = duration;
    _sleepMode = SleepTimerMode.timed;
    _sleepTimer = Timer.periodic(const Duration(seconds: 1), (_) {
      if (_sleepTimerRemaining != null) {
        _sleepTimerRemaining =
            _sleepTimerRemaining! - const Duration(seconds: 1);
        notifyListeners();
        _checkSleepTimer();
      }
    });
    notifyListeners();
  }

  /// 播完当前歌曲后停止（曲目自然播放结束时由宿主触发）
  void setSleepAfterSong() {
    _sleepTimer?.cancel();
    _sleepTimer = null;
    _sleepTimerRemaining = null;
    _sleepTimerTotal = null;
    _sleepMode = SleepTimerMode.afterSong;
    notifyListeners();
  }

  /// 播完播放列表后停止（播到队列末尾不再续播）
  void setSleepAfterPlaylist() {
    _sleepTimer?.cancel();
    _sleepTimer = null;
    _sleepTimerRemaining = null;
    _sleepTimerTotal = null;
    _sleepMode = SleepTimerMode.afterPlaylist;
    notifyListeners();
  }

  void cancelSleepTimer() {
    _sleepTimer?.cancel();
    _sleepTimer = null;
    _sleepTimerRemaining = null;
    _sleepTimerTotal = null;
    _sleepMode = SleepTimerMode.off;
    notifyListeners();
  }

  void disposeSleepTimer() {
    _sleepTimer?.cancel();
    _sleepTimer = null;
  }

  void _checkSleepTimer() {
    if (_sleepTimerRemaining != null &&
        _sleepTimerRemaining!.inSeconds <= 0) {
      onSleepTimerExpired();
      _sleepTimer?.cancel();
      _sleepTimer = null;
      _sleepTimerRemaining = null;
      _sleepTimerTotal = null;
      _sleepMode = SleepTimerMode.off;
      notifyListeners();
    }
  }

  /// 倒计时归零时回调（宿主负责暂停播放）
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
