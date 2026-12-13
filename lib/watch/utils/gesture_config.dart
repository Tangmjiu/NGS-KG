// Copyright (c) 2025-2026 mjiutang
// SPDX-License-Identifier: MIT
//
// 手势/输入配置 — 自动检测不可靠时的手动指定
//
// ColorOS Watch 等非 Wear OS 手表上，表冠事件与屏幕形状的自动检测
// 可能失败（表冠以 KeyEvent 派发、WearShape 通道返回值不可信）。
// 设置页允许用户手动指定，优先级高于自动检测。

import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// 屏幕形状手动指定
enum ScreenShapeMode {
  /// 自动检测（默认回退圆屏）
  auto,

  /// 强制圆屏
  round,

  /// 强制方屏
  square,
}

/// 表冠按键映射（表冠以何种事件派发）
enum CrownKeyMapping {
  /// 全部兼容：音量键 + 方向键 + 翻页键 + 原生旋转事件
  auto,

  /// 音量键（KEYCODE_VOLUME_UP/DOWN）
  volume,

  /// 方向键（KEYCODE_DPAD_UP/DOWN、PAGE_UP/DOWN）
  dpad,

  /// 关闭（仅原生旋转事件）
  off,
}

/// 手势/输入配置单例。启动时 [load] 进内存，之后同步读取。
class GestureConfig extends ChangeNotifier {
  GestureConfig._();

  static final GestureConfig instance = GestureConfig._();

  static const _kShape = 'gesture_screen_shape';
  static const _kCrown = 'gesture_crown_mapping';

  ScreenShapeMode _shape = ScreenShapeMode.round;
  CrownKeyMapping _crown = CrownKeyMapping.auto;

  /// 屏幕形状指定（默认强制圆屏 — 目标设备 OPPO Watch X3）
  ScreenShapeMode get screenShape => _shape;

  /// 表冠按键映射（默认全兼容）
  CrownKeyMapping get crownMapping => _crown;

  /// 启动时加载；失败保持默认值
  Future<void> load() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      _shape = ScreenShapeMode.values.firstWhere(
        (v) => v.name == prefs.getString(_kShape),
        orElse: () => ScreenShapeMode.round,
      );
      _crown = CrownKeyMapping.values.firstWhere(
        (v) => v.name == prefs.getString(_kCrown),
        orElse: () => CrownKeyMapping.auto,
      );
    } catch (_) {/* 保持默认 */}
    notifyListeners();
  }

  Future<void> setScreenShape(ScreenShapeMode value) async {
    if (_shape == value) return;
    _shape = value;
    notifyListeners();
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(_kShape, value.name);
    } catch (_) {}
  }

  Future<void> setCrownMapping(CrownKeyMapping value) async {
    if (_crown == value) return;
    _crown = value;
    notifyListeners();
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(_kCrown, value.name);
    } catch (_) {}
  }
}
