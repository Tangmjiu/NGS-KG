// Copyright (c) 2025-2026 mjiutang
// SPDX-License-Identifier: MIT
//
// 离线歌单 — 整歌单缓存后可在无网环境下浏览并播放
//
// 行为约定：
//   - 整歌单下载时同步登记歌单快照（元数据+曲目清单）到本地 JSON
//   - 播放时按 hash 将曲目解析为本地 DownloadedTrack（toSong 带 filePath），
//     未缓存的曲目保留在线 Song 兜底，无网时自然跳过失败
//   - 「扫描已缓存歌单」：遍历我的歌单，全部曲目 hash 均已下载的自动收编
//   - 覆盖安装/重启后快照仍在（与下载文件同一 documents 目录）

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:path_provider/path_provider.dart';

import '../models/playlist.dart';
import '../models/song.dart';
import 'download_manager_service.dart';

/// 离线歌单元数据 + 曲目快照
class OfflinePlaylist {
  const OfflinePlaylist({
    required this.key,
    required this.name,
    required this.songs,
    this.coverUrl,
    required this.savedAt,
  });

  /// 唯一键：`globalCollectionId ?? 'id_<playlist.id>'`
  final String key;
  final String name;
  final String? coverUrl;
  final List<Song> songs;
  final DateTime savedAt;

  int get total => songs.length;
}

class OfflinePlaylistService extends ChangeNotifier {
  OfflinePlaylistService(this._downloads);

  final DownloadManagerService _downloads;

  List<OfflinePlaylist> _playlists = const [];
  bool _loaded = false;

  List<OfflinePlaylist> get playlists => _playlists;

  static String keyOf(Playlist playlist) =>
      playlist.globalCollectionId ?? 'id_${playlist.id}';

  /// 读取本地快照（启动时调用一次）
  Future<void> load() async {
    if (_loaded) return;
    _loaded = true;
    try {
      final file = await _file();
      if (!await file.exists()) return;
      final raw = jsonDecode(await file.readAsString());
      if (raw is! List) return;
      _playlists = [
        for (final item in raw)
          if (item is Map<String, dynamic>) _fromJson(item),
      ];
      notifyListeners();
    } catch (_) {
      // 快照损坏则从空开始，不影响主功能
    }
  }

  /// 登记/覆盖一个离线歌单（整歌单下载开始时调用，幂等）
  Future<void> register(Playlist playlist, List<Song> songs) async {
    if (songs.isEmpty) return;
    await load();
    final key = keyOf(playlist);
    final entry = OfflinePlaylist(
      key: key,
      name: playlist.name,
      coverUrl: playlist.coverUrl,
      songs: List.of(songs),
      savedAt: DateTime.now(),
    );
    _playlists = [
      entry,
      for (final p in _playlists)
        if (p.key != key) p,
    ];
    notifyListeners();
    await _persist();
  }

  /// 收编一个已完整缓存的歌单；不满足条件返回 false
  Future<bool> adoptIfFullyCached(Playlist playlist, List<Song> songs) async {
    if (songs.isEmpty) return false;
    final downloadable = [
      for (final s in songs)
        if (s.hash != null && s.hash!.trim().isNotEmpty) s,
    ];
    if (downloadable.isEmpty) return false;
    for (final song in downloadable) {
      if (!_isCached(song)) return false;
    }
    await register(playlist, songs);
    return true;
  }

  /// 移除离线歌单（不动已下载的音频文件）
  Future<void> remove(String key) async {
    _playlists = [for (final p in _playlists) if (p.key != key) p];
    notifyListeners();
    await _persist();
  }

  bool contains(String key) => _playlists.any((p) => p.key == key);

  /// 该曲是否已有本地缓存（任一音质）
  bool isCached(Song song) => _isCached(song);

  int cachedCount(List<Song> songs) =>
      songs.where(_isCached).length;

  /// 解析为可播放 Song：有缓存用本地文件，否则保留在线 Song 兜底
  Song resolve(Song song) => localOf(song) ?? song;

  /// 本地缓存对应的 DownloadedTrack.toSong()；无缓存返回 null
  Song? localOf(Song song) => _downloads.localResolve(song);

  bool _isCached(Song song) => localOf(song) != null;

  Future<File> _file() async {
    final dir = await getApplicationDocumentsDirectory();
    return File('${dir.path}/offline_playlists.json');
  }

  Future<void> _persist() async {
    try {
      final file = await _file();
      await file.writeAsString(
        jsonEncode([for (final p in _playlists) _toJson(p)]),
        flush: true,
      );
    } catch (_) {
      // 写盘失败下次再试，不影响内存态
    }
  }

  Map<String, dynamic> _toJson(OfflinePlaylist p) => {
    'key': p.key,
    'name': p.name,
    'coverUrl': p.coverUrl,
    'savedAt': p.savedAt.millisecondsSinceEpoch,
    'songs': [for (final s in p.songs) _songToJson(s)],
  };

  OfflinePlaylist _fromJson(Map<String, dynamic> json) => OfflinePlaylist(
    key: json['key'] as String? ?? '',
    name: json['name'] as String? ?? '',
    coverUrl: json['coverUrl'] as String?,
    songs: [
      for (final item in json['songs'] as List? ?? const [])
        if (item is Map<String, dynamic>) _songFromJson(item),
    ],
    savedAt: DateTime.fromMillisecondsSinceEpoch(
      (json['savedAt'] as num?)?.toInt() ?? 0,
    ),
  );

  Map<String, dynamic> _songToJson(Song s) => {
    'id': s.id,
    'name': s.name,
    'artists': s.artists,
    'albumName': s.albumName,
    'albumId': s.albumId,
    'duration': s.duration,
    'hash': s.hash,
    'mixSongId': s.mixSongId,
    'albumCoverUrl': s.albumCoverUrl,
  };

  Song _songFromJson(Map<String, dynamic> j) => Song(
    id: j['id'] as int? ?? 0,
    name: j['name'] as String? ?? '',
    artists: List<String>.from(j['artists'] as List? ?? const []),
    albumName: j['albumName'] as String?,
    albumId: j['albumId'] as int? ?? 0,
    duration: j['duration'] as int? ?? 0,
    hash: j['hash'] as String?,
    mixSongId: j['mixSongId'] as int?,
    albumCoverUrl: j['albumCoverUrl'] as String?,
  );
}
