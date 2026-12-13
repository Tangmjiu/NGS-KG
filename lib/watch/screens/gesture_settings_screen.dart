// Copyright (c) 2025-2026 mjiutang
// SPDX-License-Identifier: MIT
//
// 手势与输入 — 自动检测不可靠时的手动指定 + 实时诊断

import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../utils/gesture_config.dart';
import '../utils/rotary_input.dart';
import '../widgets/round_list_tile.dart';
import 'login_screen.dart'; // WatchFlowPage 在此定义

/// 手势与输入设置页：屏幕形状 + 表冠按键映射手动指定 + 实时诊断。
class WatchGestureSettingsScreen extends StatelessWidget {
  const WatchGestureSettingsScreen({super.key});

  @override
  Widget build(BuildContext context) {
    final config = context.watch<GestureConfig>();
    return WatchFlowPage(
      title: '手势与输入',
      children: [
        RoundListTile(
          title: '屏幕形状',
          subtitle: switch (config.screenShape) {
            ScreenShapeMode.auto => '自动（回退圆屏）',
            ScreenShapeMode.round => '圆屏',
            ScreenShapeMode.square => '方屏',
          },
          leading: const Icon(Icons.crop_free_rounded),
          onTap: () => _pickShape(context, config),
        ),
        RoundListTile(
          title: '表冠按键',
          subtitle: switch (config.crownMapping) {
            CrownKeyMapping.auto => '自动（音量+方向键）',
            CrownKeyMapping.volume => '音量键',
            CrownKeyMapping.dpad => '方向键',
            CrownKeyMapping.off => '仅原生旋转',
          },
          leading: const Icon(Icons.settings_input_component_rounded),
          onTap: () => _pickCrown(context, config),
        ),
        RoundListTile(
          title: '平台模式',
          subtitle: switch (config.platformMode) {
            PlatformMode.auto => config.platformDetected
                ? '自动（检测到 ${config.isWearOs ? "Wear OS" : "AOSP"}）'
                : '自动（未检测到，按 AOSP）',
            PlatformMode.wearOs => 'Wear OS（严格守卫）',
            PlatformMode.aosp => 'AOSP 定制手表（兼容）',
          },
          leading: const Icon(Icons.devices_rounded),
          onTap: () => _pickPlatform(context, config),
        ),
        const _RotaryDiagnostics(),
      ],
    );
  }

  Future<void> _pickPlatform(
    BuildContext context,
    GestureConfig config,
  ) async {
    final value = await _choose<PlatformMode>(
      context,
      title: '平台模式',
      options: const {
        PlatformMode.auto: '自动检测',
        PlatformMode.wearOs: 'Wear OS（严格守卫）',
        PlatformMode.aosp: 'AOSP 定制手表（兼容）',
      },
      current: config.platformMode,
    );
    if (value != null) await config.setPlatformMode(value);
  }

  Future<void> _pickShape(BuildContext context, GestureConfig config) async {
    final value = await _choose<ScreenShapeMode>(
      context,
      title: '屏幕形状',
      options: const {
        ScreenShapeMode.auto: '自动（回退圆屏）',
        ScreenShapeMode.round: '圆屏',
        ScreenShapeMode.square: '方屏',
      },
      current: config.screenShape,
    );
    if (value != null) await config.setScreenShape(value);
  }

  Future<void> _pickCrown(BuildContext context, GestureConfig config) async {
    final value = await _choose<CrownKeyMapping>(
      context,
      title: '表冠按键',
      options: const {
        CrownKeyMapping.auto: '自动（音量+方向键）',
        CrownKeyMapping.volume: '音量键',
        CrownKeyMapping.dpad: '方向键',
        CrownKeyMapping.off: '仅原生旋转',
      },
      current: config.crownMapping,
    );
    if (value != null) await config.setCrownMapping(value);
  }

  Future<T?> _choose<T extends Enum>(
    BuildContext context, {
    required String title,
    required Map<T, String> options,
    required T current,
  }) {
    return Navigator.push<T>(
      context,
      MaterialPageRoute<T>(
        builder: (_) => _OptionPickerPage<T>(
          title: title,
          options: options,
          current: current,
        ),
      ),
    );
  }
}

/// 实时表冠诊断面板：转动表冠看计数是否增长。
class _RotaryDiagnostics extends StatefulWidget {
  const _RotaryDiagnostics();

  @override
  State<_RotaryDiagnostics> createState() => _RotaryDiagnosticsState();
}

class _RotaryDiagnosticsState extends State<_RotaryDiagnostics> {
  late final VoidCallback _listener;

  @override
  void initState() {
    super.initState();
    _listener = () {
      if (mounted) setState(() {});
    };
    rotaryStatsNotifier.addListener(_listener);
  }

  @override
  void dispose() {
    rotaryStatsNotifier.removeListener(_listener);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final mq = MediaQuery.of(context);
    final count = rotaryEventCount;
    final last = rotaryLastEventAt;
    final ago = last == null
        ? '尚未收到'
        : '${DateTime.now().difference(last).inSeconds} 秒前';
    final keyCode = rotaryLastKeyCode;
    return Padding(
      padding: const EdgeInsets.only(top: 8),
      child: Container(
        padding: const EdgeInsets.all(12),
        decoration: BoxDecoration(
          color: theme.colorScheme.surfaceContainerHighest,
          borderRadius: BorderRadius.circular(16),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text('实时诊断',
                style: theme.textTheme.labelMedium
                    ?.copyWith(fontWeight: FontWeight.w700)),
            const SizedBox(height: 6),
            Text('表冠事件：$count 次（转一下表冠看是否增长）',
                style: theme.textTheme.bodySmall),
            Text('来源：$rotaryLastSource · $ago', style: theme.textTheme.bodySmall),
            if (keyCode != null)
              Text(
                rotaryLastSource == 'key?'
                    ? '未映射键值：$keyCode — 表冠发了这个键但未匹配映射，请反馈此值'
                    : '最近键值：$keyCode',
                style: theme.textTheme.bodySmall,
              ),
            const SizedBox(height: 4),
            Text(
              '屏幕：${mq.size.width.toStringAsFixed(0)}×${mq.size.height.toStringAsFixed(0)} '
              '· DPR ${mq.devicePixelRatio.toStringAsFixed(2)}',
              style: theme.textTheme.bodySmall,
            ),
            if (context.watch<GestureConfig>().platformLabel != null)
              Text(
                '设备：${context.watch<GestureConfig>().platformLabel}',
                style: theme.textTheme.bodySmall,
              ),
          ],
        ),
      ),
    );
  }
}

/// 通用单选页（列表式，点选即返回）
class _OptionPickerPage<T extends Enum> extends StatelessWidget {
  final String title;
  final Map<T, String> options;
  final T current;

  const _OptionPickerPage({
    required this.title,
    required this.options,
    required this.current,
  });

  @override
  Widget build(BuildContext context) {
    return WatchFlowPage(
      title: title,
      children: [
        for (final entry in options.entries)
          RoundListTile(
            title: entry.value,
            selected: entry.key == current,
            onTap: () => Navigator.pop(context, entry.key),
          ),
      ],
    );
  }
}
