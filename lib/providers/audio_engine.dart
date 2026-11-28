import 'dart:async';

import 'package:audio_session/audio_session.dart';
import 'package:flutter/foundation.dart';
import 'package:just_audio/just_audio.dart';

import '../constants/quality.dart';
import '../models/song.dart';
import '../services/api_exception.dart';
import '../services/audio_cache_service.dart';
import '../services/music_service.dart';
import '../utils/logger.dart';

class AudioEngine {
  final MusicService _musicService;
  final AudioPlayer _player;

  int _playRequestVersion = 0;
  DateTime? _lastUrlFetchTime;
  Future<void> _stopping = Future.value();
  bool _sourceLoaded = false;
  bool _hasActivePlayback = false;
  static const _urlStaleDuration = Duration(minutes: 10);
  int qualityLevel = 0;
  int crossfadeMs = 0;
  double _speed = 1.0;
  double get speed => _speed;

  final ValueNotifier<String?> resolvedQualityNotifier = ValueNotifier(null);
  List<QualityOption> _currentQualityOptions = [];
  List<QualityOption> _currentEffectOptions = [];
  final Map<String, PrivilegeInfo> _privilegeCache = {};

  late final StreamSubscription<Duration> _positionSub;
  late final StreamSubscription<Duration?> _durationSub;
  late final StreamSubscription<ProcessingState> _processingStateSub;
  late final StreamSubscription<bool> _playingSub;
  late final StreamSubscription<PlaybackEvent> _playbackSub;
  Timer? _fadeTimer;

  final ValueNotifier<Duration> position = ValueNotifier(Duration.zero);
  final ValueNotifier<Duration> duration = ValueNotifier(Duration.zero);
  final ValueNotifier<bool> isLoading = ValueNotifier(false);
  final ValueNotifier<bool> isPlaying = ValueNotifier(false);
  final ValueNotifier<String?> error = ValueNotifier(null);
  final ValueNotifier<bool> isCompleting = ValueNotifier(false);

  VoidCallback? onComplete;

  AudioEngine(this._musicService, {AudioPlayer? player})
    : _player = player ?? AudioPlayer() {
    unawaited(_initSession());
    _positionSub = _player.positionStream.listen((p) => position.value = p);
    _durationSub = _player.durationStream.listen((d) {
      if (d != null) duration.value = d;
    });
    _playingSub = _player.playingStream.listen((playing) {
      isPlaying.value = playing;
    });
    _processingStateSub = _player.processingStateStream.listen((state) {
      if (state == ProcessingState.completed && _hasActivePlayback) {
        if (!isCompleting.value) {
          isCompleting.value = true;
          onComplete?.call();
        }
      } else if (state == ProcessingState.ready && _sourceLoaded) {
        isCompleting.value = false;
      }
    });
    _playbackSub = _player.playbackEventStream.listen(
      (_) {},
      onError: (Object e) {
        // setUrl/setFilePath 的错误由当前候选处理。这里只处理播放期间的错误。
        if (_hasActivePlayback) _onPlayError(_playRequestVersion, e);
      },
    );
  }

  Future<void> _initSession() async {
    try {
      final session = await AudioSession.instance;
      await session.configure(
        const AudioSessionConfiguration(
          androidAudioFocusGainType: AndroidAudioFocusGainType.gain,
          androidWillPauseWhenDucked: true,
        ),
      );
    } catch (e) {
      Log.w('audio_engine', 'audio session init failed (${e.runtimeType})');
    }
  }

  int get currentVersion => _playRequestVersion;
  bool get hasLoadedSource => _sourceLoaded;
  String? get resolvedQuality => resolvedQualityNotifier.value;
  List<QualityOption> get currentQualityOptions =>
      List.unmodifiable(_currentQualityOptions);
  List<QualityOption> get currentEffectOptions =>
      List.unmodifiable(_currentEffectOptions);

  Future<PrivilegeInfo?> _getPrivilege(Song song, int version) async {
    final hash = song.hash;
    if (hash == null || hash.isEmpty || version != _playRequestVersion) {
      return null;
    }
    try {
      var info = _privilegeCache[hash];
      if (info == null) {
        final response = await _musicService.getPrivilegeLite(hash);
        if (version != _playRequestVersion) return null;
        info = PrivilegeInfo.fromJson(response);
        if (info.options.isNotEmpty || info.effectOptions.isNotEmpty) {
          _privilegeCache[hash] = info;
        }
      }
      _currentQualityOptions = info.options;
      _currentEffectOptions = info.effectOptions;
      return info;
    } on NeedLoginException {
      rethrow;
    } catch (e) {
      Log.w('audio_engine', 'privilege unavailable (${e.runtimeType})');
      return null;
    }
  }

  /// 等待音源可播，然后发出播放命令。just_audio 的 play Future 会等到
  /// 暂停、停止或播完，不能用它判断启动完成。
  Future<bool> play(
    Song song, {
    int? version,
    String effectKey = 'none',
    Duration? initialPosition,
  }) async {
    final request = version ?? _playRequestVersion;
    if (request != _playRequestVersion) return false;
    final timer = Stopwatch()..start();
    _sourceLoaded = false;
    final quality = Song.qualityKeys[qualityLevel % Song.qualityKeys.length];
    try {
      await _stopping;
      if (request != _playRequestVersion) return false;
      final path = song.filePath;
      if (path != null && path.isNotEmpty) {
        final scheme = Uri.tryParse(path)?.scheme;
        const uriSchemes = {'http', 'https', 'file', 'content'};
        if (uriSchemes.contains(scheme)) {
          await _player.setUrl(path, initialPosition: initialPosition);
        } else {
          await _player.setFilePath(path, initialPosition: initialPosition);
        }
        if (request != _playRequestVersion) return false;
        _sourceLoaded = true;
        _lastUrlFetchTime = null;
        resolvedQualityNotifier.value = song.qualities?.keys.firstOrNull;
      } else {
        final loaded = await _loadOnline(
          song,
          quality,
          effectKey,
          request,
          initialPosition: initialPosition,
        );
        if (!loaded || request != _playRequestVersion) return false;
      }
      _startPlayback(request, fadeIn: true);
      Log.i(
        'audio_engine',
        'source ready request=$request quality=${resolvedQuality ?? 'direct'} '
            'elapsedMs=${timer.elapsedMilliseconds}',
      );
      return true;
    } catch (e) {
      if (request != _playRequestVersion) return false;
      Log.w(
        'audio_engine',
        'startup failed request=$request (${e.runtimeType})',
      );
      error.value = switch (e) {
        NeedLoginException() => '播放需要重新登录',
        NoCopyrightException() => '该歌曲暂无播放版权',
        _ => '播放失败，请重试',
      };
      return false;
    } finally {
      if (request == _playRequestVersion) isLoading.value = false;
    }
  }

  Future<bool> _loadOnline(
    Song song,
    String quality,
    String effectKey,
    int version, {
    Duration? initialPosition,
  }) async {
    final tried = <(String, String?)>{};
    bool copyrightBlocked = false;

    Future<bool> attempt(
      String key,
      String? hash, {
      bool exactHash = false,
    }) async {
      if (version != _playRequestVersion || !tried.add((key, hash))) {
        return false;
      }
      // 只信任明确属于本档的旧缓存。歌曲通用 hash 上的旧缓存可能是另一档。
      if (exactHash && hash != null) {
        try {
          final cached = await AudioCacheService.instance.getCachedPath(hash);
          if (version != _playRequestVersion) return false;
          if (cached != null) {
            await _player.setFilePath(cached, initialPosition: initialPosition);
            if (version != _playRequestVersion) return false;
            _markLoaded(key, remote: false);
            Log.i(
              'audio_engine',
              'legacy cache hit request=$version quality=$key',
            );
            return true;
          }
        } catch (_) {
          if (version != _playRequestVersion) return false;
          Log.w('audio_engine', 'legacy cache unreadable request=$version');
        }
      }
      try {
        final songUrl = await _musicService.getSongUrl(
          song.id,
          hash: hash,
          quality: key,
        );
        if (version != _playRequestVersion) return false;
        if (songUrl.isVideo || songUrl.url.isEmpty) {
          Log.d('audio_engine', 'no audio request=$version quality=$key');
          return false;
        }
        // 仅由播放器获取流，不启动相同 CDN 地址的完整下载。
        await _player.setUrl(songUrl.url, initialPosition: initialPosition);
        if (version != _playRequestVersion) return false;
        _markLoaded(key, remote: true);
        return true;
      } on NeedLoginException {
        rethrow;
      } on NoCopyrightException {
        copyrightBlocked = true;
        return false;
      } catch (e) {
        if (version == _playRequestVersion) {
          Log.w(
            'audio_engine',
            'candidate failed request=$version quality=$key (${e.runtimeType})',
          );
        }
        return false;
      }
    }

    PrivilegeInfo? info = _privilegeCache[song.hash];
    if (effectKey != 'none') {
      info ??= await _getPrivilege(song, version);
      final effect = info?.effectOptions
          .where((o) => o.value == effectKey)
          .firstOrNull;
      if (effect != null &&
          await attempt(effect.value, effect.hash, exactHash: true)) {
        return true;
      }
    }
    if (version != _playRequestVersion) return false;
    final knownHashes = song.qualities ?? const <String, String>{};
    final cachedHashes = info?.toQualityHashMap();
    final base = song.hash;
    final baseHash = base != null && base.isNotEmpty ? base : null;
    final preferredHash =
        cachedHashes?[quality] ?? knownHashes[quality] ?? baseHash;
    if (await attempt(
      quality,
      preferredHash,
      exactHash: preferredHash != baseHash,
    )) {
      return true;
    }

    // 冷启动先请求首选音质。首选不可用时再加载特权信息，然后逐档降级。
    if (effectKey == 'none') info ??= await _getPrivilege(song, version);
    if (version != _playRequestVersion) return false;
    final variants = info?.toQualityHashMap();
    for (final key in Quality.fallbackChain(quality)) {
      if (version != _playRequestVersion) return false;
      final hash = variants?[key] ?? knownHashes[key] ?? baseHash;
      if (await attempt(key, hash, exactHash: hash != baseHash)) return true;
    }
    if (version != _playRequestVersion) return false;
    if (copyrightBlocked) throw const NoCopyrightException();
    throw StateError('no playable audio candidate');
  }

  void _markLoaded(String quality, {required bool remote}) {
    _sourceLoaded = true;
    _lastUrlFetchTime = remote ? DateTime.now() : null;
    resolvedQualityNotifier.value = quality;
  }

  void _startPlayback(int version, {bool fadeIn = false}) {
    if (version != _playRequestVersion || !_sourceLoaded) return;
    _hasActivePlayback = true;
    if (fadeIn && crossfadeMs > 0) _startFadeIn();
    unawaited(
      _player.play().catchError((Object e) => _onPlayError(version, e)),
    );
  }

  void _onPlayError(int version, Object e) {
    if (version != _playRequestVersion || !_hasActivePlayback) return;
    _hasActivePlayback = false;
    _sourceLoaded = false;
    isLoading.value = false;
    error.value = '播放出错，请重试';
    Log.w(
      'audio_engine',
      'playback failed request=$version (${e.runtimeType})',
    );
    unawaited(_player.pause().catchError((Object _) {}));
  }

  Future<void> resume(Song song, {String effectKey = 'none'}) async {
    final lastFetch = _lastUrlFetchTime;
    if (lastFetch != null &&
        DateTime.now().difference(lastFetch) > _urlStaleDuration) {
      final pos = position.value;
      resetForNewSong();
      // 刷新当前音源时沿用原播放档位，不重新探测网络或应用新设置。
      await play(song, effectKey: effectKey, initialPosition: pos);
    } else {
      _startPlayback(_playRequestVersion);
    }
  }

  Future<bool> switchQuality(
    Song song,
    String qualityKey, {
    Duration? currentPosition,
    String effectKey = 'none',
  }) async {
    if (song.filePath?.isNotEmpty == true || isLoading.value) return false;
    final version = ++_playRequestVersion;
    final wasPlaying = _player.playing;
    _hasActivePlayback = false;
    isLoading.value = true;
    try {
      await _player.pause();
      if (version != _playRequestVersion) return false;
      final loaded = await _loadOnline(
        song,
        qualityKey,
        effectKey,
        version,
        initialPosition: currentPosition ?? position.value,
      );
      if (version != _playRequestVersion || !loaded) return false;
      if (wasPlaying) _startPlayback(version);
      return true;
    } catch (e) {
      if (version == _playRequestVersion) {
        Log.w(
          'audio_engine',
          'quality switch failed request=$version (${e.runtimeType})',
        );
        if (e is NeedLoginException) error.value = '播放需要重新登录';
        if (wasPlaying) _startPlayback(version);
      }
      return false;
    } finally {
      if (version == _playRequestVersion) isLoading.value = false;
    }
  }

  void clearError() => error.value = null;

  void resetForNewSong({bool loading = true}) {
    _playRequestVersion++;
    _hasActivePlayback = false;
    _sourceLoaded = false;
    _lastUrlFetchTime = null;
    if (_fadeTimer?.isActive == true) {
      _fadeTimer?.cancel();
      setVolume(1.0);
    }
    _stopping = _player.stop().catchError((Object e) {
      Log.w('audio_engine', 'stop failed (${e.runtimeType})');
    });
    error.value = null;
    isLoading.value = loading;
    isCompleting.value = false;
    resolvedQualityNotifier.value = null;
    _currentQualityOptions = [];
    _currentEffectOptions = [];
  }

  Future<void> seek(Duration pos) => _player.seek(pos);

  Future<void> seekAndPlay(Duration pos) async {
    final version = _playRequestVersion;
    try {
      await _player.seek(pos);
      _startPlayback(version);
    } catch (e) {
      _onPlayError(version, e);
    }
  }

  Future<void> pause() => _player.pause();

  double get volume => _player.volume;

  void setVolume(double volume) {
    unawaited(_player.setVolume(volume).catchError((Object _) {}));
  }

  void setSpeed(double speed) {
    _speed = speed;
    unawaited(_player.setSpeed(speed).catchError((Object _) {}));
  }

  void _startFadeIn() {
    _fadeTimer?.cancel();
    final steps = (crossfadeMs / 50).round().clamp(5, 100);
    final interval = Duration(milliseconds: crossfadeMs ~/ steps);
    setVolume(0.0);
    _fadeTimer = Timer.periodic(interval, (timer) {
      setVolume((timer.tick / steps).clamp(0.0, 1.0));
      if (timer.tick >= steps) timer.cancel();
    });
  }

  void dispose() {
    _playRequestVersion++;
    _hasActivePlayback = false;
    _fadeTimer?.cancel();
    _positionSub.cancel();
    _durationSub.cancel();
    _processingStateSub.cancel();
    _playingSub.cancel();
    _playbackSub.cancel();
    position.dispose();
    duration.dispose();
    isLoading.dispose();
    isPlaying.dispose();
    error.dispose();
    isCompleting.dispose();
    resolvedQualityNotifier.dispose();
    unawaited(_player.dispose());
  }
}
