// Copyright (c) 2025-2026 mjiutang
// SPDX-License-Identifier: MIT
//
// 离线歌单 — 复用「我的歌单」版式的无网可听列表
//
// 列表页：已收编的离线歌单 + 「扫描已缓存歌单」（自动收编整单已缓存的歌单）
// 详情页：曲目列表，已缓存的走本地文件播放，整单播放/随机/移除离线

import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../models/song.dart';
import '../../providers/auth_provider.dart';
import '../../providers/player_provider.dart';
import '../../providers/playlist_provider.dart';
import '../../services/download_manager_service.dart';
import '../../services/offline_playlist_service.dart';
import '../widgets/watch_scaffold.dart';
import '../widgets/watch_scroll_list.dart';
import '../widgets/watch_song_tile.dart';

class WatchOfflinePlaylistsScreen extends StatefulWidget {
  const WatchOfflinePlaylistsScreen({super.key});
  @override
  State<WatchOfflinePlaylistsScreen> createState() =>
      _WatchOfflinePlaylistsScreenState();
}

class _WatchOfflinePlaylistsScreenState
    extends State<WatchOfflinePlaylistsScreen> {
  bool _scanning = false;
  String? _scanNote;

  /// 遍历我的歌单，整单已缓存的自动收编为离线歌单
  Future<void> _scan() async {
    if (_scanning) return;
    final auth = context.read<AuthProvider>();
    if (!auth.isLoggedIn) {
      setState(() => _scanNote = '登录后可扫描');
      return;
    }
    setState(() {
      _scanning = true;
      _scanNote = null;
    });
    final provider = context.read<PlaylistProvider>();
    final offline = context.read<OfflinePlaylistService>();
    var adopted = 0;
    try {
      final uid = auth.user?.userId;
      if (uid != null && provider.userPlaylists.isEmpty) {
        await provider.fetchUserPlaylist(uid);
      }
      final lists = provider.userPlaylists;
      for (var i = 0; i < lists.length; i++) {
        if (!mounted) return;
        setState(() => _scanNote = '扫描中 ${i + 1}/${lists.length}');
        final playlist = lists[i];
        if (offline.contains(OfflinePlaylistService.keyOf(playlist))) {
          continue;
        }
        final id =
            playlist.globalCollectionId ??
            (playlist.createUserId != null
                ? 'collection_3_${playlist.createUserId}_${playlist.id}_0'
                : playlist.id.toString());
        await provider.fetchPlaylistDetail(id);
        final songs = provider.currentPlaylist?.songs ?? const <Song>[];
        if (await offline.adoptIfFullyCached(playlist, songs)) adopted++;
      }
    } catch (_) {
      // 扫描失败保留已收编结果
    }
    if (!mounted) return;
    setState(() {
      _scanning = false;
      _scanNote = adopted > 0 ? '已加入 $adopted 个歌单' : '没有新的已缓存歌单';
    });
  }

  @override
  Widget build(BuildContext context) {
    final offline = context.watch<OfflinePlaylistService>();
    final playlists = offline.playlists;
    return WatchScaffold(
      body: Column(
        children: [
          const WatchCatalogTitle('离线歌单'),
          Padding(
            padding: const EdgeInsets.only(bottom: 4),
            child: _ScanToggle(
              label: _scanNote ?? '扫描已缓存',
              busy: _scanning,
              onTap: _scan,
            ),
          ),
          Expanded(
            child: playlists.isEmpty
                ? WatchCatalogNotice(
                    _scanning ? '正在扫描' : '还没有离线歌单\n整单下载后自动加入',
                    icon: Icons.download_for_offline_outlined,
                    busy: _scanning,
                  )
                : WatchScrollList(
                    itemCount: playlists.length,
                    itemExtent: 54,
                    itemBuilder: (_, index) =>
                        _OfflinePill(entry: playlists[index]),
                  ),
          ),
        ],
      ),
    );
  }
}

/// 扫描按钮小胶囊（与歌单页排序胶囊同版式）
class _ScanToggle extends StatelessWidget {
  const _ScanToggle({required this.label, required this.busy, required this.onTap});
  final String label;
  final bool busy;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Center(
      child: Material(
        color: theme.colorScheme.surfaceContainerHighest,
        shape: const StadiumBorder(),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: busy ? null : onTap,
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 3),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                if (busy)
                  const SizedBox.square(
                    dimension: 12,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  )
                else
                  Icon(
                    Icons.search_rounded,
                    size: 13,
                    color: theme.colorScheme.onSurfaceVariant,
                  ),
                const SizedBox(width: 4),
                Flexible(
                  child: Text(
                    label,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: theme.textTheme.labelSmall?.copyWith(
                      color: theme.colorScheme.onSurfaceVariant,
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _OfflinePill extends StatelessWidget {
  const _OfflinePill({required this.entry});
  final OfflinePlaylist entry;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    // watch 下载管理器：曲目缓存状态变化时刷新计数
    final offline = context.watch<OfflinePlaylistService>();
    context.watch<DownloadManagerService>();
    final cached = offline.cachedCount(entry.songs);
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 2),
      child: Material(
        color: theme.colorScheme.secondaryContainer,
        shape: const StadiumBorder(),
        clipBehavior: Clip.antiAlias,
        child: Stack(
          fit: StackFit.expand,
          children: [
            Align(
              alignment: const Alignment(.72, 0),
              child: Icon(
                Icons.download_for_offline_rounded,
                color: theme.colorScheme.onSecondaryContainer.withValues(
                  alpha: .4,
                ),
                size: 42,
              ),
            ),
            if (entry.coverUrl?.isNotEmpty == true)
              CachedNetworkImage(
                imageUrl: entry.coverUrl!,
                fit: BoxFit.cover,
                memCacheWidth: 320,
                fadeInDuration: Duration.zero,
                errorWidget: (_, __, ___) => const SizedBox.shrink(),
              ),
            const DecoratedBox(
              decoration: BoxDecoration(
                gradient: LinearGradient(
                  colors: [
                    Color(0xDD000000),
                    Color(0x99000000),
                    Color(0x45000000),
                  ],
                ),
              ),
            ),
            Material(
              type: MaterialType.transparency,
              child: InkWell(
                onTap: () => Navigator.push(
                  context,
                  MaterialPageRoute<void>(
                    builder: (_) => WatchOfflinePlaylistSongsScreen(
                      key: ValueKey(entry.key),
                      playlistKey: entry.key,
                    ),
                  ),
                ),
                child: Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 14),
                  child: Column(
                    mainAxisAlignment: MainAxisAlignment.center,
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        entry.name,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: theme.textTheme.bodyMedium?.copyWith(
                          color: Colors.white,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                      Text(
                        '已缓存 $cached/${entry.total} 首',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: theme.textTheme.labelSmall?.copyWith(
                          color: Colors.white,
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class WatchOfflinePlaylistSongsScreen extends StatelessWidget {
  const WatchOfflinePlaylistSongsScreen({
    super.key,
    required this.playlistKey,
  });

  final String playlistKey;

  @override
  Widget build(BuildContext context) {
    final offline = context.watch<OfflinePlaylistService>();
    // 缓存状态变化时刷新本地解析结果
    context.watch<DownloadManagerService>();
    final entry = _find(offline, playlistKey);
    if (entry == null) {
      return const WatchScaffold(
        body: WatchCatalogNotice(
          '已移除离线歌单',
          icon: Icons.download_for_offline_outlined,
        ),
      );
    }
    final songs = entry.songs;
    final resolved = [for (final s in songs) offline.resolve(s)];
    // 离线可播队列：仅已缓存曲目（toSong 生成本地 filePath）
    final cachedSongs = [
      for (var i = 0; i < songs.length; i++)
        if (offline.isCached(songs[i])) resolved[i],
    ];
    final cached = cachedSongs.length;
    final current = context.select((PlayerProvider p) => p.currentSong);
    return WatchScaffold(
      body: Column(
        children: [
          WatchCatalogTitle(
            entry.name,
            caption: '已缓存 $cached/${songs.length}',
          ),
          Expanded(
            child: songs.isEmpty
                ? const WatchCatalogNotice(
                    '歌单里没有歌',
                    icon: Icons.queue_music_rounded,
                  )
                : WatchScrollList(
                    itemCount: songs.length + 1,
                    itemExtent: 52,
                    itemBuilder: (context, index) {
                      final player = context.read<PlayerProvider>();
                      if (index == 0) {
                        return LayoutBuilder(
                          builder: (context, constraints) {
                            final compact = constraints.maxWidth < 156;
                            final gap = compact ? 2.0 : 6.0;
                            final size = compact
                                ? ((constraints.maxWidth - gap * 2) / 3).clamp(
                                    38.0,
                                    48.0,
                                  )
                                : 48.0;
                            final style = IconButton.styleFrom(
                              minimumSize: Size.square(size),
                              padding: EdgeInsets.zero,
                              tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                            );
                            return Center(
                              child: Row(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  SizedBox.square(
                                    dimension: size,
                                    child: IconButton.filledTonal(
                                      tooltip: '随机播放',
                                      style: style,
                                      iconSize: compact ? 20 : 24,
                                      icon: const Icon(Icons.shuffle_rounded),
                                      onPressed: cached == 0
                                          ? null
                                          : () {
                                              final shuffled = List<Song>.of(
                                                cachedSongs,
                                              )..shuffle();
                                              player.playSong(
                                                shuffled.first,
                                                playlist: shuffled,
                                              );
                                            },
                                    ),
                                  ),
                                  SizedBox(width: gap),
                                  SizedBox.square(
                                    dimension: size,
                                    child: IconButton.filled(
                                      tooltip: '播放全部',
                                      style: style,
                                      iconSize: compact ? 22 : 24,
                                      icon: const Icon(
                                        Icons.play_arrow_rounded,
                                      ),
                                      onPressed: cached == 0
                                          ? null
                                          : () => player.playSong(
                                              cachedSongs.first,
                                              playlist: cachedSongs,
                                            ),
                                    ),
                                  ),
                                  SizedBox(width: gap),
                                  SizedBox.square(
                                    dimension: size,
                                    child: IconButton.filledTonal(
                                      tooltip: '移除离线歌单',
                                      style: style,
                                      iconSize: compact ? 20 : 24,
                                      icon: const Icon(
                                        Icons.delete_outline_rounded,
                                      ),
                                      onPressed: () async {
                                        await offline.remove(entry.key);
                                        if (context.mounted) {
                                          Navigator.pop(context);
                                        }
                                      },
                                    ),
                                  ),
                                ],
                              ),
                            );
                          },
                        );
                      }
                      final song = resolved[index - 1];
                      final isCached = offline.isCached(songs[index - 1]);
                      return WatchSongTile.fromSong(
                        song: song,
                        isPlaying: watchSameSong(current, song),
                        trailing: isCached
                            ? Icon(
                                Icons.download_done_rounded,
                                size: 16,
                                color: Theme.of(
                                  context,
                                ).colorScheme.primary,
                              )
                            : Icon(
                                Icons.cloud_off_rounded,
                                size: 16,
                                color: Theme.of(
                                  context,
                                ).colorScheme.outline,
                              ),
                        onTap: () => player.playSong(
                          song,
                          // 已缓存曲目进本地队列；未缓存的单独试播（在线兜底）
                          playlist: isCached ? cachedSongs : resolved,
                        ),
                      );
                    },
                  ),
          ),
        ],
      ),
    );
  }

  static OfflinePlaylist? _find(
    OfflinePlaylistService service,
    String key,
  ) {
    for (final p in service.playlists) {
      if (p.key == key) return p;
    }
    return null;
  }
}
