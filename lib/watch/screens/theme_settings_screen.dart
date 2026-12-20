// Copyright (c) 2025-2026 mjiutang
// SPDX-License-Identifier: MIT

import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../theme/watch_theme.dart';
import '../theme/watch_theme_provider.dart';
import '../widgets/round_list_tile.dart';
import 'login_screen.dart' show WatchFlowPage;

/// 主题设置：莫奈动态取色开关 + 预设色 / 已保存自定义色。
class WatchThemeSettingsScreen extends StatelessWidget {
  const WatchThemeSettingsScreen({super.key});

  @override
  Widget build(BuildContext context) {
    final theme = context.watch<WatchThemeProvider>();
    final useMonet = theme.useMonet;
    final monetSubtitle = !useMonet
        ? '已关闭'
        : theme.monetSupported
        ? '使用系统配色'
        : '系统不支持';
    final customColor = theme.customColor;

    return WatchFlowPage(
      title: '主题',
      children: [
        _MonetTile(
          enabled: useMonet,
          status: monetSubtitle,
          onToggle: () => theme.setUseMonet(!useMonet),
        ),
        if (customColor != null)
          RoundListTile(
            title: '自定义色',
            selected: !useMonet && theme.accentKey == 'custom',
            leading: _ColorDot(color: customColor),
            trailing: !useMonet && theme.accentKey == 'custom'
                ? const Icon(Icons.check_rounded)
                : null,
            onTap: () => theme.setCustomColor(customColor),
          ),
        for (final entry in WatchThemeProvider.presetColors.entries)
          RoundListTile(
            title: WatchThemeProvider.presetLabels[entry.key] ?? entry.key,
            selected: !useMonet &&
                (theme.accentKey == entry.key ||
                    (theme.accentKey.isEmpty && entry.key == 'blue')),
            leading: _ColorDot(color: entry.value),
            trailing: !useMonet &&
                    (theme.accentKey == entry.key ||
                        (theme.accentKey.isEmpty && entry.key == 'blue'))
                ? const Icon(Icons.check_rounded)
                : null,
            onTap: () => theme.setAccent(entry.key),
          ),
      ],
    );
  }
}

class _ColorDot extends StatelessWidget {
  const _ColorDot({required this.color});

  final Color color;

  @override
  Widget build(BuildContext context) {
    return Container(
      width: 18,
      height: 18,
      decoration: BoxDecoration(
        color: color,
        shape: BoxShape.circle,
        border: Border.all(color: Colors.white30, width: 1),
      ),
    );
  }
}

/// 莫奈取色开关行。
///
/// 圆形屏幕宽度不足，标题和 Switch 并排会被挤压到看不见，
/// 因此标题独占一行，状态文字与开关放第二行。
class _MonetTile extends StatelessWidget {
  const _MonetTile({
    required this.enabled,
    required this.status,
    required this.onToggle,
  });

  final bool enabled;
  final String status;
  final VoidCallback onToggle;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 2),
      child: Material(
        color: colors.surfaceContainerHigh,
        borderRadius: BorderRadius.circular(WatchShapeTokens.full),
        child: InkWell(
          onTap: onToggle,
          borderRadius: BorderRadius.circular(WatchShapeTokens.full),
          child: Semantics(
            toggled: enabled,
            child: Padding(
              padding: const EdgeInsets.fromLTRB(16, 8, 8, 8),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(
                    '莫奈取色',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: theme.textTheme.bodyLarge?.copyWith(
                      color: colors.onSurface,
                      fontWeight: FontWeight.w500,
                    ),
                  ),
                  const SizedBox(height: 2),
                  Row(
                    children: [
                      Expanded(
                        child: Text(
                          status,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: theme.textTheme.bodySmall?.copyWith(
                            color: colors.onSurface.withValues(alpha: .6),
                          ),
                        ),
                      ),
                      SizedBox(
                        width: 44,
                        height: 32,
                        child: FittedBox(
                          fit: BoxFit.contain,
                          child: Switch(
                            value: enabled,
                            onChanged: (_) => onToggle(),
                          ),
                        ),
                      ),
                    ],
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}
