// Copyright (c) 2025-2026 mjiutang
// SPDX-License-Identifier: MIT

import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../constants/quality.dart';
import '../../providers/local_music_provider.dart';
import '../../providers/player_provider.dart';
import '../../services/download_manager_service.dart';
import '../widgets/watch_scaffold.dart';
import '../widgets/watch_scroll_list.dart';
import '../widgets/watch_song_tile.dart';
import 'downloaded_tracks_screen.dart';

class WatchLocalMusicScreen extends StatefulWidget {
  const WatchLocalMusicScreen({super.key});

  @override
  State<WatchLocalMusicScreen> createState() => _WatchLocalMusicScreenState();
}

class _WatchLocalMusicScreenState extends State<WatchLocalMusicScreen> {
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      final local = context.read<LocalMusicProvider>();
      if (!local.scanned) local.scanMusic();
      context.read<DownloadManagerService?>()?.load();
    });
  }

  @override
  Widget build(BuildContext context) {
    final local = context.watch<LocalMusicProvider>();
    final downloads = context.watch<DownloadManagerService?>();
    final currentPath = context.select(
      (PlayerProvider p) => p.currentSong?.filePath,
    );
    final tracks = downloads?.tracks ?? const <DownloadedTrack>[];
    final songs = local.songs;
    final localHeaderIndex = tracks.isEmpty ? 1 : tracks.length + 1;
    final localStart = localHeaderIndex + 1;
    final status = local.isScanning ? '正在扫描手表' : local.error ?? '手表里还没有音乐';
    return WatchScaffold(
      body: Column(
        children: [
          const WatchCatalogTitle('本地音乐'),
          Expanded(
            child: RefreshIndicator(
              onRefresh: () async {
                await downloads?.load(refresh: true);
                await local.scanMusic();
              },
              child: WatchScrollList(
                itemCount: localStart + (songs.isEmpty ? 1 : songs.length) + 1,
                itemExtent: 52,
                itemBuilder: (context, index) {
                  if (index == 0) {
                    final caption = downloads?.loading == true
                        ? '正在读取'
                        : downloads?.loadFailed == true
                        ? '读取失败，下拉重试'
                        : tracks.isEmpty
                        ? '暂无下载'
                        : '${tracks.length} 首';
                    return _MusicSectionHeader('已下载', caption: caption);
                  }
                  if (index < localHeaderIndex) {
                    final track = tracks[index - 1];
                    final song = track.toSong();
                    return WatchSongTile(
                      key: ValueKey(song.filePath),
                      title: song.name,
                      artist: [
                        song.artistDisplay,
                        Quality.label(track.quality),
                      ].where((item) => item.isNotEmpty).join(' · '),
                      subtitle: song.albumName,
                      art: track.hasCover ? song.coverImageProvider : null,
                      isPlaying: currentPath == song.filePath,
                      onTap: () => context.read<PlayerProvider>().playSong(
                        song,
                        playlist: tracks.map((item) => item.toSong()).toList(),
                      ),
                      trailing: IconButton(
                        tooltip: '下载详情',
                        icon: const Icon(Icons.more_horiz_rounded),
                        onPressed: () => Navigator.of(context).push<void>(
                          MaterialPageRoute<void>(
                            builder: (_) =>
                                WatchDownloadedTrackScreen(track: track),
                          ),
                        ),
                      ),
                    );
                  }
                  if (index == localStart - 1) {
                    return const _MusicSectionHeader('手表本地音乐');
                  }
                  final localIndex = index - localStart;
                  if (songs.isEmpty && localIndex == 0) {
                    return Center(
                      child: Text(
                        status,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        textAlign: TextAlign.center,
                      ),
                    );
                  }
                  if (localIndex >= songs.length) {
                    return Center(
                      child: local.isScanning
                          ? const SizedBox.square(
                              dimension: 22,
                              child: CircularProgressIndicator(strokeWidth: 2),
                            )
                          : FilledButton.tonalIcon(
                              onPressed: local.scanMusic,
                              icon: const Icon(Icons.refresh_rounded, size: 16),
                              label: const Text('重新扫描'),
                            ),
                    );
                  }
                  final song = LocalMusicProvider.localSongToSong(
                    songs[localIndex],
                  );
                  return WatchSongTile.fromSong(
                    song: song,
                    isPlaying: currentPath == song.filePath,
                    onTap: () => context.read<PlayerProvider>().playSong(
                      song,
                      playlist: local.toSongList(),
                    ),
                  );
                },
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _MusicSectionHeader extends StatelessWidget {
  const _MusicSectionHeader(this.title, {this.caption});
  final String title;
  final String? caption;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Center(
      child: Semantics(
        header: true,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(
              title,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: theme.textTheme.labelLarge?.copyWith(
                color: theme.colorScheme.primary,
              ),
            ),
            if (caption != null)
              Text(
                caption!,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: theme.textTheme.labelSmall?.copyWith(
                  color: theme.colorScheme.onSurfaceVariant,
                ),
              ),
          ],
        ),
      ),
    );
  }
}
