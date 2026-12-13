import 'dart:async';

import 'package:audio_session/audio_session.dart';
import 'package:flutter/foundation.dart';
import 'package:just_audio/just_audio.dart';

import '../constants/quality.dart';
import '../models/song.dart';
import '../services/api_client.dart';
import '../services/api_exception.dart';
import '../services/audio_cache_service.dart';
import '../services/music_service.dart';
import '../utils/logger.dart';

class AudioEngine {
  final MusicService _musicService;
  final AudioPlayer _player;

  int _playRequestVersion = 0;
  Future<void> _stopping = Future.value();
  bool _sourceLoaded = false;
  bool _hasActivePlayback = false;
  bool _pauseAfterLoading = false;
  bool _switchingQuality = false;
  String? _resolvedVariantHash;
  int qualityLevel = 0;
  int crossfadeMs = 0;
  double _speed = 1.0;
  double get speed => _speed;

  final ValueNotifier<String?> resolvedQualityNotifier = ValueNotifier(null);
  List<QualityOption> _currentQualityOptions = [];
  List<QualityOption> _currentEffectOptions = [];
  final Map<(String?, String), PrivilegeInfo> _privilegeCache = {};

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
  bool get isSwitchingQuality => _switchingQuality;
  Duration get currentPosition => _player.position;
  String? get resolvedQuality => resolvedQualityNotifier.value;
  String? get resolvedVariantHash => _resolvedVariantHash;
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
      final key = (ApiClient.userId, hash);
      var info = _privilegeCache[key];
      if (info == null) {
        final response = await _musicService.getPrivilegeLite(hash);
        if (version != _playRequestVersion) return null;
        info = PrivilegeInfo.fromJson(response);
        if (info.options.isNotEmpty || info.effectOptions.isNotEmpty) {
          _privilegeCache[key] = info;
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
    String? initialVariantHash,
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
        resolvedQualityNotifier.value = song.qualities?.keys.firstOrNull;
      } else {
        final loaded = await _loadOnline(
          song,
          quality,
          effectKey,
          request,
          initialPosition: initialPosition,
          initialVariantHash: initialVariantHash,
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
    String? initialVariantHash,
    bool exactQuality = false,
  }) async {
    final tried = <(String, String?)>{};
    final account = ApiClient.userId;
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
            _markLoaded(key, hash);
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
        Future<Uri> resolveUrl() async {
          if (ApiClient.userId != account) {
            throw StateError('账号已切换');
          }
          final songUrl = await _musicService.getSongUrl(
            song.id,
            hash: hash,
            quality: key,
          );
          if (songUrl.isVideo || songUrl.url.isEmpty) {
            throw StateError('no audio for $key');
          }
          return Uri.parse(songUrl.url);
        }

        final cache = await AudioCacheService.instance.openStream(
          userId: account,
          songKey: song.hash?.toLowerCase() ?? 'id:${song.id}',
          quality: key,
          variantHash: hash,
          resolveUrl: resolveUrl,
        );
        if (version != _playRequestVersion) return false;
        if (cache != null) {
          // 先确认缓存或远端链接可用，再替换当前音源。
          final source = await cache.prepare();
          if (version != _playRequestVersion) return false;
          await _player.setAudioSource(
            source,
            initialPosition: initialPosition,
          );
        } else {
          final uri = await resolveUrl();
          if (version != _playRequestVersion) return false;
          await _player.setUrl(
            uri.toString(),
            initialPosition: initialPosition,
          );
        }
        if (version != _playRequestVersion) return false;
        _markLoaded(key, hash);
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

    PrivilegeInfo? info = _privilegeCache[(account, song.hash ?? '')];
    if (exactQuality) info ??= await _getPrivilege(song, version);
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
    final variantHash = cachedHashes?[quality] ?? knownHashes[quality];
    if (exactQuality &&
        quality != '128' &&
        cachedHashes?.isNotEmpty == true &&
        variantHash == null) {
      throw StateError('unavailable quality: $quality');
    }
    final preferredHash = variantHash ?? baseHash;
    if (initialVariantHash != null &&
        await attempt(
          quality,
          initialVariantHash,
          exactHash: initialVariantHash != baseHash,
        )) {
      return true;
    }
    if (await attempt(
      quality,
      preferredHash,
      exactHash: preferredHash != baseHash,
    )) {
      return true;
    }

    // 冷启动先请求首选音质。首选不可用时再加载特权信息，然后逐档降级。
    if (exactQuality) {
      if (version != _playRequestVersion) return false;
      if (copyrightBlocked) throw const NoCopyrightException();
      throw StateError('unavailable quality: $quality');
    }
    if (effectKey == 'none') {
      info ??= await _getPrivilege(song, version);
    }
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

  void _markLoaded(String quality, String? hash) {
    _sourceLoaded = true;
    _resolvedVariantHash = hash;
    resolvedQualityNotifier.value = quality;
  }

  void _startPlayback(int version, {bool fadeIn = false}) {
    if (version != _playRequestVersion ||
        !_sourceLoaded ||
        _pauseAfterLoading) {
      return;
    }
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

  void resume() {
    _pauseAfterLoading = false;
    _startPlayback(_playRequestVersion);
  }

  Future<bool> switchQuality(
    Song song,
    String qualityKey, {
    Duration? currentPosition,
    String effectKey = 'none',
    bool exactQuality = true,
  }) async {
    if (song.filePath?.isNotEmpty == true || isLoading.value) return false;
    final oldSource = _player.audioSource;
    final oldQuality = resolvedQuality;
    final oldHash = _resolvedVariantHash;
    final version = ++_playRequestVersion;
    final wasPlaying = _player.playing;
    var switchPosition = currentPosition ?? _player.position;
    _hasActivePlayback = false;
    _switchingQuality = true;
    isLoading.value = true;
    try {
      await _player.pause();
      if (version != _playRequestVersion) return false;
      switchPosition = currentPosition ?? _player.position;
      final loaded = await _loadOnline(
        song,
        qualityKey,
        effectKey,
        version,
        initialPosition: switchPosition,
        exactQuality: exactQuality,
      );
      if (version != _playRequestVersion || !loaded) return false;
      if (wasPlaying) _startPlayback(version);
      return true;
    } catch (e) {
      if (version != _playRequestVersion) return false;
      Log.w(
        'audio_engine',
        'quality switch failed request=$version (${e.runtimeType})',
      );
      if (e is NeedLoginException) error.value = '播放需要重新登录';
      if (oldSource != null && oldSource != _player.audioSource) {
        try {
          await _player.setAudioSource(
            oldSource,
            initialPosition: switchPosition,
          );
          if (version != _playRequestVersion) return false;
          if (oldQuality != null) _markLoaded(oldQuality, oldHash);
        } catch (_) {
          if (version != _playRequestVersion) return false;
          _sourceLoaded = false;
          error.value = '播放出错，请重试';
        }
      }
      if (wasPlaying) _startPlayback(version);
      return false;
    } finally {
      if (version == _playRequestVersion) {
        _switchingQuality = false;
        isLoading.value = false;
      }
    }
  }

  void clearError() => error.value = null;

  void resetForNewSong({bool loading = true}) {
    _playRequestVersion++;
    _hasActivePlayback = false;
    _pauseAfterLoading = false;
    _sourceLoaded = false;
    _resolvedVariantHash = null;
    _switchingQuality = false;
    if (_fadeTimer?.isActive == true) {
      _fadeTimer?.cancel();
      setVolume(_targetVolume);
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

  Future<void> pause() async {
    _hasActivePlayback = false;
    _pauseAfterLoading = true;
    await _player.pause();
  }

  double get volume => _player.volume;

  /// 用户设定的目标音量（0.0–1.0）。淡入淡出结束后恢复到该值。
  double _targetVolume = 1.0;
  double get targetVolume => _targetVolume;

  /// 设置用户目标音量并立即应用
  void setVolume(double volume) {
    if (!volume.isFinite) return;
    _targetVolume = volume.clamp(0.0, 1.0);
    _applyVolume(_targetVolume);
  }

  /// 瞬时设置播放器音量（淡入淡出用，不改动用户目标音量）
  void _applyVolume(double volume) {
    unawaited(_player.setVolume(volume.clamp(0.0, 1.0)).catchError((Object _) {}));
  }

  void setSpeed(double speed) {
    if (!speed.isFinite || speed <= 0 || speed == _speed) return;
    _speed = speed;
    unawaited(
      _player.setSpeed(speed).catchError((Object e) {
        Log.w('audio_engine', 'set speed failed (${e.runtimeType})');
      }),
    );
  }

  void _startFadeIn() {
    _fadeTimer?.cancel();
    final steps = (crossfadeMs / 50).round().clamp(5, 100);
    final interval = Duration(milliseconds: crossfadeMs ~/ steps);
    _applyVolume(0.0);
    _fadeTimer = Timer.periodic(interval, (timer) {
      _applyVolume(timer.tick / steps * _targetVolume);
      if (timer.tick >= steps) {
        _applyVolume(_targetVolume);
        timer.cancel();
      }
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
