// Copyright (c) 2025-2026 mjiutang
// SPDX-License-Identifier: MIT

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:provider/provider.dart';

import '../services/watch_update_service.dart';
import '../theme/watch_theme.dart';
import '../widgets/round_list_tile.dart';
import 'login_screen.dart' show WatchFlowPage;

/// Watch 版本更新设置。
class WatchUpdateSettingsScreen extends StatefulWidget {
  const WatchUpdateSettingsScreen({super.key});

  @override
  State<WatchUpdateSettingsScreen> createState() =>
      _WatchUpdateSettingsScreenState();
}

class _WatchUpdateSettingsScreenState extends State<WatchUpdateSettingsScreen> {
  @override
  void initState() {
    super.initState();
    final update = context.read<WatchUpdateService>();
    if (!update.initialized) {
      update.init();
    }
  }

  Future<void> _openUrl(String url) async {
    try {
      await const MethodChannel(
        'com.mjiutang.ngskg/update',
      ).invokeMethod<void>('openUrl', url);
    } catch (_) {
      if (mounted) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(const SnackBar(content: Text('无法打开下载页面')));
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final update = context.watch<WatchUpdateService>();
    final latest = update.latest;
    return WatchFlowPage(
      title: '更新',
      children: [
        const _UpdateScopeNotice(),
        const SizedBox(height: 6),
        _UpdateChannelTile(
          title: '预发布版',
          subtitle: '包含 preview / beta 版本',
          value: update.includePrerelease,
          onChanged: (value) => update.setIncludePrerelease(value),
        ),
        _UpdateChannelTile(
          title: '正式版',
          subtitle: '只接收稳定版本',
          value: update.includeRelease,
          onChanged: (value) => update.setIncludeRelease(value),
        ),
        const SizedBox(height: 6),
        RoundListTile(
          title: '检查更新',
          subtitle: _statusText(update),
          leading: update.isChecking
              ? const SizedBox.square(
                  dimension: 20,
                  child: CircularProgressIndicator(strokeWidth: 2),
                )
              : const Icon(Icons.system_update_rounded),
          onTap: update.isChecking ? null : () => update.check(),
        ),
        if (latest != null) ...[
          const SizedBox(height: 6),
          _ReleaseCard(
            release: latest,
            onOpen: () => _openUrl(latest.downloadUrl ?? latest.htmlUrl),
          ),
        ],
      ],
    );
  }

  String _statusText(WatchUpdateService update) {
    switch (update.status) {
      case WatchUpdateStatus.idle:
        return '当前 ${update.currentVersion} · ${update.channelSummary}';
      case WatchUpdateStatus.checking:
        return '正在检查 watch 分支';
      case WatchUpdateStatus.available:
        return '发现 ${update.latest?.tagName ?? '新版本'}';
      case WatchUpdateStatus.upToDate:
        return '已是最新版本 · 只检查 watch 分支';
      case WatchUpdateStatus.failed:
        return '检查失败，点此重试';
    }
  }
}

class _UpdateScopeNotice extends StatelessWidget {
  const _UpdateScopeNotice();

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: colors.surfaceContainerHighest,
        borderRadius: BorderRadius.circular(WatchShapeTokens.medium),
      ),
      child: Text(
        '只检查 GitHub 的 watch 分支 Release。默认同时检查预发布版和正式版。',
        textAlign: TextAlign.center,
        style: Theme.of(
          context,
        ).textTheme.bodySmall?.copyWith(color: colors.onSurfaceVariant),
      ),
    );
  }
}

class _UpdateChannelTile extends StatelessWidget {
  const _UpdateChannelTile({
    required this.title,
    required this.subtitle,
    required this.value,
    required this.onChanged,
  });

  final String title;
  final String subtitle;
  final bool value;
  final ValueChanged<bool> onChanged;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 2),
      child: Material(
        color: colors.surfaceContainerHigh,
        borderRadius: BorderRadius.circular(WatchShapeTokens.full),
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 8, 8, 8),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(
                title,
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
                      subtitle,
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
                      child: Switch(value: value, onChanged: onChanged),
                    ),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _ReleaseCard extends StatelessWidget {
  const _ReleaseCard({required this.release, required this.onOpen});

  final WatchReleaseInfo release;
  final VoidCallback onOpen;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: colors.primaryContainer,
        borderRadius: BorderRadius.circular(WatchShapeTokens.medium),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(
            '发现 ${release.typeLabel}',
            style: Theme.of(
              context,
            ).textTheme.labelMedium?.copyWith(color: colors.onPrimaryContainer),
            textAlign: TextAlign.center,
          ),
          const SizedBox(height: 2),
          Text(
            release.tagName,
            style: Theme.of(context).textTheme.titleMedium?.copyWith(
              color: colors.onPrimaryContainer,
              fontWeight: FontWeight.w700,
            ),
            textAlign: TextAlign.center,
          ),
          const SizedBox(height: 8),
          FilledButton.tonal(
            onPressed: onOpen,
            child: Text(release.downloadUrl == null ? '查看 Release' : '打开下载'),
          ),
        ],
      ),
    );
  }
}
