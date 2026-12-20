// Copyright (c) 2025-2026 mjiutang
// SPDX-License-Identifier: MIT
//
// 正在下载 — 显示当前下载、批量任务进度与排队曲目
//
// 数据来源：
//   - DownloadManagerService：单曲下载的实时进度（手动下载 / 边听边下 / 整单下载共用）
//   - PlaylistDownloadService：整单批量任务的进度、当前曲目与排队队列

import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../models/song.dart';
import '../../services/download_manager_service.dart';
import '../../services/playlist_download_service.dart';
import '../widgets/round_list_tile.dart';
import '../widgets/watch_scaffold.dart';
import '../widgets/watch_scroll_list.dart';

class WatchDownloadQueueScreen extends StatelessWidget {
  const WatchDownloadQueueScreen({super.key});

  @override
  Widget build(BuildContext context) {
    final manager = context.watch<DownloadManagerService>();
    final batch = context.watch<PlaylistDownloadService>();
    final queue = batch.queueSongs;
    final queuedNames = batch.queuedBatchNames;
    final managerActive = manager.isBusy;
    final batchActive = batch.isActive;

    // 与 _buildRow 共用的行布局条件
    final hasActive = managerActive || (batchActive && batch.currentSong != null);
    final hasBatch = batchActive || batch.total > 0;
    final hasQueuedBatches = queuedNames.isNotEmpty;
    final rowCount =
        (hasActive ? 1 : 0) +
        (hasBatch ? 1 : 0) +
        (queue.isEmpty ? 0 : 1 + queue.length) +
        (hasQueuedBatches ? 1 + queuedNames.length : 0);

    final caption = batchActive
        ? '整单 ${batch.done}/${batch.total}'
        : managerActive
        ? null
        : batch.total > 0
        ? '上次 ${batch.done}/${batch.total}'
        : '无任务';
    return WatchScaffold(
      body: Column(
        children: [
          WatchCatalogTitle(
            '正在下载',
            caption: queuedNames.isNotEmpty
                ? '${caption == null ? '' : '$caption · '}排队 ${queuedNames.length} 单'
                : caption,
          ),
          Expanded(
            child: rowCount == 0
                ? const WatchCatalogNotice(
                    '没有下载任务',
                    icon: Icons.download_rounded,
                  )
                : WatchScrollList(
                    itemCount: rowCount,
                    itemBuilder: (context, index) => _buildRow(
                      context,
                      index,
                      manager,
                      batch,
                      queue,
                      queuedNames,
                      hasActive,
                      hasBatch,
                      hasQueuedBatches,
                    ),
                  ),
          ),
        ],
      ),
    );
  }

  Widget _buildRow(
    BuildContext context,
    int index,
    DownloadManagerService manager,
    PlaylistDownloadService batch,
    List<Song> queue,
    List<String> queuedNames,
    bool hasActive,
    bool hasBatch,
    bool hasQueuedBatches,
  ) {
    // 正在下载卡片
    if (hasActive) {
      if (index == 0) {
        if (manager.isBusy) {
          return _ActiveCard(
            title: manager.activeTitle ?? '正在下载…',
            detail: manager.isAttaching ? '正在保存封面和歌词' : '下载中',
            progress: manager.progress,
          );
        }
        return _ActiveCard(
          title: batch.currentSong?.name ?? '正在准备…',
          detail: '获取下载地址',
          progress: null,
        );
      }
      index -= 1;
    }

    // 批量任务汇总 / 最近一次结果
    if (hasBatch) {
      if (index == 0) {
        if (batch.isActive) return _BatchSummary(batch: batch);
        return Padding(
          padding: const EdgeInsets.symmetric(horizontal: 18),
          child: Center(
            child: Text(
              '已完成 ${batch.done}/${batch.total}'
              '${batch.failed > 0 ? ' · 失败 ${batch.failed}' : ''}'
              '${batch.skipped > 0 ? ' · 跳过 ${batch.skipped}' : ''}',
              style: Theme.of(context).textTheme.labelSmall?.copyWith(
                color: Theme.of(context).colorScheme.onSurfaceVariant,
              ),
            ),
          ),
        );
      }
      index -= 1;
    }

    // 当前歌单的排队曲目区（标题 + 曲目）
    if (queue.isNotEmpty) {
      if (index == 0) {
        return Center(
          child: Semantics(
            header: true,
            child: Text(
              '排队中 · ${queue.length} 首',
              style: Theme.of(context).textTheme.labelLarge?.copyWith(
                color: Theme.of(context).colorScheme.primary,
              ),
            ),
          ),
        );
      }
      if (index <= queue.length) {
        final song = queue[index - 1];
        return RoundListTile(
          title: song.name,
          subtitle: song.artistDisplay.isEmpty ? null : song.artistDisplay,
          leading: const Icon(Icons.schedule_rounded),
          trailing: const Text('排队中'),
        );
      }
      index -= 1 + queue.length;
    }

    // 排队歌单区（标题 + 各歌单）
    if (hasQueuedBatches) {
      return _queuedBatchRow(context, index, queuedNames, batch);
    }
    return const SizedBox.shrink();
  }

  /// 排队歌单区：队列中的歌单名称（当前歌单不在此列）
  Widget _queuedBatchRow(
    BuildContext context,
    int index,
    List<String> names,
    PlaylistDownloadService batch,
  ) {
    if (index == 0) {
      return Row(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          Flexible(
            child: Text(
              '排队歌单 · ${names.length} 个',
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: Theme.of(context).textTheme.labelLarge?.copyWith(
                color: Theme.of(context).colorScheme.primary,
              ),
            ),
          ),
          IconButton(
            tooltip: '清空排队',
            icon: const Icon(Icons.playlist_remove_rounded, size: 20),
            onPressed: batch.cancelQueued,
          ),
        ],
      );
    }
    return RoundListTile(
      title: names[index - 1],
      leading: const Icon(Icons.queue_music_rounded),
      trailing: Text('第 ${index + 1} 位'),
    );
  }
}

/// 正在下载的曲目卡片：标题 + 状态 + 进度条
class _ActiveCard extends StatelessWidget {
  const _ActiveCard({
    required this.title,
    required this.detail,
    required this.progress,
  });

  final String title;
  final String detail;
  final double? progress;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 2, 16, 6),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(
            title,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: theme.textTheme.bodyMedium?.copyWith(
              fontWeight: FontWeight.w700,
            ),
          ),
          const SizedBox(height: 2),
          Text(
            detail,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: theme.textTheme.labelSmall?.copyWith(
              color: theme.colorScheme.onSurfaceVariant,
            ),
          ),
          const SizedBox(height: 6),
          // progress 为 null（开下前 / 保存封面歌词阶段）用不定进度条；
          // 有值时用确定进度条，收尾阶段会走到 isAttaching 文案。
          if (progress != null)
            ClipRRect(
              borderRadius: BorderRadius.circular(3),
              child: LinearProgressIndicator(
                value: progress,
                minHeight: 5,
              ),
            )
          else
            const ClipRRect(
              borderRadius: BorderRadius.all(Radius.circular(3)),
              child: LinearProgressIndicator(minHeight: 5),
            ),
        ],
      ),
    );
  }
}

/// 整单下载汇总：x/n + 失败/跳过 + 停止按钮
class _BatchSummary extends StatelessWidget {
  const _BatchSummary({required this.batch});

  final PlaylistDownloadService batch;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 16),
      child: Row(
        children: [
          Expanded(
            child: Text(
              '整单下载 ${batch.done}/${batch.total}'
              '${batch.failed > 0 ? ' · 失败 ${batch.failed}' : ''}'
              '${batch.skipped > 0 ? ' · 跳过 ${batch.skipped}' : ''}',
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: theme.textTheme.labelSmall?.copyWith(
                color: theme.colorScheme.onSurfaceVariant,
              ),
            ),
          ),
          IconButton(
            tooltip: '停止下载',
            icon: const Icon(Icons.stop_rounded),
            onPressed: batch.cancel,
          ),
        ],
      ),
    );
  }
}
