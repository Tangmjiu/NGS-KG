// Copyright (c) 2025-2026 mjiutang
// SPDX-License-Identifier: MIT
//
// 表冠/旋转输入统一入口 — 三通道合并 + 去重
//
// 背景：wearable_rotary 只认 SOURCE_ROTARY_ENCODER 的 MotionEvent（Wear OS 规范）。
// ColorOS Watch 等非 Wear OS 系统的表冠可能以 KeyEvent（音量键/方向键）派发，
// 被 wearable_rotary 静默丢弃。本文件合并三路来源并去重：
//   1. 原生 rotary MotionEvent（wearable_rotary）
//   2. KeyEvent 兼容通道（MainActivity.dispatchKeyEvent 转发）
//   3. Flutter HardwareKeyboard（KeyEvent 透传到 Flutter 后捕获）
// 来源 2 与 3 可能对同一次按键各触发一次，用 8ms 冷却去重。
// 所有页面改从本文件导入 rotaryEvents / RotaryScrollController。

import 'dart:async';
import 'dart:math';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:wearable_rotary/wearable_rotary.dart' as wr;
import 'package:wearable_rotary/wearable_rotary.dart'
    show RotaryEvent, RotaryDirection;

export 'package:wearable_rotary/wearable_rotary.dart'
    show RotaryEvent, RotaryDirection;

/// MainActivity 转发的 KeyEvent 兼容通道
const EventChannel _fallbackChannel =
    EventChannel('com.mjiutang.ngskg/rotary_fallback');

// ─── 诊断计数（设置页实时显示，便于确认表冠事件是否到达 Dart）───

/// 事件总次数（自启动起累计，去重后）
int rotaryEventCount = 0;

/// 最近一次事件时间
DateTime? rotaryLastEventAt;

// 统一方向语义（与 wearable_rotary 及 Flutter 页面一致）：
//   - RotaryDirection.clockwise        = 顺时针 = 列表向下滚动 = 播放页增大音量
//   - RotaryDirection.counterClockwise = 逆时针 = 列表向上滚动 = 播放页减小音量
// 滚轮回退通道按 AXIS_SCROLL/AXIS_VSCROLL < 0 映射为 clockwise；
// 音量键按增减音量语义映射（VOLUME_UP -> clockwise，VOLUME_DOWN -> counterClockwise）；
// 方向/翻页键按滚动语义映射（DOWN/RIGHT/PAGE_DOWN -> clockwise，UP/LEFT/PAGE_UP -> counterClockwise）。

/// 最近一次事件来源（motion / key / hw-key / scroll）
String rotaryLastSource = '无';

/// 最近一次事件方向（clockwise / counterClockwise / 无）
String rotaryLastDirection = '无';

/// 最近一次 KeyEvent 的 keyCode（诊断用，帮用户识别表冠键值）
int? rotaryLastKeyCode;

/// 事件计数变更通知（设置页订阅以实时刷新）
final rotaryStatsNotifier = ValueNotifier<int>(0);

Stream<RotaryEvent>? _merged;

/// 合并后的表冠事件流（三路来源去重后）
Stream<RotaryEvent> get rotaryEvents {
  final stream = _merged ??= _merge();
  // remove + add 幂等：确保测试框架重置 HardwareKeyboard 状态后仍能收到键盘回退事件，
  // 同时避免重复注册同一个 handler。
  HardwareKeyboard.instance.removeHandler(_hardwareKeyHandler);
  HardwareKeyboard.instance.addHandler(_hardwareKeyHandler);
  return stream;
}

/// 解析原生回退通道事件的方向；未识别值返回 null。
@visibleForTesting
RotaryDirection? rotaryDirectionFromFallback(String? direction) =>
    switch (direction) {
      'clockwise' => RotaryDirection.clockwise,
      'counterClockwise' => RotaryDirection.counterClockwise,
      _ => null,
    };

/// 将 Flutter 键盘按键映射为统一表冠方向；不相关按键返回 null。
@visibleForTesting
RotaryDirection? rotaryDirectionForKey(LogicalKeyboardKey key) {
  if (_clockwiseKeys.contains(key)) return RotaryDirection.clockwise;
  if (_counterKeys.contains(key)) return RotaryDirection.counterClockwise;
  return null;
}

// ─── 去重 + 统一发射 ───

void Function(RotaryEvent)? _controllerAdd;
DateTime _lastEmitAt = DateTime(0);

/// 统一事件入口：8ms 冷却去重（来源 2/3 对同一按键可能各触发一次）。
/// 正常快速转表冠的事件间隔 >10ms，8ms 冷却不会吞掉真实输入。
void _emit(RotaryEvent event, String source, {int? keyCode}) {
  final now = DateTime.now();
  if (now.difference(_lastEmitAt).inMilliseconds < 8) return;
  _lastEmitAt = now;
  rotaryEventCount++;
  rotaryLastEventAt = now;
  rotaryLastSource = source;
  rotaryLastDirection = event.direction.name;
  if (keyCode != null) rotaryLastKeyCode = keyCode;
  rotaryStatsNotifier.value = rotaryEventCount;
  _controllerAdd?.call(event);
}

Stream<RotaryEvent> _merge() {
  final controller = StreamController<RotaryEvent>.broadcast();
  _controllerAdd = controller.add;

  // ── 来源 1：Wear OS 标准旋转事件 ──
  // wearable_rotary 内部 _parseEvent 对非标事件可能抛异常，onError 必须接住。
  runZonedGuarded(() {
    wr.rotaryEvents.listen((event) {
      _emit(event, 'motion');
    }, onError: (Object e) {
      debugPrint('rotary: motion channel error (ignored): $e');
    });
  }, (Object e, StackTrace _) {
    debugPrint('rotary: motion channel unavailable (ignored): $e');
  });

  // ── 来源 2：KeyEvent 兼容通道（MainActivity.dispatchKeyEvent / 滚轮回退转发）──
  // 使用 runZonedGuarded 包裹监听，避免测试/无原生通道环境抛出未捕获 MissingPluginException。
  runZonedGuarded(() {
    _fallbackChannel.receiveBroadcastStream().listen((dynamic event) {
      try {
        if (event is Map) {
          final direction = event['direction'] as String?;
          final keyCode = (event['keyCode'] as num?)?.toInt();
          if (direction == 'unmapped') {
            // 未映射按键：仅记录键值供诊断，不产生滚动
            rotaryLastKeyCode = keyCode;
            rotaryLastSource = 'key?';
            rotaryLastDirection = 'unmapped';
            rotaryStatsNotifier.value = rotaryEventCount;
            return;
          }
          final rotaryDir = rotaryDirectionFromFallback(direction);
          if (rotaryDir == null) return;
          final magnitude = (event['magnitude'] as num?)?.toDouble();
          _emit(
            RotaryEvent(direction: rotaryDir, magnitude: magnitude),
            keyCode == -1 ? 'scroll' : 'key',
            keyCode: keyCode != null && keyCode >= 0 ? keyCode : null,
          );
        }
      } catch (e) {
        debugPrint('rotary: fallback parse error: $e');
      }
    }, onError: (Object e) {
      debugPrint('rotary: fallback channel error (kept alive): $e');
    });
  }, (Object e, StackTrace _) {
    debugPrint('rotary: fallback channel unavailable (ignored): $e');
  });

  // ── 来源 3：Flutter HardwareKeyboard ──
  // dispatchKeyEvent 只拦截音量键，其余键值走 Flutter 标准键盘链路。
  // 若来源 2 的 EventChannel 失效，此路仍可用。_emit 的 8ms 冷却防止重复。
  // 由 rotaryEvents getter 负责幂等注册。

  return controller.stream;
}

/// 全局键盘事件 → 表冠事件。返回 true 表示已消费，阻止焦点跳转。
bool _hardwareKeyHandler(KeyEvent event) {
  if (event is! KeyDownEvent) return false;
  final direction = rotaryDirectionForKey(event.logicalKey);
  if (direction == null) return false;
  _emit(RotaryEvent(direction: direction, magnitude: 25), 'hw-key');
  return true;
}

final _clockwiseKeys = <LogicalKeyboardKey>{
  LogicalKeyboardKey.arrowDown,
  LogicalKeyboardKey.arrowRight,
  LogicalKeyboardKey.pageDown,
  LogicalKeyboardKey.audioVolumeUp,
  LogicalKeyboardKey.navigateNext,
  LogicalKeyboardKey.mediaTrackNext,
};
final _counterKeys = <LogicalKeyboardKey>{
  LogicalKeyboardKey.arrowUp,
  LogicalKeyboardKey.arrowLeft,
  LogicalKeyboardKey.pageUp,
  LogicalKeyboardKey.audioVolumeDown,
  LogicalKeyboardKey.navigatePrevious,
  LogicalKeyboardKey.mediaTrackPrevious,
};

/// 响应表冠事件的 ScrollController（替代 wearable_rotary 的同名类，
/// 指向合并后的事件流）。
///
/// 与 wearable_rotary 原版差异：detach 时正确重置订阅，
/// 避免 attach→detach→attach 后订阅失效（原版 cancel 后不置 null）。
class RotaryScrollController extends ScrollController {
  RotaryScrollController({this.maxIncrement = 50});

  StreamSubscription<RotaryEvent>? _subscription;

  /// 单次事件的最大滚动增量（magnitude 缺失时的回退值）
  final double maxIncrement;

  void _onRotaryEvent(RotaryEvent event) {
    try {
      if (!hasClients || !position.hasContentDimensions) return;
      // 可见性守卫：被其它 opaque 路由遮挡的页面不响应表冠。
      final ctx = position.context.notificationContext;
      if (ctx != null && ModalRoute.of(ctx)?.isCurrent == false) return;
      final increment =
          min(event.magnitude ?? maxIncrement, maxIncrement).abs();
      final newOffset = event.direction == RotaryDirection.clockwise
          ? min(offset + increment, position.maxScrollExtent)
          : max(offset - increment, position.minScrollExtent);
      if (newOffset != offset) jumpTo(newOffset);
    } catch (e) {
      debugPrint('rotary: scroll error: $e');
    }
  }

  @override
  void attach(ScrollPosition position) {
    _subscription ??= rotaryEvents.listen(_onRotaryEvent);
    super.attach(position);
  }

  @override
  void detach(ScrollPosition position) {
    super.detach(position);
    if (positions.isEmpty) {
      _subscription?.cancel();
      _subscription = null;
    }
  }

  @override
  void dispose() {
    _subscription?.cancel();
    _subscription = null;
    super.dispose();
  }
}
