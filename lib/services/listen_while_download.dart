// Copyright (c) 2025-2026 mjiutang
// SPDX-License-Identifier: MIT
//
// 边听边下 — 播放在线歌曲时自动下载到本地（对齐酷狗官方同名功能）
//
// 行为约定：
//   - 静默执行：下载不打断播放，失败不弹窗不重试（本会话内跳过）
//   - 只下正在播的这首：快速切歌时，尚未开始的排队任务直接跳过，
//     已经开始的让 DownloadManagerService 下完，避免存储被扫过的歌塞满
//   - 任一音质已下载过即跳过（同一 hash 不重复占空间）
//   - 音质用「边听边下音质」独立设置（默认标准档），沿降级链兜底

import 'dart:async';

import '../constants/quality.dart';
import '../models/song.dart';
import '../providers/audio_settings_provider.dart';
import '../providers/player_provider.dart';
import 'download_manager_service.dart';

class ListenWhileDownloadService {
  ListenWhileDownloadService(
    this._player,
    this._downloads,
    this._settings,
  ) {
    _player.addListener(_onChanged);
    _settings.addListener(_onChanged);
    // 启动时若已在播放，补触发一次
    _onChanged();
  }

  final PlayerProvider _player;
  final DownloadManagerService _downloads;
  final AudioSettingsProvider _settings;

  /// 串行化下载任务（DownloadManagerService 同时只允许一个任务）
  Future<void> _chain = Future<void>.value();

  /// 最近一次已排队的曲目，防止同一首反复入队
  int? _lastQueuedId;

  /// 本会话内下载失败过的曲目，不重试
  final Set<int> _failed = <int>{};

  bool _disposed = false;

  void _onChanged() {
    if (_disposed || !_settings.listenWhileDownload) return;
    final song = _player.currentSong;
    if (song == null || song.isLocal) return;
    final hash = song.hash;
    if (hash == null || hash.trim().isEmpty) return;
    if (_lastQueuedId == song.id || _failed.contains(song.id)) return;
    _lastQueuedId = song.id;
    _chain = _chain.then((_) => _download(song));
  }

  Future<void> _download(Song song) async {
    if (_disposed || !_settings.listenWhileDownload) return;
    // 快速切歌：不再播的这首跳过（还没开始的不浪费流量）
    if (_player.currentSong?.id != song.id) return;
    try {
      await _downloads.load();
      if (_alreadyDownloaded(song)) return;
      final variants = await _downloads.variantsFor(song);
      if (variants.isEmpty) return;
      final variant = _pickVariant(variants);
      if (variant == null) return;
      // 下载前再确认开关没被关掉、歌还在播
      if (!_settings.listenWhileDownload || _disposed) return;
      // 其它下载任务（手动/整单/补附件）占用中则先等它结束，避免撞车
      if (!await _waitIdle(const Duration(seconds: 30))) return;
      // 等待期间可能已切歌
      if (_player.currentSong?.id != song.id) return;
      if (!_settings.listenWhileDownload || _disposed) return;
      await _downloads.save(song, variant);
    } on StateError {
      // 与其它下载任务撞车（并发抢占）：不算本曲失败，下次播放再试
    } catch (_) {
      // 静默失败：边听边下是增强功能，绝不打扰播放。
      // 标记失败，本会话内不重试（避免无版权/网络差时反复空转）。
      _failed.add(song.id);
    }
  }

  /// 等待下载管理器空闲；超时/已停用/开关关闭时返回 false
  Future<bool> _waitIdle(Duration timeout) async {
    final deadline = DateTime.now().add(timeout);
    while (_downloads.isBusy) {
      if (_disposed || !_settings.listenWhileDownload) return false;
      if (DateTime.now().isAfter(deadline)) return false;
      await Future<void>.delayed(const Duration(milliseconds: 300));
    }
    return !_disposed && _settings.listenWhileDownload;
  }

  /// 任一音质已下载过即视为已下载（同 hash 不重复占空间）
  bool _alreadyDownloaded(Song song) {
    final hash = song.hash?.toLowerCase();
    if (hash == null || hash.isEmpty) return false;
    return _downloads.tracks.any((track) => track.sourceHash == hash);
  }

  /// 优先匹配「边听边下音质」偏好，匹配不到沿降级链找，再不行用最低档
  DownloadVariant? _pickVariant(List<DownloadVariant> variants) {
    final chain = Quality.fallbackChain(_settings.listenWhileDownloadQuality);
    for (final quality in chain) {
      for (final variant in variants) {
        if (variant.quality == quality) return variant;
      }
    }
    // variants 按音质高→低排列，兜底取最低档（省空间）
    return variants.isEmpty ? null : variants.last;
  }

  void dispose() {
    _disposed = true;
    _player.removeListener(_onChanged);
    _settings.removeListener(_onChanged);
  }
}
