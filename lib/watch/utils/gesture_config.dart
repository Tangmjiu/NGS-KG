// Copyright (c) 2025-2026 mjiutang
// SPDX-License-Identifier: MIT
//
// 手势/输入配置 — 自动检测不可靠时的手动指定
//
// ColorOS Watch 等非 Wear OS 手表上，表冠事件与屏幕形状的自动检测
// 可能失败（表冠以 KeyEvent 派发、WearShape 通道返回值不可信）。
// 设置页允许用户手动指定，优先级高于自动检测。

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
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

/// 平台模式：决定表冠滚动采用哪套守卫与滚动实现。
///
/// Wear OS 与 AOSP 定制手表（ColorOS Watch 等）在 `TickerMode` /
/// `ModalRoute` 的行为上存在差异，同一套守卫无法两边都正确：
/// - [wearOs]：严格守卫（路由非当前 / TickerMode 停用即不响应）+ 弹簧动画
/// - [aosp]：宽松守卫（仅路由明确非当前才不响应）+ 直接滚动
enum PlatformMode {
  /// 自动检测（默认）：由原生层判定，检测不可用时兜底 [aosp]
  auto,

  /// 强制 Wear OS 行为
  wearOs,

  /// 强制 AOSP 定制手表行为
  aosp,
}

/// 手势/输入配置单例。启动时 [load] 进内存，之后同步读取。
class GestureConfig extends ChangeNotifier {
  GestureConfig._();

  static final GestureConfig instance = GestureConfig._();

  static const _kShape = 'gesture_screen_shape';
  static const _kCrown = 'gesture_crown_mapping';
  static const _kPlatform = 'gesture_platform_mode';

  /// 原生平台检测通道（MainActivity 注册）
  static const _platformChannel = MethodChannel('com.mjiutang.ngskg/platform');

  ScreenShapeMode _shape = ScreenShapeMode.round;
  CrownKeyMapping _crown = CrownKeyMapping.auto;
  PlatformMode _platform = PlatformMode.auto;

  bool _detected = false;
  bool _detectedWearOs = false;
  String? _detectedLabel;

  /// 屏幕形状指定（默认强制圆屏 — 目标设备 OPPO Watch X3）
  ScreenShapeMode get screenShape => _shape;

  /// 表冠按键映射（默认全兼容）
  CrownKeyMapping get crownMapping => _crown;

  /// 平台模式指定（默认自动检测）
  PlatformMode get platformMode => _platform;

  /// 原生检测是否成功（通道不可用时为 false）
  bool get platformDetected => _detected;

  /// 诊断用：检测到的设备信息摘要
  String? get platformLabel => _detectedLabel;

  /// 当前生效的平台是否为 Wear OS。
  ///
  /// 优先级：手动指定 > 自动检测 > 兜底 AOSP。
  /// 检测不可用（测试环境 / 旧原生层）时按 AOSP 处理，
  /// 保证表冠功能可用优先于动画表现。
  bool get isWearOs => switch (_platform) {
    PlatformMode.wearOs => true,
    PlatformMode.aosp => false,
    PlatformMode.auto => _detected && _detectedWearOs,
  };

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
      _platform = PlatformMode.values.firstWhere(
        (v) => v.name == prefs.getString(_kPlatform),
        orElse: () => PlatformMode.auto,
      );
    } catch (_) {/* 保持默认 */}
    notifyListeners();
  }

  /// 向原生层查询平台信息，填充 [_detectedWearOs]。
  /// 通道不可用时静默跳过（保持未检测 → 兜底 AOSP）。
  Future<void> detectPlatform() async {
    try {
      final info = await _platformChannel.invokeMapMethod<String, dynamic>(
        'getPlatformInfo',
      );
      if (info != null) {
        _detectedWearOs = info['isWearOs'] == true;
        final vendor = '${info['manufacturer'] ?? '?'} ${info['model'] ?? ''}';
        final sdk = info['sdkInt'];
        final gms = info['hasGms'] == true ? '有 GMS' : '无 GMS';
        _detectedLabel = '$vendor · SDK $sdk · $gms';
        _detected = true;
      }
    } catch (_) {/* 未检测：兜底 AOSP */}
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

  Future<void> setPlatformMode(PlatformMode value) async {
    if (_platform == value) return;
    _platform = value;
    notifyListeners();
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(_kPlatform, value.name);
    } catch (_) {}
  }
}
