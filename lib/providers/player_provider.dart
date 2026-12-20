// Copyright (c) 2025-2026 mjiutang
// SPDX-License-Identifier: MIT

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:ui' show Color;
import 'package:flutter/foundation.dart';
import 'package:flutter/painting.dart' show HSLColor;
import 'package:flutter/widgets.dart' show AppLifecycleListener, WidgetsBinding;
import 'package:just_audio/just_audio.dart' show AudioPlayer;
import 'package:flutter_lyric/flutter_lyric.dart';
import 'package:flutter_lyric/core/lyric_model.dart';
import 'package:ym_lyric/model/krc_language_model.dart';
import 'package:ym_lyric/model/krc_lyric_line_model.dart';
import 'package:ym_lyric/utils/krc_lyric_util.dart';
import 'package:shared_preferences/shared_preferences.dart';
import '../utils/logger.dart';
import '../models/song.dart';
import '../utils/palette_extractor.dart';
import '../services/music_service.dart';
import '../services/network_type_service.dart';
import '../services/notification_service.dart';
import '../services/download_manager_service.dart';
import '../constants/quality.dart';
import 'mixins.dart';
import 'audio_engine.dart';
import 'playlist_queue.dart';
import 'audio_settings_provider.dart';
import 'liked_songs_provider.dart';

export 'playlist_queue.dart' show PlayMode;

/// 独立 FM 队列：进入 FM 前保存的普通队列快照
class FmQueueSnapshot {
  final List<Song> songs;
  final int index;
  final PlayMode playMode;

  const FmQueueSnapshot({
    required this.songs,
    required this.index,
    required this.playMode,
  });
}

class PlayerProvider extends ChangeNotifier
    with SleepTimerMixin, KeepScreenOnMixin {
  final MusicService _musicService;
  final AudioSettingsProvider? _audioSettings;
  final LikedSongsProvider? _likedSongs;
  final DownloadManagerService? _downloads;
  late final AudioEngine _engine;
  late final PlaylistQueue _queue;

  bool _isPlaying = false;
  bool _isLoading = false;
  bool _isPlayerScreenVisible = false;
  Duration _position = Duration.zero;
  Duration _duration = Duration.zero;
  String? _error;
  int _qualityLevel = 0;
  String? _resumeVariantHash;
  String _effectKey = 'none';

  // ─── Dynamic palette & lyric state ───
  ExtractedPalette? _palette;
  List<Color>? _cachedPaletteColors;
  final LyricController _lyricController = LyricController();
  Map<int, List<String>> _lyricLangMap = {};
  List<KrcLyricLineModel>? _krcLines;
  int _selectedLyricLang = 0;
  int _lyricRequestVersion = 0;
  int _playIntentVersion = 0;
  bool _disposed = false;
  bool _restoring = false;
  final bool _showTranslation = true;
  Color? _backgroundColor;

  // ─── 歌曲高潮标记 ───
  int? _climaxMs; // 毫秒，当前歌曲的高潮开始时间

  // ─── 私人 FM 隔离状态 ───
  VoidCallback? _fmDislikeCallback;

  /// FM 播放反馈回调 — 由 DiscoverProvider 传入，定期上报 hash/songid/playtime
  void Function(Song song, {int playtime})? _fmPlaybackUpdateCallback;

  /// 重入保护：防止 _onComplete / _loadMoreAndContinue 在极短歌曲时被多次调用
  bool _handlingComplete = false;

  /// 进入 FM 前保存的正常队列快照（exitFmMode 时恢复）
  FmQueueSnapshot? _fmSavedNormalSnapshot;

  int? get climaxMs => _climaxMs;

  // ─── 通知节流 ───
  int _lastNotifUpdateMs = 0;
  int _lastNotifLyricIdx = -1;

  // ─── 播放状态持久化（杀进程恢复） ───
  static const _keySavedSongId = 'playback_saved_song_id';
  static const _keySavedSongName = 'playback_saved_song_name';
  static const _keySavedSongHash = 'playback_saved_song_hash';
  static const _keySavedSongArtist = 'playback_saved_song_artist';
  static const _keySavedSongCover = 'playback_saved_song_cover';
  static const _keySavedSongAlbumId = 'playback_saved_song_album_id';
  static const _legacySavedSongMixId = 'playback_saved_song_mix_id';
  static const _networkTypeService = NetworkTypeService();
  static const _keySavedPosition = 'playback_saved_position_ms';
  static const _keySavedPlayMode = 'playback_saved_play_mode';
  static const _keySavedQuality = 'playback_saved_quality_level';
  static const _keySavedQueueJson = 'playback_saved_queue_json';
  static const _keySavedQueueIndex = 'playback_saved_queue_index';
  static const _keyPlaybackSnapshot = 'playback_snapshot_v2';
  static const _positionSaveInterval = Duration(seconds: 5);
  int _saveRevision = 0;
  Future<void> _saveChain = Future.value();
  final Stopwatch _positionSaveClock = Stopwatch()..start();
  late final AppLifecycleListener _lifecycle;

  late final VoidCallback _onPositionChanged;
  late final VoidCallback _onDurationChanged;
  late final VoidCallback _onLoadingChanged;
  late final VoidCallback _onErrorChanged;
  late final VoidCallback _onPlayingChanged;
  late final VoidCallback _onQueueChanged;

  Song? get currentSong => _queue.currentSong;
  List<Song> get playlist => _queue.playlist;
  int get currentIndex => _queue.currentIndex;
  PlayMode get playMode => _queue.playMode;
  int get qualityLevel => _qualityLevel;

  /// 当前播放速度（0.5x ~ 2.0x）
  double get currentSpeed => _engine.speed;

  /// 最终解析到的音质 key（如 'flac', '320'）
  /// 由 AudioEngine 在播放成功后设置
  String? get resolvedQuality => _engine.resolvedQuality;

  /// 当前歌曲的可用编码音质选项（来自 /privilege/lite）
  List<QualityOption> get qualityOptions => _engine.currentQualityOptions;

  /// 当前歌曲的可用音效选项（来自 /privilege/lite）
  List<QualityOption> get effectOptions => _engine.currentEffectOptions;

  /// 当前选中的音效 key（'none' 表示无效果）
  String get effectKey => _effectKey;

  /// 当前音效的显示标签
  String get effectLabel => Quality.effectLabel(_effectKey);

  /// 当前解析音质的显示标签
  String get resolvedQualityLabel {
    final q = _engine.resolvedQuality;
    if (q != null) return Song.qualityLabelMap[q] ?? q;
    return currentQualityLabel;
  }

  bool get isPlaying => _isPlaying;
  bool get isLoading => _isLoading;
  bool get isLoadingMore => _queue.isLoadingMore;
  bool get isPlayerScreenVisible => _isPlayerScreenVisible;
  bool get isFmMode => _queue.type == QueueType.fm;
  Duration get position => _position;
  Duration get duration => _duration;
  String? get error => _error;
  double get progress => _duration.inMilliseconds > 0
      ? _position.inMilliseconds / _duration.inMilliseconds
      : 0.0;

  // ─── Palette & lyric getters ───
  ExtractedPalette? get palette => _palette;

  /// The lyric controller driving the [LyricView] in PlayerScreen.
  LyricController get lyricController => _lyricController;

  /// Returns all available palette colours for the flowing light effect.
  /// Prefers the quantized [topColors] for richer variety, falls back to
  /// the hand-picked targets.
  ///
  /// Always stretches the lightness range to [0.12, 0.85] so the blobs
  /// have visibly deep darks and bright lights while keeping the original
  /// hue/saturation and the proportional spacing (natural gradation).
  List<Color> get paletteColors {
    final p = _palette;
    if (p == null) {
      _cachedPaletteColors = null;
      if (_backgroundColor != null) {
        return [
          _backgroundColor!,
          _backgroundColor!.withValues(alpha: 0.7),
          _backgroundColor!.withValues(alpha: 0.5),
        ];
      }
      return const [Color(0xFF121212), Color(0xFF1DB954), Color(0xFF2A2D28)];
    }

    if (_cachedPaletteColors != null) return _cachedPaletteColors!;

    List<Color> colors;
    if (p.topColors.isNotEmpty) {
      colors = [p.dominant, ...p.topColors];
    } else {
      colors = [
        p.dominant,
        if (p.vibrant != null) p.vibrant!,
        if (p.muted != null) p.muted!,
        if (p.darkMuted != null) p.darkMuted!,
        if (p.lightVibrant != null) p.lightVibrant!,
      ];
    }

    // Linearly remap each colour's lightness so the set spans [0.12, 0.85].
    final lightnesses = colors
        .map((c) => HSLColor.fromColor(c).lightness)
        .toList();
    final minL = lightnesses.reduce((a, b) => a < b ? a : b);
    final maxL = lightnesses.reduce((a, b) => a > b ? a : b);
    const targetMin = 0.12;
    const targetMax = 0.85;
    final span = maxL - minL;
    if (span > 0.001) {
      colors = colors.map((c) {
        final hsl = HSLColor.fromColor(c);
        final normalized = (hsl.lightness - minL) / span;
        return hsl
            .withLightness(targetMin + normalized * (targetMax - targetMin))
            .toColor();
      }).toList();
    }

    // ── Ensure at least 3 colors for the flow light effect ──
    // When an album cover has poor colour variety the extractor may return
    // 1-2 colours.  We synthesize additional variants so the blob layer
    // always has enough material for a visually interesting result.
    const int minFlowColors = 3;
    while (colors.length < minFlowColors) {
      final src = colors.isEmpty ? const Color(0xFF121212) : colors.last;
      final hsl = HSLColor.fromColor(src);
      // Alternate lighter/darker so each new colour is perceptibly different.
      final double delta =
          ((colors.length % 2) == 0 ? 0.18 : -0.18) * colors.length;
      colors.add(
        hsl.withLightness((hsl.lightness + delta).clamp(0.05, 0.95)).toColor(),
      );
    }

    _cachedPaletteColors = colors;
    return colors;
  }

  Color? get backgroundColor => _backgroundColor;

  Future<List<Song>> Function()? get playlistEndProvider =>
      _queue.playlistEndProvider;
  set playlistEndProvider(Future<List<Song>> Function()? v) {
    _queue.playlistEndProvider = v;
  }

  PlayerProvider(
    this._musicService, {
    this._audioSettings,
    this._likedSongs,
    this._downloads,
    @visibleForTesting AudioPlayer? audioPlayer,
  }) {
    _engine = AudioEngine(_musicService, player: audioPlayer);
    _queue = PlaylistQueue();
    _lifecycle = AppLifecycleListener(
      onHide: () {
        if (currentSong != null) unawaited(_savePlaybackState());
      },
      onResume: checkSleepTimer,
    );

    _onPositionChanged = () {
      checkSleepTimer();
      if (!_engine.hasLoadedSource || _engine.isLoading.value) return;
      _position = _engine.position.value;
      _lyricController.setProgress(_position);
      notifyListeners();
      // 通知更新策略：
      // - 歌词行切换时 → 即时更新（锁屏歌词不卡顿）
      // - 仅位置变化 → 每 10 秒节流（用于蓝牙 A2DP 进度同步）
      final now = DateTime.now().millisecondsSinceEpoch;
      final lyricIdx = _lyricController.activeIndexNotifiter.value;
      final lyricChanged = lyricIdx != _lastNotifLyricIdx;
      if (lyricChanged) {
        _lastNotifLyricIdx = lyricIdx;
        _lastNotifUpdateMs = now;
        _updateNotification();
      } else if (now - _lastNotifUpdateMs > 10000) {
        _lastNotifUpdateMs = now;
        _updateNotification();
      }
      if (_positionSaveClock.elapsed >= _positionSaveInterval) {
        unawaited(_savePlaybackState());
      }
    };
    _engine.position.addListener(_onPositionChanged);

    _onDurationChanged = () {
      _duration = _engine.duration.value;
      notifyListeners();
    };
    _engine.duration.addListener(_onDurationChanged);

    _onLoadingChanged = () {
      _isLoading = _engine.isLoading.value;
      notifyListeners();
    };
    _engine.isLoading.addListener(_onLoadingChanged);

    _onErrorChanged = () {
      _error = _engine.error.value;
      notifyListeners();
    };
    _engine.error.addListener(_onErrorChanged);

    _onPlayingChanged = () {
      _isPlaying = _engine.isPlaying.value;
      if (!_isPlaying && _engine.hasLoadedSource && !isLoading) {
        _position = _engine.currentPosition;
        unawaited(_savePlaybackState());
      }
      notifyListeners();
      _updateNotification();
    };
    _engine.isPlaying.addListener(_onPlayingChanged);

    _engine.onComplete = _onComplete;
    _onQueueChanged = () {
      notifyListeners();
      if (!_restoring) unawaited(_savePlaybackState());
    };
    _queue.addListener(_onQueueChanged);

    // 启动后恢复上次的播放状态和队列列表
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (_disposed) return;
      restorePlaybackState();
      restoreQueueNames();
    });
  }

  /// Clears the entire playlist.
  void clearPlaylist() {
    setPlaylist([]);
  }

  void clearError() {
    _engine.clearError();
  }

  void _updateNotification() {
    final song = _queue.currentSong;
    if (song == null) {
      NotificationService.instance.cancelMediaNotification();
      return;
    }
    // 当前歌词行（如果有）
    String? lyricLine;
    final cl = _lyricController.activeIndexNotifiter.value;
    final model = _lyricController.lyricNotifier.value;
    if (model != null && cl >= 0 && cl < model.lines.length) {
      final line = model.lines[cl].text;
      if (line.isNotEmpty) lyricLine = line;
    }
    NotificationService.instance.showMediaNotification(
      title: song.name,
      artist: song.artistDisplay,
      albumArtUrl: song.albumCoverUrl,
      lyricLine: lyricLine,
      isPlaying: _isPlaying,
      duration: _duration.inSeconds,
      position: _position.inSeconds,
      isBuffering: _engine.isLoading.value,
    );
    // 同步自定义按钮状态
    _notifyCustomButtons(song.id);
  }

  /// 同步收藏和播放模式状态到系统媒体控件
  void _notifyCustomButtons(int songId) {
    final liked = _likedSongs?.likedIds.contains(songId) ?? false;
    final modeLabel = switch (_queue.playMode) {
      PlayMode.sequential => 'sequential',
      PlayMode.shuffle => 'shuffle',
      PlayMode.repeatOne => 'repeatOne',
      PlayMode.radio => 'sequential',
    };
    NotificationService.instance.updateCustomButtons(
      liked: liked,
      playMode: modeLabel,
    );
  }

  @visibleForTesting
  static Map<String, dynamic> serializeSongForPlayback(Song song) => {
    'id': song.id,
    'name': song.name,
    'duration': song.duration,
    'hash': song.hash ?? '',
    'artist': song.artistDisplay,
    'cover': song.albumCoverUrl ?? '',
    'albumId': song.albumId,
    'filePath': song.filePath ?? '',
    'isLocal': song.isLocal,
    'lyrics': song.lyrics ?? '',
    'mixSongId': song.mixSongId,
    'qualities': song.qualities,
    'offlineKrcPath': song.offlineKrcPath ?? '',
  };

  @visibleForTesting
  static Song deserializeSongForPlayback(Map<String, dynamic> json) {
    final filePath = json['filePath'] as String? ?? '';
    return Song(
      id: (json['id'] as num).toInt(),
      name: json['name'] as String? ?? '',
      duration: (json['duration'] as num?)?.toInt() ?? 0,
      artists: (json['artist'] as String? ?? '').split(' / '),
      albumCoverUrl: (json['cover'] as String?)?.isNotEmpty == true
          ? json['cover'] as String
          : null,
      albumId: (json['albumId'] as num?)?.toInt() ?? 0,
      hash: (json['hash'] as String?)?.isNotEmpty == true
          ? json['hash'] as String
          : null,
      filePath: json['isLocal'] == true && filePath.isNotEmpty
          ? filePath
          : null,
      lyrics: (json['lyrics'] as String?)?.isNotEmpty == true
          ? json['lyrics'] as String
          : null,
      mixSongId: (json['mixSongId'] as num?)?.toInt(),
      qualities: _decodeQualities(json['qualities']),
      offlineKrcPath: (json['offlineKrcPath'] as String?)?.isNotEmpty == true
          ? json['offlineKrcPath'] as String
          : null,
    );
  }

  /// 将当前播放状态持久化到 SharedPreferences（杀进程后恢复用）。
  /// 保存完整队列（上限 200 首）、当前歌曲、进度、模式。
  Future<void> _savePlaybackState() {
    _positionSaveClock.reset();
    final revision = ++_saveRevision;
    _saveChain = _saveChain.then((_) async {
      try {
        final prefs = await SharedPreferences.getInstance();
        if (revision != _saveRevision) return;
        if (_queue.playlist.isEmpty) {
          await prefs.remove(_keyPlaybackSnapshot);
          await prefs.remove(_keySavedSongId);
          await prefs.remove(_keySavedQueueJson);
          return;
        }
        final index = _queue.currentIndex < 0 ? 0 : _queue.currentIndex;
        final start = (index - 50).clamp(0, index);
        final songs = _queue.playlist.skip(start).take(200);
        await prefs.setString(
          _keyPlaybackSnapshot,
          jsonEncode({
            'queue': songs.map(serializeSongForPlayback).toList(),
            'index': index - start,
            'positionMs': _position.inMilliseconds,
            'mode': _queue.playMode.name,
            'quality': Quality.levels.contains(resolvedQuality)
                ? Quality.levels.indexOf(resolvedQuality!)
                : _qualityLevel,
            'variantHash': _engine.resolvedVariantHash ?? _resumeVariantHash,
            'speed': _engine.speed,
          }),
        );
      } catch (e) {
        Log.w(
          'player_provider',
          'save playback state failed (${e.runtimeType})',
        );
      }
    });
    return _saveChain;
  }

  static Map<String, String>? _decodeQualities(Object? raw) {
    try {
      final Object? value = raw is String ? jsonDecode(raw) : raw;
      if (value is! Map) return null;
      return value.map<String, String>(
        (key, item) => MapEntry(key.toString(), item.toString()),
      );
    } catch (_) {
      return null;
    }
  }

  /// 从 SharedPreferences 恢复播放状态。
  /// 仅供初始化时调用，不自动播放 —— 只让 Mini Bar 显示上次的歌曲。
  Future<void> restorePlaybackState() async {
    final intent = _playIntentVersion;
    try {
      final prefs = await SharedPreferences.getInstance();
      // 音量独立于播放快照，启动即恢复
      final savedVolume = prefs.getDouble('playback_saved_volume');
      if (savedVolume != null && savedVolume >= 0 && savedVolume <= 1) {
        _engine.setVolume(savedVolume);
      }
      if (_disposed || intent != _playIntentVersion || currentSong != null) {
        return;
      }
      final snapshot = prefs.getString(_keyPlaybackSnapshot);
      if (snapshot != null) {
        final state = jsonDecode(snapshot) as Map<String, dynamic>;
        final songs = (state['queue'] as List<dynamic>)
            .whereType<Map<String, dynamic>>()
            .map(deserializeSongForPlayback)
            .toList();
        _restoreQueue(
          songs,
          index: state['index'] as int? ?? 0,
          positionMs: state['positionMs'] as int? ?? 0,
          mode: state['mode'] as String?,
          quality: state['quality'] as int? ?? 0,
          speed: (state['speed'] as num?)?.toDouble(),
          variantHash: state['variantHash'] as String?,
        );
        return;
      }

      final songId = prefs.getInt(_keySavedSongId);
      if (songId == null) return;
      final queueJson = prefs.getString(_keySavedQueueJson);
      final songs = queueJson == null || queueJson.isEmpty
          ? <Song>[]
          : (jsonDecode(queueJson) as List<dynamic>)
                .whereType<Map<String, dynamic>>()
                .map(deserializeSongForPlayback)
                .toList();
      if (songs.isEmpty) {
        // 兼容旧版只保存当前歌曲的格式。
        final path = prefs.getString('playback_saved_file_path');
        songs.add(
          deserializeSongForPlayback({
            'id': songId,
            'name': prefs.getString(_keySavedSongName),
            'artist': prefs.getString(_keySavedSongArtist),
            'hash': prefs.getString(_keySavedSongHash),
            'cover': prefs.getString(_keySavedSongCover),
            'albumId': prefs.getInt(_keySavedSongAlbumId),
            'mixSongId': prefs.getInt(_legacySavedSongMixId),
            'filePath': path,
            'isLocal': path?.isNotEmpty == true,
          }),
        );
      }
      _restoreQueue(
        songs,
        index: prefs.getInt(_keySavedQueueIndex) ?? 0,
        positionMs: prefs.getInt(_keySavedPosition) ?? 0,
        mode: prefs.getString(_keySavedPlayMode),
        quality: prefs.getInt(_keySavedQuality) ?? 0,
        speed: prefs.getDouble('playback_saved_speed'),
      );
    } catch (e) {
      Log.w(
        'player_provider',
        'playback state restore failed (${e.runtimeType})',
      );
    } finally {
      _restoring = false;
    }
  }

  void _restoreQueue(
    List<Song> songs, {
    required int index,
    required int positionMs,
    required String? mode,
    required int quality,
    required double? speed,
    String? variantHash,
  }) {
    if (songs.isEmpty) return;
    _restoring = true;
    _queue.setPlaylist(songs, startIndex: index.clamp(0, songs.length - 1));
    _qualityLevel = quality.clamp(0, Quality.levels.length - 1);
    _engine.qualityLevel = _qualityLevel;
    _resumeVariantHash = variantHash;
    _position = Duration(milliseconds: positionMs < 0 ? 0 : positionMs);
    final playMode = PlayMode.values
        .where((value) => value.name == mode)
        .firstOrNull;
    if (playMode != null) _queue.setPlayMode(playMode);
    final restored = currentSong;
    if (restored != null) {
      _duration = Duration(seconds: restored.duration);
      _prepareLyrics(restored);
      _lyricController.setProgress(_position);
    }
    if (speed != null && speed > 0) _engine.setSpeed(speed);
    notifyListeners();
  }

  void _onComplete() {
    if (!_engine.isCompleting.value || _handlingComplete) return;
    final song = _queue.currentSong;
    if (song == null) return;
    if (_queue.type == QueueType.fm) {
      _fmPlaybackUpdateCallback?.call(song, playtime: song.duration);
    }
    // 定时停止（酷狗式）：播完这首 / 播完播放列表，优先于循环与自动切歌
    if (sleepMode == SleepTimerMode.afterSong ||
        (sleepMode == SleepTimerMode.afterPlaylist && _queue.isAtEndOfList)) {
      _engine.pause();
      _isPlaying = false;
      cancelSleepTimer();
      notifyListeners();
      return;
    }
    if (_queue.playMode == PlayMode.repeatOne) {
      _engine.isCompleting.value = false;
      unawaited(_engine.seekAndPlay(Duration.zero));
      return;
    }
    playNext();
  }

  Future<void> _loadMoreAndContinue() async {
    if (_queue.isLoadingMore) return;
    final intent = _playIntentVersion;
    _handlingComplete = true;
    _queue.setLoadingMore(true);
    try {
      final moreSongs = await _queue.playlistEndProvider?.call() ?? [];
      if (_disposed || intent != _playIntentVersion) return;
      if (moreSongs.isNotEmpty) {
        _queue.append(moreSongs);
        unawaited(playIndex(_queue.currentIndex + 1));
      }
    } catch (e) {
      if (!_disposed && intent == _playIntentVersion) {
        Log.w('player_provider', 'load next songs failed (${e.runtimeType})');
      }
    } finally {
      if (!_disposed) {
        _queue.setLoadingMore(false);
        _handlingComplete = false;
      }
    }
  }

  static bool _isOfflineSong(Song song) {
    final path = song.filePath;
    if (path == null || path.isEmpty) return false;
    final scheme = Uri.tryParse(path)?.scheme;
    return scheme != 'http' && scheme != 'https';
  }

  Future<bool> _applyQualityFromSettings(Song song, int version) async {
    final settings = _audioSettings;
    if (settings == null) return true;
    if (song.filePath?.isNotEmpty != true) {
      final network = await _networkTypeService.getActiveNetworkType();
      if (version != _engine.currentVersion) return false;
      final quality = settings.getEffectiveQualityForNetwork(network);
      _qualityLevel = Quality.levels.indexOf(quality);
      _engine.qualityLevel = _qualityLevel;
      Log.d(
        'player_provider',
        'play request=$version network=${network.name} quality=$quality',
      );
    }
    return true;
  }

  Future<void> playIndex(int index) async {
    if (index < 0 || index >= _queue.playlist.length) return;
    if (index == _queue.currentIndex && _canResumeCurrentSong) {
      await togglePlayPause();
      return;
    }
    _queue.playIndex(index);
    final song = _queue.currentSong;
    if (song != null) await _startSong(song);
  }

  bool get _canResumeCurrentSong =>
      !_isPlaying &&
      !isLoading &&
      !_engine.isCompleting.value &&
      _position > Duration.zero;

  Future<void> _startSong(Song song, {Duration? initialPosition}) async {
    final intent = ++_playIntentVersion;
    // 缓存优先：有网也先播本地整文件，无缓存再走联网（省流量、秒开）
    final playSong = _downloads?.localResolve(song) ?? song;
    final variantHash = initialPosition == null
        ? null
        : _engine.resolvedVariantHash ?? _resumeVariantHash;
    final resolved = _engine.resolvedQuality;
    if (initialPosition != null && Quality.levels.contains(resolved)) {
      _qualityLevel = Quality.levels.indexOf(resolved!);
      _engine.qualityLevel = _qualityLevel;
    }
    _resumeVariantHash = variantHash;
    _engine.resetForNewSong();
    final version = _engine.currentVersion;
    _position = initialPosition ?? Duration.zero;
    _duration = Duration(seconds: song.duration);
    _climaxMs = null;
    _lastNotifLyricIdx = -1;
    _palette = null;
    _cachedPaletteColors = null;
    _backgroundColor = null;
    final lyricVersion = _prepareLyrics(playSong);
    _lyricController.setProgress(_position);
    unawaited(_savePlaybackState());
    notifyListeners();

    final settings = _audioSettings;
    _engine.crossfadeMs = settings != null && settings.crossfadeEnabled
        ? settings.crossfadeMs
        : 0;
    if ((initialPosition == null &&
            !await _applyQualityFromSettings(playSong, version)) ||
        !_isCurrentIntent(song, intent) ||
        version != _engine.currentVersion) {
      return;
    }
    final started = await _engine.play(
      playSong,
      version: version,
      effectKey: _effectKey,
      initialPosition: initialPosition,
      initialVariantHash: variantHash,
    );
    if (!_isCurrentIntent(song, intent) || version != _engine.currentVersion) {
      return;
    }
    if (started) {
      _resumeVariantHash = null;
      _position = _engine.currentPosition;
      _lyricController.setProgress(_position);
      unawaited(_savePlaybackState());
    }
    notifyListeners();
    _updateNotification();
    if (!started) return;
    unawaited(_extractPaletteFromCover(playSong, intent));
    if (!_isOfflineSong(song)) {
      // 本地缓存已带歌词/KRC 时不重复联网拉词
      final localLyricsReady =
          playSong.lyrics?.isNotEmpty == true ||
          playSong.offlineKrcPath?.isNotEmpty == true;
      if (!localLyricsReady) {
        unawaited(_fetchOnlineLyrics(song, lyricVersion));
      }
      unawaited(_fetchClimax(song, intent));
      final mixId = song.mixSongId;
      if (mixId != null &&
          mixId > 0 &&
          (_audioSettings?.uploadHistory ?? true)) {
        unawaited(_musicService.uploadMixPlayHistory(mixId.toString()));
      }
    }
    if (_queue.type == QueueType.fm) {
      _fmPlaybackUpdateCallback?.call(song, playtime: 0);
    }
  }

  bool _isCurrentIntent(Song song, int intent) =>
      !_disposed &&
      intent == _playIntentVersion &&
      identical(song, currentSong);

  bool _isCurrentLyric(Song song, int version) =>
      !_disposed &&
      version == _lyricRequestVersion &&
      identical(song, currentSong);

  int _prepareLyrics(Song song) {
    final version = ++_lyricRequestVersion;
    _lyricLangMap = {};
    _krcLines = null;
    _selectedLyricLang = 0;
    _lyricController.loadLyricModel(LyricModel(lines: []));
    final embedded = song.lyrics;
    if (embedded != null && embedded.isNotEmpty) _loadLyricText(embedded);
    final krcPath = song.offlineKrcPath;
    if (_isOfflineSong(song) && krcPath != null && krcPath.isNotEmpty) {
      unawaited(_loadOfflineKrc(song, krcPath, version));
    }
    return version;
  }

  static final _timedLyricPattern = RegExp(
    r'^\s*\[\d+:\d{2}(?:[.:]\d+)?\]',
    multiLine: true,
  );

  void _loadLyricText(String text) {
    if (_timedLyricPattern.hasMatch(text)) {
      _lyricController.loadLyric(text);
    } else {
      final lines = text
          .split(RegExp(r'[\r\n]+'))
          .map((line) => line.trim())
          .where((line) => line.isNotEmpty)
          .map((line) => LyricLine(start: Duration.zero, text: line))
          .toList();
      if (lines.isNotEmpty) {
        _lyricController.loadLyricModel(LyricModel(lines: lines));
      }
    }
  }

  Future<void> _loadOfflineKrc(Song song, String path, int version) async {
    try {
      final uri = Uri.tryParse(path);
      final file = uri?.isScheme('file') == true
          ? File.fromUri(uri!)
          : File(path);
      final bytes = await file.readAsBytes();
      if (!_isCurrentLyric(song, version)) return;
      if (_loadKrc(bytes)) notifyListeners();
    } catch (e) {
      if (_isCurrentLyric(song, version)) {
        Log.w('player_provider', 'offline KRC read failed (${e.runtimeType})');
      }
    }
  }

  Future<void> _fetchClimax(Song song, int intent) async {
    final hash = song.hash;
    if (hash == null || hash.isEmpty) return;
    try {
      final ms = await _musicService.getSongClimax(hash);
      if (!_isCurrentIntent(song, intent)) return;
      _climaxMs = ms;
      notifyListeners();
    } catch (e) {
      if (_isCurrentIntent(song, intent)) {
        Log.d('player_provider', 'climax unavailable (${e.runtimeType})');
      }
    }
  }

  Future<void> _fetchOnlineLyrics(Song song, int version) async {
    if (_isOfflineSong(song) || song.lyrics?.isNotEmpty == true) return;
    final hash = song.hash;
    if (hash == null || hash.isEmpty) return;
    try {
      final searchRes = await _musicService.searchLyricByHash(
        hash,
        keywords: song.name,
      );
      if (!_isCurrentLyric(song, version)) return;
      final data = searchRes['data'] as Map<String, dynamic>? ?? searchRes;
      final candidates = data['candidates'] as List<dynamic>? ?? [];
      if (candidates.isEmpty) return;
      final candidate = candidates.first as Map<String, dynamic>;
      final id = int.tryParse(candidate['id'].toString());
      final key = candidate['accesskey'] as String? ?? '';
      if (id == null || key.isEmpty) return;

      try {
        final bytes = await _musicService.fetchKrcContent(id, key);
        if (!_isCurrentLyric(song, version)) return;
        if (_loadKrc(bytes)) return;
      } catch (e) {
        if (!_isCurrentLyric(song, version)) return;
        Log.d('player_provider', 'online KRC unavailable (${e.runtimeType})');
      }
      final text = await _musicService.fetchLyricContent(id, key);
      if (!_isCurrentLyric(song, version) || text.isEmpty) return;
      _loadLyricText(text);
    } catch (e) {
      if (_isCurrentLyric(song, version)) {
        Log.w(
          'player_provider',
          'online lyrics unavailable (${e.runtimeType})',
        );
      }
    }
  }

  bool _loadKrc(Uint8List bytes) {
    if (bytes.isEmpty) return false;
    try {
      final model = KrcLyricUtil.parseLyrics(bytes);
      if (model.krcLyricList.isEmpty) return false;
      final languages = <int, List<String>>{};
      final language = model.lyricTag.language;
      if (language != null && language.isNotEmpty) {
        try {
          final json = jsonDecode(utf8.decode(base64Decode(language)));
          final parsed = KrcLanguage.fromJson(json);
          for (final content in parsed.content) {
            languages[content.language] = content.lyricContent
                .map((words) => words.join())
                .toList();
          }
        } catch (e) {
          Log.d(
            'player_provider',
            'KRC translation unavailable (${e.runtimeType})',
          );
        }
      }
      _lyricLangMap = languages;
      _krcLines = model.krcLyricList;
      _selectedLyricLang = languages.containsKey(0)
          ? 0
          : languages.keys.firstOrNull ?? 0;
      final translations = _buildTransMap(_selectedLyricLang);
      final lines = _buildLyricLines(model.krcLyricList, translations);
      if (lines.isEmpty) return false;
      _lyricController.loadLyricModel(LyricModel(lines: lines));
      return true;
    } catch (e) {
      Log.d('player_provider', 'KRC parse failed (${e.runtimeType})');
      return false;
    }
  }

  Map<int, String> _buildTransMap(int lang) {
    final map = <int, String>{};
    final lines = _lyricLangMap[lang];
    if (lines == null || _krcLines == null) return map;
    for (int i = 0; i < _krcLines!.length && i < lines.length; i++) {
      if (lines[i].isNotEmpty) {
        map[_krcLines![i].startTime] = lines[i];
      }
    }
    return map;
  }

  List<LyricLine> _buildLyricLines(
    List<KrcLyricLineModel> krcLines,
    Map<int, String> transMap,
  ) {
    final result = <LyricLine>[];
    for (final line in krcLines) {
      String text;
      try {
        text = line.getWordLine();
      } catch (_) {
        continue;
      }
      if (text.trim().isEmpty) continue;

      final words = <LyricWord>[];
      if (line.line != null) {
        final lineStart = line.startTime;
        for (final w in line.line!) {
          if (w.word == null || w.word!.isEmpty) continue;
          final ws = (w.startTime ?? 0) + lineStart;
          final we = ws + (w.duration ?? 0);
          words.add(
            LyricWord(
              text: w.word!,
              start: Duration(milliseconds: ws),
              end: Duration(milliseconds: we),
            ),
          );
        }
      }

      result.add(
        LyricLine(
          start: Duration(milliseconds: line.startTime),
          end: Duration(milliseconds: line.startTime + line.duration),
          text: text,
          words: words.isNotEmpty ? words : null,
          translation: _showTranslation ? transMap[line.startTime] : null,
        ),
      );
    }
    return result;
  }

  Future<void> playSong(Song song, {List<Song>? playlist}) async {
    final previous = currentSong;
    final resume =
        previous != null &&
        _queue.type != QueueType.fm &&
        _canResumeCurrentSong &&
        _isSameSong(previous, song);
    // 退出 FM 模式（恢复普通队列，下方 setPlaylist 会覆盖为新的播放列表）
    if (_queue.type == QueueType.fm) {
      exitFmMode();
    }
    _queue.playlistEndProvider = null;
    _engine.clearError();
    if (playlist != null) {
      final idx = playlist.indexWhere(
        (candidate) => _isSameSong(candidate, song),
      );
      _queue.setPlaylist(playlist, startIndex: idx < 0 ? 0 : idx);
      if (idx < 0 && playlist.isNotEmpty) {
        _queue.setPlaylist([song]);
      }
      if (_queue.playMode == PlayMode.shuffle) {
        _queue.setPlayMode(PlayMode.shuffle);
      }
    } else {
      _queue.setPlaylist([song]);
    }
    final selected = currentSong;
    if (selected == null) return;
    if (resume) {
      await togglePlayPause();
    } else {
      await _startSong(selected);
    }
  }

  static bool _isSameSong(Song candidate, Song song) {
    if (candidate.isLocal || song.isLocal) {
      return candidate.isLocal &&
          song.isLocal &&
          candidate.filePath == song.filePath;
    }
    if ((song.mixSongId ?? 0) > 0 && (candidate.mixSongId ?? 0) > 0) {
      return candidate.mixSongId == song.mixSongId;
    }
    final hash = song.hash;
    if (hash?.isNotEmpty == true) {
      return candidate.hash?.toLowerCase() == hash!.toLowerCase();
    }
    return candidate.id == song.id;
  }

  /// 启动私人 FM 播放列表（独立队列）
  ///
  /// 自动保存当前普通队列快照，切换到 FM 独立队列（QueueType.fm）。
  /// 退出 FM 模式后自动恢复普通队列。
  void startFmPlaylist(
    List<Song> songs, {
    required Future<List<Song>> Function() bufferProvider,
    VoidCallback? onDislike,
    void Function(Song song, {int playtime})? onPlaybackUpdate,
  }) {
    if (songs.isEmpty) return;
    // 进入 FM 模式前保存当前普通队列快照
    if (_queue.type != QueueType.fm) {
      _fmSavedNormalSnapshot = FmQueueSnapshot(
        songs: List.from(_queue.playlist),
        index: _queue.currentIndex,
        playMode: _queue.playMode,
      );
    }
    _queue.setType(QueueType.fm);
    _fmDislikeCallback = onDislike;
    _fmPlaybackUpdateCallback = onPlaybackUpdate;
    _queue.playlistEndProvider = null;
    _engine.clearError();
    _queue.setPlaylist(songs, startIndex: 0);
    _queue.setPlayMode(PlayMode.sequential);
    _queue.playlistEndProvider = bufferProvider;
    playIndex(0);
  }

  /// 退出 FM 模式，恢复之前保存的普通队列快照。
  ///
  /// 调用后队列类型恢复为 [QueueType.normal]。
  /// 如果 [exitFmMode] 后紧接着调用 [playSong] 等设置新播放列表的方法，
  /// 恢复的快照会被覆盖，这是预期行为。
  void exitFmMode() {
    if (_queue.type != QueueType.fm) return;
    debugPrint(
      '[FM] exitFmMode: restoring saved queue'
      ' (${_fmSavedNormalSnapshot?.songs.length ?? 0} songs)',
    );
    _queue.playlistEndProvider = null;
    _fmDislikeCallback = null;
    _fmPlaybackUpdateCallback = null;
    _queue.setType(QueueType.normal);
    if (_fmSavedNormalSnapshot != null) {
      _queue.setPlaylist(
        List.from(_fmSavedNormalSnapshot!.songs),
        startIndex: _fmSavedNormalSnapshot!.index,
      );
      _queue.setPlayMode(_fmSavedNormalSnapshot!.playMode);
    }
    _fmSavedNormalSnapshot = null;
    notifyListeners();
  }

  /// 将整张歌单/专辑追加到当前队列末尾。
  /// 不改变当前播放，新歌曲按顺序加到最后。
  void enqueuePlaylist(List<Song> songs) {
    if (songs.isEmpty) return;
    _queue.append(songs);
    notifyListeners();
  }

  void addToQueue(Song song) {
    _queue.append([song]);
    notifyListeners();
  }

  Future<void> togglePlayPause() async {
    final song = currentSong;
    if (song == null) return;
    final intent = _playIntentVersion;
    if (isLoading) {
      if (_engine.isSwitchingQuality) return;
      _playIntentVersion++;
      _engine.resetForNewSong(loading: false);
    } else if (_isPlaying && !_engine.isCompleting.value) {
      await _engine.pause();
      if (!_isCurrentIntent(song, intent)) return;
      _position = _engine.currentPosition;
      unawaited(_savePlaybackState());
    } else if (!_engine.hasLoadedSource || _engine.isCompleting.value) {
      final initial = _engine.isCompleting.value ? Duration.zero : _position;
      await _startSong(song, initialPosition: initial);
      return;
    } else {
      _engine.clearError();
      _engine.resume();
    }
    notifyListeners();
    _updateNotification();
  }

  void playNext() {
    if (_queue.playlist.isEmpty) return;
    final next = _queue.nextIndex();
    if (next != null) {
      playIndex(next);
    } else if (_queue.playlistEndProvider != null) {
      _loadMoreAndContinue();
    } else {
      playIndex((_queue.currentIndex + 1) % _queue.playlist.length);
    }
  }

  void playPrevious() {
    // FM 模式：上一曲变成「不喜欢 + 下一首」
    if (_queue.type == QueueType.fm) {
      _fmDislikeCallback?.call();
      playNext();
      return;
    }
    if (_queue.playlist.isEmpty) return;
    if (_position.inSeconds > 3) {
      seek(Duration.zero);
      return;
    }
    playIndex(_queue.previousIndex() ?? 0);
  }

  Future<void> seek(Duration pos) async {
    if (currentSong == null || isLoading) return;
    final intent = _playIntentVersion;
    if (_engine.hasLoadedSource) await _engine.seek(pos);
    if (_disposed || intent != _playIntentVersion || isLoading) return;
    _position = pos;
    _lyricController.setProgress(pos);
    notifyListeners();
    unawaited(_savePlaybackState());
  }

  void setPlaylist(List<Song> songs, {int startIndex = 0}) {
    _queue.setPlaylist(songs, startIndex: startIndex);
    _playIntentVersion++;
    _lyricRequestVersion++;
    _engine.resetForNewSong(loading: false);
    _resumeVariantHash = null;
    _position = Duration.zero;
    if (songs.isEmpty) {
      _duration = Duration.zero;
      _climaxMs = null;
      _palette = null;
      _cachedPaletteColors = null;
      _backgroundColor = null;
      _lyricController.loadLyricModel(LyricModel(lines: []));
      _isPlaying = false;
      _isLoading = false;
      _engine.isPlaying.value = false;
      _engine.isLoading.value = false;
    }
    notifyListeners();
  }

  void setPlayMode(PlayMode mode) {
    _queue.setPlayMode(mode);
  }

  void removeFromQueue(int index) {
    final wasCurrent = index == _queue.currentIndex;
    _queue.removeAt(index);
    if (!wasCurrent) return;
    if (_queue.playlist.isEmpty) {
      clearPlaylist();
    } else {
      _position = Duration.zero;
      playIndex(_queue.currentIndex);
    }
  }

  void moveInQueue(int from, int to) {
    _queue.move(from, to);
  }

  void playNextSong(Song song) {
    _queue.insertAt(_queue.currentIndex + 1, song);
  }

  // ─── 多队列管理 ───

  /// 队列名称 → 歌曲列表
  final Map<String, List<Song>> _savedQueues = {};
  static const _keySavedQueueNames = 'saved_queue_names';

  /// 所有已保存的队列名称列表
  List<String> get savedQueueNames => _savedQueues.keys.toList();

  /// 获取已保存队列的歌曲列表
  List<Song>? playlistOfSavedQueue(String name) => _savedQueues[name];

  /// 将当前播放队列保存为指定名称
  void saveQueueAs(String name) {
    _savedQueues[name] = List.from(_queue.playlist);
    notifyListeners();
    _persistQueueNames();
  }

  /// 加载已保存的队列替换当前播放列表
  void loadQueue(String name) {
    final songs = _savedQueues[name];
    if (songs == null) return;
    setPlaylist(List.from(songs), startIndex: 0);
  }

  /// 删除已保存的队列
  void deleteQueue(String name) {
    _savedQueues.remove(name);
    notifyListeners();
    _persistQueueNames();
  }

  /// 将当前队列追加到已保存队列末尾
  void appendToSavedQueue(String name) {
    _savedQueues[name]?.addAll(_queue.playlist);
    notifyListeners();
    _persistQueueNames();
  }

  /// 持久化队列名称列表（仅保存名称，歌曲数据在内存中）
  Future<void> _persistQueueNames() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(
        _keySavedQueueNames,
        jsonEncode(_savedQueues.keys.toList()),
      );
    } catch (_) {}
  }

  /// 从 SharedPreferences 恢复队列名称列表
  Future<void> restoreQueueNames() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final json = prefs.getString(_keySavedQueueNames);
      if (json != null && json.isNotEmpty) {
        final names = jsonDecode(json) as List<dynamic>;
        for (final name in names) {
          _savedQueues[name as String] = [];
        }
      }
    } catch (_) {}
  }

  void setPlayerScreenVisible(bool v) {
    _isPlayerScreenVisible = v;
    notifyListeners();
  }

  bool isCurrentQuality(String key) {
    final currentKey =
        resolvedQuality ??
        Quality.levels[_qualityLevel % Quality.levels.length];
    return currentKey == key;
  }

  Future<void> setQualityIndex(int index) async {
    _qualityLevel = index % Quality.levels.length;
    _engine.qualityLevel = _qualityLevel;
    if (_isPlaying) {
      await playIndex(_queue.currentIndex);
    } else {
      notifyListeners();
    }
  }

  /// 获取当前歌曲的实际可用音质 key 列表（来自 privilege）
  /// privilege 无数据时回退到全部 levels
  List<String> getAvailableQualities() {
    final opts = _engine.currentQualityOptions;
    if (opts.isNotEmpty) {
      return opts.map((o) => o.value).toList();
    }
    return List.unmodifiable(Quality.levels);
  }

  /// 检查某个音质 key 当前是否可用
  bool isQualityAvailable(String key) {
    final opts = _engine.currentQualityOptions;
    if (opts.isEmpty) return true; // 无 privilege 数据时全部可用
    return opts.any((o) => o.value == key);
  }

  /// 获取当前音质的显示标签（优先使用实际解析到的音质）
  String get currentQualityLabel {
    final resolved = _engine.resolvedQuality;
    if (resolved != null && Quality.labels.containsKey(resolved)) {
      return Quality.labels[resolved]!;
    }
    return Quality.label(Quality.levels[_qualityLevel % Quality.levels.length]);
  }

  /// 无缝切换音质（保持播放进度与播放/暂停状态）
  Future<bool> setQuality(String qualityKey) async {
    final song = _queue.currentSong;
    if (song == null || song.isLocal || isLoading) return false;

    final idx = Quality.levels.indexOf(qualityKey);
    if (idx < 0) return false;
    if (isCurrentQuality(qualityKey)) return true;

    final intent = _playIntentVersion;
    if (_engine.hasLoadedSource &&
        !await _engine.switchQuality(song, qualityKey)) {
      return false;
    }
    if (!_isCurrentIntent(song, intent)) return false;
    _qualityLevel = idx;
    _engine.qualityLevel = idx;
    _resumeVariantHash = null;
    _effectKey = 'none';
    if (_engine.hasLoadedSource) {
      _position = _engine.currentPosition;
      _lyricController.setProgress(_position);
    }
    notifyListeners();
    unawaited(_savePlaybackState());
    return true;
  }

  /// 设置音效（保持播放进度）
  Future<bool> setEffect(String effectKey) async {
    final normalized = Quality.normalizeEffect(effectKey);
    if (_effectKey == normalized) return true;
    _effectKey = normalized;
    notifyListeners();

    // 如果正在播放，用 engine 重新加载带效果/不带效果的 URL
    if (_isPlaying || _isPlayerScreenVisible) {
      final song = _queue.currentSong;
      if (song != null && song.hash != null && song.hash!.isNotEmpty) {
        await _engine.switchQuality(
          song,
          Quality.levels[_qualityLevel % Quality.levels.length],
          currentPosition: _position,
          effectKey: _effectKey,
          exactQuality: false,
        );
      }
    }
    return true;
  }

  /// 检查音效当前是否有 privilege 可用
  bool isEffectAvailable(String key) {
    if (key == 'none') return true;
    final opts = _engine.currentEffectOptions;
    if (opts.isEmpty) return false;
    return opts.any((o) => o.value == key);
  }

  // ──────────────────────────────────────────────────────────────
  //  Palette extraction
  // ──────────────────────────────────────────────────────────────

  /// Extracts a color palette from [song]'s cover using its
  /// [Song.coverImageProvider] (handles both network and local file:// URIs).
  Future<void> _extractPaletteFromCover(Song song, int intent) async {
    if (song.albumCoverUrl == null) return;
    try {
      _cachedPaletteColors = null;
      final provider = song.coverImageProvider;
      final palette = await PaletteExtractor.instance.extractFromProvider(
        provider,
        song.albumCoverUrl!,
      );
      if (!_isCurrentIntent(song, intent)) return;
      _palette = palette;
      _backgroundColor = palette.dominant;
      notifyListeners();
    } catch (_) {
      // Palette extraction is cosmetic — ignore failures.
    }
  }

  // ──────────────────────────────────────────────────────────────
  //  Lyric management
  // ──────────────────────────────────────────────────────────────

  /// Loads a [LyricModel] into the controller (replaces current lyrics).
  void loadLyricModel(LyricModel model) {
    _lyricController.loadLyricModel(model);
    notifyListeners();
    _updateNotification();
  }

  /// Clears all lyric state (called when switching to a song without lyrics).
  void clearLyrics() {
    _lyricController.loadLyricModel(LyricModel(lines: []));
    notifyListeners();
    _updateNotification();
  }

  @override
  void onSleepTimerExpired() {
    if (currentSong == null) return;
    // Invalidate a pending FM refill so it cannot start the next song.
    if (_queue.isLoadingMore && !isLoading) _playIntentVersion++;
    unawaited(
      _engine.pause().catchError((Object error) {
        Log.w(
          'player_provider',
          'sleep timer pause failed (${error.runtimeType})',
        );
      }),
    );
  }

  /// 当前设定音量（0.0–1.0）
  double get volume => _engine.targetVolume;

  void setVolume(double volume) {
    _engine.setVolume(volume);
    notifyListeners();
    unawaited(_persistVolume(_engine.targetVolume));
  }

  /// 音量独立持久化（不依赖播放快照，重启后即刻生效）
  Future<void> _persistVolume(double value) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setDouble('playback_saved_volume', value.clamp(0.0, 1.0));
    } catch (e) {
      Log.w('player_provider', 'save volume failed (${e.runtimeType})');
    }
  }

  void setSpeed(double speed) {
    _engine.setSpeed(speed);
    notifyListeners();
    unawaited(_savePlaybackState());
  }

  @override
  void dispose() {
    _disposed = true;
    _lifecycle.dispose();
    _engine.position.removeListener(_onPositionChanged);
    _engine.duration.removeListener(_onDurationChanged);
    _engine.isLoading.removeListener(_onLoadingChanged);
    _engine.error.removeListener(_onErrorChanged);
    _engine.isPlaying.removeListener(_onPlayingChanged);
    _queue.removeListener(_onQueueChanged);
    disposeSleepTimer();
    disposeKeepScreenOn();
    _engine.dispose();
    _queue.dispose();
    _lyricController.dispose();
    super.dispose();
  }
}
