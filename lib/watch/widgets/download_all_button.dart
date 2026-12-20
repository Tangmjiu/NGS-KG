// Copyright (c) 2025-2026 mjiutang
// SPDX-License-Identifier: MIT
//
// 整列表下载按钮 — 歌单 / 榜单 / 收藏页通用
//
// 空闲：点击弹音质选择，确认后开始串行下载
// 进行中：显示进度 x/n + 停止按钮

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../constants/quality.dart';
import '../../models/playlist.dart';
import '../../models/song.dart';
import '../../services/playlist_download_service.dart';
import '../screens/login_screen.dart';
import 'round_list_tile.dart';

class WatchDownloadAllButton extends StatelessWidget {
  const WatchDownloadAllButton({
    super.key,
    required this.songs,
    this.compact = false,
    this.tooltip = '下载全部',
    this.playlist,
  });

  /// 待下载的曲目列表
  final List<Song> songs;

  /// true=塞进按钮行的图标形态；false=独立一行（进度+停止）
  final bool compact;

  final String tooltip;

  /// 来源歌单（整单下载时同步登记为离线歌单）
  final Playlist? playlist;

  @override
  Widget build(BuildContext context) {
    final service = context.watch<PlaylistDownloadService>();
    final queued = service.queuedBatchCount;
    final running = service.isRunning;
    final actionStyle = IconButton.styleFrom(
      minimumSize: const Size.square(36),
      padding: EdgeInsets.zero,
      tapTargetSize: MaterialTapTargetSize.shrinkWrap,
    );
    final button = IconButton.filledTonal(
      // 有任务在跑时点此按钮 = 加入队列排队（不再被禁止）
      tooltip: running ? '加入队列（待下 ${queued + 1}）' : tooltip,
      style: compact
          ? null
          : IconButton.styleFrom(
              minimumSize: const Size.square(40),
              padding: EdgeInsets.zero,
              tapTargetSize: MaterialTapTargetSize.shrinkWrap,
            ),
      iconSize: compact ? null : 20,
      icon: Icon(running ? Icons.add_to_queue_rounded : Icons.download_rounded),
      onPressed: songs.isEmpty ? null : () => _pickQuality(context),
    );
    if (compact) return button;
    if (!running && queued == 0) {
      return IconButton.filledTonal(
        tooltip: tooltip,
        icon: const Icon(Icons.download_rounded),
        onPressed: songs.isEmpty ? null : () => _pickQuality(context),
      );
    }
    final theme = Theme.of(context);
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        Wrap(
          alignment: WrapAlignment.center,
          crossAxisAlignment: WrapCrossAlignment.center,
          spacing: 4,
          runSpacing: 2,
          children: [
            SizedBox.square(dimension: 40, child: button),
            if (running) ...[
              Text(
                '${service.done}/${service.total}',
                style: theme.textTheme.labelMedium?.copyWith(
                  fontFeatures: const [FontFeature.tabularFigures()],
                ),
              ),
              IconButton(
                tooltip: '停止当前歌单',
                style: actionStyle,
                iconSize: 20,
                icon: const Icon(Icons.stop_rounded),
                onPressed: service.cancel,
              ),
            ],
          ],
        ),
        if (queued > 0)
          Wrap(
            alignment: WrapAlignment.center,
            crossAxisAlignment: WrapCrossAlignment.center,
            spacing: 2,
            children: [
              Text(
                '排队 $queued',
                style: theme.textTheme.labelSmall?.copyWith(
                  color: theme.colorScheme.primary,
                ),
              ),
              IconButton(
                tooltip: '清空排队',
                style: actionStyle,
                iconSize: 18,
                icon: const Icon(Icons.playlist_remove_rounded),
                onPressed: service.cancelQueued,
              ),
            ],
          ),
      ],
    );
  }

  /// 弹出音质选择（一步确认即加入下载队列）
  Future<void> _pickQuality(BuildContext context) async {
    final service = context.read<PlaylistDownloadService>();
    if (songs.isEmpty) return;
    final count = songs.length;
    final queued = service.queuedBatchCount;
    final running = service.isRunning;
    final quality = await showDialog<String>(
      context: context,
      useSafeArea: false,
      animationStyle: AnimationStyle.noAnimation,
      builder: (ctx) => WatchFlowPage(
        title: running ? '加入下载队列' : '下载全部',
        center: true,
        children: [
          Text(
            running && queued > 0
                ? '共 $count 首 · 前面还有 $queued 个歌单'
                : '共 $count 首',
            textAlign: TextAlign.center,
          ),
          const SizedBox(height: 4),
          for (final level in Quality.levels)
            RoundListTile(
              title: Quality.label(level),
              leading: const Icon(Icons.graphic_eq_rounded),
              onTap: () => Navigator.pop(ctx, level),
            ),
          RoundListTile(
            title: '取消',
            leading: const Icon(Icons.close_rounded),
            onTap: () => Navigator.pop(ctx),
          ),
        ],
      ),
    );
    if (quality == null || !context.mounted) return;
    // 后台队列下载，不阻塞页面；传入歌单则同步登记离线歌单
    unawaited(service.start(List.of(songs), quality, playlist: playlist));
  }
}
