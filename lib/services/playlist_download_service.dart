// Copyright (c) 2025-2026 mjiutang
// SPDX-License-Identifier: MIT
//
// 整歌单下载 — 支持多个歌单排队下载
//
// 行为约定：
//   - 多个歌单可连续加入队列，逐个串行执行（底层单曲下载锁同时只跑一个）
//   - 歌单内部按曲目串行：本地歌曲、无 hash、已下载过的自动跳过
//   - 音质按降级链匹配（SQ 不可得自动降 HQ/标准）
//   - 停止只作用于当前歌单，队列里其它歌单继续排队；可清空整个队列
//   - 与边听边下/手动下载共用 DownloadManagerService，遇到忙时等待

import 'dart:async';

import 'package:flutter/foundation.dart';

import '../constants/quality.dart';
import '../models/playlist.dart';
import '../models/song.dart';
import 'download_manager_service.dart';
import 'offline_playlist_service.dart';

/// 一个待下载的歌单批次
class _DownloadBatch {
  _DownloadBatch({
    required this.songs,
    required this.quality,
    required this.playlist,
  }) : total = songs.length;

  final List<Song> songs;
  final String quality;
  final Playlist? playlist;
  final int total;

  int done = 0;
  int failed = 0;
  int skipped = 0;
  String? currentTitle;
  Song? currentSong;
  bool cancelRequested = false;
}

class PlaylistDownloadService extends ChangeNotifier {
  PlaylistDownloadService(this._downloads, [this._offline]);

  final DownloadManagerService _downloads;
  final OfflinePlaylistService? _offline;

  final List<_DownloadBatch> _queue = <_DownloadBatch>[];
  _DownloadBatch? _current;
  bool _draining = false;

  // 最近一次完成的统计，供空闲时展示「最近一次」结果
  int _lastDone = 0;
  int _lastTotal = 0;
  int _lastFailed = 0;
  int _lastSkipped = 0;

  /// 是否还有任务（正在下载或排队中）
  bool get isActive => _current != null || _queue.isNotEmpty;

  /// 是否正在下载某个歌单
  bool get isRunning => _current != null;

  /// 排队中的歌单数（不含正在下载的）
  int get queuedBatchCount => _queue.length;

  /// 排队歌单名称（供正在下载面板展示）
  List<String> get queuedBatchNames => [
    for (final b in _queue) b.playlist?.name ?? '自定义列表',
  ];

  int get done => _current?.done ?? _lastDone;
  int get total => _current?.total ?? _lastTotal;
  int get failed => _current?.failed ?? _lastFailed;
  int get skipped => _current?.skipped ?? _lastSkipped;
  String? get currentTitle => _current?.currentTitle;
  Song? get currentSong => _current?.currentSong;

  /// 当前歌单尚未开始的排队曲目（不含正在下载的这首）
  List<Song> get queueSongs {
    final batch = _current;
    if (batch == null) return const [];
    final start = (batch.done + 1).clamp(0, batch.songs.length);
    return batch.songs.sublist(start);
  }

  /// 加入一个下载批次。已有任务在跑时直接进入队列，不会拒绝。
  /// 传入 [playlist] 时同步登记为离线歌单（整单缓存后无网可听）。
  Future<void> start(
    List<Song> songs,
    String quality, {
    Playlist? playlist,
  }) async {
    if (songs.isEmpty) return;
    final batch = _DownloadBatch(
      songs: List.of(songs),
      quality: quality,
      playlist: playlist,
    );
    _queue.add(batch);
    if (playlist != null) {
      unawaited(_offline?.register(playlist, List.of(songs)));
    }
    notifyListeners();
    // 已有批次在执行时，新歌单只入队；由执行者的 drain 循环接手
    await _drain();
  }

  /// 串行消化队列，避免多个 start 并发启动导致重复执行
  Future<void> _drain() async {
    if (_draining) return;
    _draining = true;
    try {
      while (_queue.isNotEmpty) {
        final batch = _queue.removeAt(0);
        _current = batch;
        notifyListeners();
        await _runBatch(batch);
        _lastDone = batch.done;
        _lastTotal = batch.total;
        _lastFailed = batch.failed;
        _lastSkipped = batch.skipped;
        _current = null;
        notifyListeners();
      }
    } finally {
      _draining = false;
    }
  }

  Future<void> _runBatch(_DownloadBatch batch) async {
    try {
      for (final song in batch.songs) {
        if (batch.cancelRequested) break;
        batch.currentSong = song;
        batch.currentTitle = song.name;
        notifyListeners();

        if (_isUnusable(song) || _alreadyDownloaded(song)) {
          batch.skipped++;
          batch.done++;
          notifyListeners();
          continue;
        }

        // 其它下载任务（边听边下/手动）占用中则等待
        while (_downloads.isBusy && !batch.cancelRequested) {
          await Future<void>.delayed(const Duration(milliseconds: 300));
        }
        if (batch.cancelRequested) break;

        final variant = await _pickVariant(song, batch.quality);
        if (variant == null) {
          batch.failed++;
          batch.done++;
          notifyListeners();
          continue;
        }
        try {
          await _downloads.save(song, variant);
        } on FormatException {
          // 资源不可用/校验失败：重试无意义，直接计失败
          batch.failed++;
        } catch (_) {
          // 与其它下载任务撞车（StateError）：等空闲后重试一次
          if (batch.cancelRequested) break;
          while (_downloads.isBusy && !batch.cancelRequested) {
            await Future<void>.delayed(const Duration(milliseconds: 300));
          }
          if (batch.cancelRequested) break;
          try {
            await _downloads.save(song, variant);
          } catch (_) {
            batch.failed++;
          }
        }
        batch.done++;
        notifyListeners();
      }
    } finally {
      batch.currentTitle = null;
      batch.currentSong = null;
    }
  }

  /// 请求停止当前歌单；当前这首会下完，之后不再开始。
  /// 队列里其它歌单不受影响，会继续依次下载。
  void cancel() {
    final batch = _current;
    if (batch == null) return;
    batch.cancelRequested = true;
    notifyListeners();
  }

  /// 清空排队中的歌单（当前正在下载的这首仍按 [cancel] 处理）
  void cancelQueued() {
    if (_queue.isEmpty) return;
    _queue.clear();
    notifyListeners();
  }

  /// 本地歌曲或没有音频 hash 的在线歌曲无法下载
  bool _isUnusable(Song song) =>
      song.isLocal || song.hash == null || song.hash!.trim().isEmpty;

  /// 任一音质已下载过即跳过（同 hash 不重复占空间）
  bool _alreadyDownloaded(Song song) {
    final hash = song.hash?.toLowerCase();
    if (hash == null || hash.isEmpty) return false;
    return _downloads.tracks.any((track) => track.sourceHash == hash);
  }

  /// 按目标音质沿降级链匹配可用档位；匹配不到用最低档
  Future<DownloadVariant?> _pickVariant(Song song, String quality) async {
    List<DownloadVariant> variants;
    try {
      variants = await _downloads.variantsFor(song);
    } catch (_) {
      return null;
    }
    if (variants.isEmpty) return null;
    final chain = Quality.fallbackChain(quality);
    for (final level in chain) {
      for (final variant in variants) {
        if (variant.quality == level) return variant;
      }
    }
    // variants 按音质高→低排列，兜底取最低档（省空间）
    return variants.last;
  }
}
