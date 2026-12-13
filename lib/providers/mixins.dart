import 'dart:async';
import 'package:flutter/foundation.dart';
import 'package:wakelock_plus/wakelock_plus.dart';

/// 定时停止模式（对齐酷狗：倒计时 / 播完这首 / 播完列表）
enum SleepTimerMode { off, timed, afterSong, afterPlaylist }

mixin SleepTimerMixin on ChangeNotifier {
  Timer? _sleepTimer;
  DateTime? _sleepTimerDeadline;
  Duration? _sleepTimerDuration;
  SleepTimerMode _sleepMode = SleepTimerMode.off;

  /// 倒计时总时长（afterSong/afterPlaylist 无倒计时则为 null）
  Duration? get sleepTimerDuration => _sleepTimerDuration;

  /// 与 [sleepTimerDuration] 同值，兼容本地 UI 档位高亮
  Duration? get sleepTimerTotal => _sleepTimerDuration;

  SleepTimerMode get sleepMode => _sleepMode;

  /// 任一模式激活中
  bool get hasSleepTimer => _sleepMode != SleepTimerMode.off;

  Duration? get sleepTimerRemaining {
    if (_sleepMode != SleepTimerMode.timed) return null;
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
    _sleepMode = SleepTimerMode.timed;
    _sleepTimer = Timer(duration, _expireSleepTimer);
    notifyListeners();
  }

  /// 播完当前歌曲后停止（曲目自然播放结束时由宿主触发）
  void setSleepAfterSong() {
    _sleepTimer?.cancel();
    _sleepTimer = null;
    _sleepTimerDeadline = null;
    _sleepTimerDuration = null;
    _sleepMode = SleepTimerMode.afterSong;
    notifyListeners();
  }

  /// 播完播放列表后停止（播到队列末尾不再续播）
  void setSleepAfterPlaylist() {
    _sleepTimer?.cancel();
    _sleepTimer = null;
    _sleepTimerDeadline = null;
    _sleepTimerDuration = null;
    _sleepMode = SleepTimerMode.afterPlaylist;
    notifyListeners();
  }

  void cancelSleepTimer() {
    if (_sleepMode == SleepTimerMode.off) return;
    disposeSleepTimer();
    notifyListeners();
  }

  void disposeSleepTimer() {
    _sleepTimer?.cancel();
    _sleepTimer = null;
    _sleepTimerDeadline = null;
    _sleepTimerDuration = null;
    _sleepMode = SleepTimerMode.off;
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
