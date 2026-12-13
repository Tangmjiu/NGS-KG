// Copyright (c) 2025-2026 mjiutang
// SPDX-License-Identifier: MIT

import 'dart:io';

import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../constants/quality.dart';
import '../../models/song.dart';
import '../../providers/audio_settings_provider.dart';
import '../../providers/auth_provider.dart';
import '../../services/download_manager_service.dart';
import '../widgets/round_list_tile.dart';
import 'login_screen.dart';

class WatchDownloadManagementScreen extends StatefulWidget {
  const WatchDownloadManagementScreen({super.key, required this.song});
  final Song song;

  @override
  State<WatchDownloadManagementScreen> createState() =>
      _WatchDownloadManagementScreenState();
}

class _WatchDownloadManagementScreenState
    extends State<WatchDownloadManagementScreen> {
  late Future<List<DownloadVariant>> _variants;
  String? _message;

  @override
  void initState() {
    super.initState();
    _variants = _load();
  }

  Future<List<DownloadVariant>> _load() async {
    final manager = context.read<DownloadManagerService>();
    final auth = context.read<AuthProvider?>();
    await manager.load();
    // 刚登录时权益可能还在拉取，等它落定再按账号状态列音质，
    // 否则 VIP 账号会暂时只看到免费档。
    if (auth != null && auth.isLoggedIn && auth.conceptVipSnapshot == null) {
      await auth.refreshMembership();
    }
    return manager.variantsFor(widget.song);
  }

  Future<void> _save(DownloadVariant variant) async {
    setState(() => _message = null);
    try {
      await context.read<DownloadManagerService>().save(widget.song, variant);
      if (mounted) setState(() => _message = '已下载到手表');
    } catch (e) {
      final reason = switch (e) {
        FormatException() => '文件校验未通过，可换音质重试',
        FileSystemException() => '存储冲突，请重试',
        StateError() => '正在下载其他歌曲，稍后再试',
        _ => '网络异常，请重试',
      };
      if (mounted) setState(() => _message = '下载失败：$reason');
    }
  }

  @override
  Widget build(BuildContext context) {
    final manager = context.watch<DownloadManagerService>();
    final preferred = context.watch<AudioSettingsProvider?>()?.downloadQuality;
    return FutureBuilder<List<DownloadVariant>>(
      future: _variants,
      builder: (context, snapshot) {
        final options = [...?snapshot.data];
        if (preferred != null) {
          final index = options.indexWhere((item) => item.quality == preferred);
          if (index > 0) options.insert(0, options.removeAt(index));
        }
        final colors = Theme.of(context).colorScheme;
        return WatchFlowPage(
          title: '下载到手表',
          symbol: Icon(Icons.download_rounded, color: colors.primary),
          children: [
            Text(
              widget.song.name,
              textAlign: TextAlign.center,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
            ),
            const SizedBox(height: 8),
            if (manager.isBusy && manager.activeTitle != null) ...[
              Text(
                manager.isAttaching
                    ? '正在保存封面和歌词'
                    : manager.activeTitle == widget.song.name
                    ? '正在下载…'
                    : '正在下载其他歌曲',
                textAlign: TextAlign.center,
              ),
              // 音频下完就撤掉进度条，避免停在 100% 不动。
              if (manager.progress != null) ...[
                const SizedBox(height: 6),
                LinearProgressIndicator(value: manager.progress),
              ],
            ],
            if (_message != null)
              Semantics(
                liveRegion: true,
                child: Text(_message!, textAlign: TextAlign.center),
              ),
            if (snapshot.connectionState != ConnectionState.done)
              const Center(child: CircularProgressIndicator())
            else if (snapshot.hasError)
              RoundListTile(
                title: '重试',
                leading: const Icon(Icons.refresh_rounded),
                onTap: () => setState(() => _variants = _load()),
              )
            else if (options.isEmpty)
              const Text('没有可确认的下载音质。', textAlign: TextAlign.center)
            else
              for (final variant in options)
                RoundListTile(
                  title: Quality.label(variant.quality),
                  subtitle:
                      manager.existing(widget.song, variant.quality) != null
                      ? '已下载'
                      : '${(variant.bytes / (1024 * 1024)).toStringAsFixed(1)} MB',
                  leading: Icon(
                    manager.existing(widget.song, variant.quality) != null
                        ? Icons.check_rounded
                        : Icons.graphic_eq_rounded,
                  ),
                  onTap:
                      manager.isBusy ||
                          manager.existing(widget.song, variant.quality) != null
                      ? null
                      : () => _save(variant),
                ),
          ],
        );
      },
    );
  }
}

class WatchDownloadedTrackScreen extends StatefulWidget {
  const WatchDownloadedTrackScreen({super.key, required this.track});
  final DownloadedTrack track;

  @override
  State<WatchDownloadedTrackScreen> createState() =>
      _WatchDownloadedTrackScreenState();
}

class _WatchDownloadedTrackScreenState
    extends State<WatchDownloadedTrackScreen> {
  bool _confirmDelete = false;
  bool _failed = false;

  Future<void> _remove() async {
    final manager = context.read<DownloadManagerService>();
    if (manager.isBusy) return;
    try {
      await manager.remove(widget.track);
      if (mounted && ModalRoute.of(context)?.isCurrent == true) {
        Navigator.pop(context);
      }
    } catch (_) {
      if (mounted) setState(() => _failed = true);
    }
  }

  @override
  Widget build(BuildContext context) {
    final manager = context.watch<DownloadManagerService>();
    final track = widget.track;
    return WatchFlowPage(
      title: track.title,
      children: [
        Text(
          '${Quality.label(track.quality)} · ${track.format.toUpperCase()}',
          textAlign: TextAlign.center,
        ),
        Text(
          '${track.hasCover ? '封面已保存' : '暂无封面'} · ${track.hasLyrics ? '歌词已保存' : '暂无歌词'}',
          textAlign: TextAlign.center,
        ),
        const SizedBox(height: 6),
        if (_failed) const Text('没能删除，请重试。', textAlign: TextAlign.center),
        if (!track.hasCover || !track.hasLyrics)
          RoundListTile(
            title: '补封面和歌词',
            leading: const Icon(Icons.sync_rounded),
            onTap: manager.isBusy ? null : () => manager.fillAttachments(track),
          ),
        if (_confirmDelete) ...[
          RoundListTile(
            title: '确认删除',
            leading: const Icon(Icons.delete_rounded),
            onTap: manager.isBusy ? null : _remove,
          ),
          RoundListTile(
            title: '取消',
            onTap: () => setState(() => _confirmDelete = false),
          ),
        ] else
          RoundListTile(
            title: '删除下载',
            leading: const Icon(Icons.delete_outline_rounded),
            onTap: manager.isBusy
                ? null
                : () => setState(() => _confirmDelete = true),
          ),
      ],
    );
  }
}
