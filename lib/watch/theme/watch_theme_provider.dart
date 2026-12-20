// Copyright (c) 2025-2026 mjiutang
// SPDX-License-Identifier: MIT
//
// Watch 轻量主题提供者 — 莫奈动态取色 + 预设/自定义颜色种子

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// 手表端轻量主题提供者。
///
/// 与手机版共享 SharedPreferences 键名（`theme_accent`、`theme_custom_color`、
/// `theme_use_monet`），但不加载任何 ZIP 主题包、ThemeAssets 或 ThemeLoader。
/// 手表端始终使用 [Brightness.dark]。
class WatchThemeProvider extends ChangeNotifier {
  WatchThemeProvider({Future<Color?> Function()? monetColorReader})
    : _monetColorReader = monetColorReader ?? readSystemMonetColor;

  static const Color defaultSeed = Color(0xFF2CA1F4);
  static const String keyAccent = 'theme_accent';
  static const String keyCustomColor = 'theme_custom_color';
  static const String keyUseMonet = 'theme_use_monet';
  static const MethodChannel _themeChannel = MethodChannel(
    'com.mjiutang.ngskg/theme',
  );

  /// 预设颜色映射（与手机版 ThemeProvider 保持一致）。
  static const Map<String, Color> presetColors = {
    'blue': Color(0xFF2CA1F4),
    'purple': Color(0xFF9C27B0),
    'pink': Color(0xFFE91E63),
    'red': Color(0xFFF44336),
    'orange': Color(0xFFFF9800),
    'yellow': Color(0xFFFFEB3B),
    'green': Color(0xFF4CAF50),
    'teal': Color(0xFF009688),
  };

  /// 预设颜色短名称（用于手表设置页）。
  static const Map<String, String> presetLabels = {
    'blue': '天蓝',
    'purple': '紫色',
    'pink': '粉色',
    'red': '红色',
    'orange': '橙色',
    'yellow': '黄色',
    'green': '绿色',
    'teal': '青绿',
  };

  final Future<Color?> Function() _monetColorReader;

  String _accentKey = '';
  Color? _customColor;
  Color _baseColorSeed = defaultSeed;
  bool _useMonet = true;
  Color? _monetSeed;
  bool _monetChecked = false;
  bool _monetSupported = false;

  /// 当前生效的颜色种子。莫奈开启且系统取色成功时返回系统色，否则回退到主题色。
  Color get colorSeed =>
      (_useMonet && _monetSeed != null) ? _monetSeed! : _baseColorSeed;

  /// 用户设置的主题色（预设色 / 自定义色 / 默认酷狗蓝），不受莫奈开关影响。
  Color get baseColorSeed => _baseColorSeed;

  /// 当前预设键（`"blue"` 等、`"custom"` 或空字符串）。
  String get accentKey => _accentKey;

  /// 已保存的自定义色（如有）。
  Color? get customColor => _customColor;

  /// 是否开启莫奈取色（默认开启）。
  bool get useMonet => _useMonet;

  /// 系统是否支持并成功返回动态色。
  bool get monetSupported => _monetSupported;

  /// 是否已完成过一次系统动态色探测。
  bool get monetChecked => _monetChecked;

  /// 手表始终使用深色模式。
  Brightness get brightness => Brightness.dark;

  /// 通过原生通道读取 Android 12+ 系统 Monet 强调色；不支持或失败返回 null。
  static Future<Color?> readSystemMonetColor() async {
    try {
      final result = await _themeChannel.invokeMapMethod<String, dynamic>(
        'getMonetColor',
      );
      if (result == null || result['supported'] != true) return null;
      final value = result['accentColor'];
      if (value is int && value != 0 && ((value >> 24) & 0xFF) != 0) {
        return Color(value);
      }
      return null;
    } catch (_) {
      return null;
    }
  }

  /// 从 SharedPreferences 初始化主题偏好，并在开启莫奈时读取系统动态色。
  Future<void> init() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final savedAccent = prefs.getString(keyAccent) ?? '';
      final savedCustom = prefs.getInt(keyCustomColor);
      _accentKey = savedAccent;
      _customColor = savedCustom == null ? null : Color(savedCustom);
      _baseColorSeed = _resolveBaseSeed(savedAccent, _customColor);
      _useMonet = prefs.getBool(keyUseMonet) ?? true;
    } catch (_) {
      _accentKey = '';
      _customColor = null;
      _baseColorSeed = defaultSeed;
      _useMonet = true;
    }

    if (_useMonet) {
      await _loadMonetColor();
    }
    notifyListeners();
  }

  /// 开关莫奈取色并持久化。关闭时保留预设/自定义色并立即回退。
  Future<void> setUseMonet(bool value) async {
    final changed = _useMonet != value;
    _useMonet = value;
    if (value && !_monetChecked) {
      await _loadMonetColor();
    } else if (value && !_monetSupported) {
      await _loadMonetColor();
    }
    if (changed) notifyListeners();
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setBool(keyUseMonet, value);
    } catch (_) {}
  }

  /// 选择预设色并关闭莫奈取色（保留自定义色记录）。
  Future<void> setAccent(String key) async {
    final color = presetColors[key];
    if (color == null) return;
    _accentKey = key;
    _baseColorSeed = color;
    _useMonet = false;
    notifyListeners();
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(keyAccent, key);
      await prefs.setBool(keyUseMonet, false);
    } catch (_) {}
  }

  /// 选择自定义色并关闭莫奈取色。
  Future<void> setCustomColor(Color color) async {
    _accentKey = 'custom';
    _customColor = color;
    _baseColorSeed = color;
    _useMonet = false;
    notifyListeners();
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(keyAccent, 'custom');
      await prefs.setInt(keyCustomColor, color.toARGB32());
      await prefs.setBool(keyUseMonet, false);
    } catch (_) {}
  }

  /// 重新探测系统动态色。
  Future<void> refreshMonetColor() async {
    await _loadMonetColor();
    notifyListeners();
  }

  Future<void> _loadMonetColor() async {
    Color? color;
    try {
      color = await _monetColorReader();
    } catch (_) {
      color = null;
    }
    _monetChecked = true;
    _monetSeed = color;
    _monetSupported = color != null;
  }

  static Color _resolveBaseSeed(String accentKey, Color? customColor) {
    if (accentKey == 'custom' && customColor != null) {
      return customColor;
    }
    if (accentKey.isNotEmpty) {
      return presetColors[accentKey] ?? defaultSeed;
    }
    return defaultSeed;
  }
}
