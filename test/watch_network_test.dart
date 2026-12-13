// Copyright (c) 2025-2026 mjiutang
// SPDX-License-Identifier: MIT

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/services.dart' hide Uint8List;
import 'package:flutter_test/flutter_test.dart';
import 'package:just_audio/just_audio.dart';
import 'package:ngskg_plus/models/song.dart';
import 'package:ngskg_plus/providers/audio_engine.dart';
import 'package:ngskg_plus/providers/audio_settings_provider.dart';
import 'package:ngskg_plus/providers/player_provider.dart';
import 'package:ngskg_plus/services/audio_cache_service.dart';
import 'package:ngskg_plus/services/music_service.dart';
import 'package:ngskg_plus/services/network_type_service.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('NetworkTypeService', () {
    test('parses active Android transport values', () {
      expect(
        NetworkTypeService.parsePlatformValue('wifi'),
        ActiveNetworkType.wifi,
      );
      expect(
        NetworkTypeService.parsePlatformValue('cellular'),
        ActiveNetworkType.cellular,
      );
      expect(
        NetworkTypeService.parsePlatformValue('offline'),
        ActiveNetworkType.offline,
      );
      expect(
        NetworkTypeService.parsePlatformValue('other'),
        ActiveNetworkType.other,
      );
      expect(
        NetworkTypeService.parsePlatformValue(null),
        ActiveNetworkType.unknown,
      );
      expect(
        NetworkTypeService.parsePlatformValue('unexpected'),
        ActiveNetworkType.unknown,
      );
    });

    test('makes one method-channel query and does not subscribe', () async {
      const channel = MethodChannel('com.mjiutang.ngskg/active_network');
      final calls = <MethodCall>[];
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(channel, (call) async {
        calls.add(call);
        return 'cellular';
      });
      addTearDown(() => messenger.setMockMethodCallHandler(channel, null));

      final result = await const NetworkTypeService().getActiveNetworkType();

      expect(result, ActiveNetworkType.cellular);
      expect(calls.map((call) => call.method), ['getActiveNetworkType']);
    });

    test(
      'unknown/native failure falls back to the conservative cellular cap',
      () async {
        SharedPreferences.setMockInitialValues({});
        final settings = AudioSettingsProvider();
        await settings.init();

        expect(
          settings.getEffectiveQualityForNetwork(ActiveNetworkType.wifi),
          'high',
        );
        for (final network in [
          ActiveNetworkType.cellular,
          ActiveNetworkType.offline,
          ActiveNetworkType.other,
          ActiveNetworkType.unknown,
        ]) {
          expect(settings.getEffectiveQualityForNetwork(network), '128');
        }

        await settings.setCellularQuality('flac');
        expect(
          settings.getEffectiveQualityForNetwork(ActiveNetworkType.unknown),
          'flac',
        );
        expect(
          settings.getEffectiveQualityForNetwork(ActiveNetworkType.offline),
          'flac',
        );
      },
    );
  });

  group('AudioEngine', () {
    late _FakePlayer player;
    late _FakeMusic music;
    late AudioEngine engine;

    setUp(() {
      player = _FakePlayer();
      music = _FakeMusic();
      engine = AudioEngine(music, player: player);
      addTearDown(engine.dispose);
    });

    test(
      'streams the preferred audio without waiting for the track to end',
      () async {
        engine.qualityLevel = 3;
        engine.resetForNewSong();
        final result = await engine
            .play(_online)
            .timeout(const Duration(seconds: 1));
        expect(result, isTrue);
        expect(music.qualities, ['high']);
        expect(music.privilegeRequests, 0);
        expect(player.sources, ['https://example.invalid/1.mp3']);
        expect(player.playRequests, 1);
        expect(player.playFinished.isCompleted, isFalse);
        expect(engine.isLoading.value, isFalse);
        expect(engine.resolvedQuality, 'high');
      },
    );

    test('ignores an old URL response after switching songs', () async {
      final old = Completer<SongUrl>();
      final requested = Completer<void>();
      music.urlFor = (id, quality) {
        if (id == 1) {
          requested.complete();
          return old.future;
        }
        return Future.value(
          const SongUrl(id: 2, url: 'https://example.invalid/2.mp3'),
        );
      };
      engine.resetForNewSong();
      final oldStart = engine.play(_online);
      await requested.future;
      engine.resetForNewSong();
      expect(
        await engine.play(const Song(id: 2, name: 'Next', artists: [])),
        isTrue,
      );
      old.complete(const SongUrl(id: 1, url: 'https://example.invalid/1.mp3'));
      expect(await oldStart, isFalse);
      expect(player.sources, ['https://example.invalid/2.mp3']);
      expect(player.playRequests, 1);
    });

    test('pause during loading keeps the resolved source paused', () async {
      final response = Completer<SongUrl>();
      final requested = Completer<void>();
      music.urlFor = (_, _) {
        requested.complete();
        return response.future;
      };
      engine.resetForNewSong();
      final playback = engine.play(_online);
      await requested.future;
      await engine.pause();
      response.complete(
        const SongUrl(id: 1, url: 'https://example.invalid/1.mp3'),
      );
      expect(await playback, isTrue);
      expect(player.playRequests, 0);
      engine.resume();
      expect(player.playRequests, 1);
    });

    test('plays local URIs directly and skips the online API', () async {
      for (final path in [
        'content://media/external/audio/media/3',
        'file:///music/offline.flac',
      ]) {
        engine.resetForNewSong();
        expect(
          await engine.play(
            Song(
              id: 3,
              name: 'Local',
              artists: const [],
              hash: 'original-hash',
              filePath: path,
              qualities: const {'flac': 'original-hash'},
            ),
          ),
          isTrue,
        );
      }
      expect(player.sources, [
        'content://media/external/audio/media/3',
        'file:///music/offline.flac',
      ]);
      expect(engine.resolvedQuality, 'flac');
      expect(music.qualities, isEmpty);
      expect(music.privilegeRequests, 0);
    });

    test('switches to the requested variant at the current position', () async {
      engine.resetForNewSong();
      expect(await engine.play(_online), isTrue);
      music.privilege = {
        'quality_vip': [
          {
            'qualities': [
              {'quality': 'flac', 'hash': 'flac-hash', 'exists': true},
              {'quality': '320', 'hash': 'hq-hash', 'exists': true},
              {'quality': 'high', 'hash': 'hires-hash', 'exists': true},
            ],
          },
        ],
      };
      player.reportPosition(const Duration(seconds: 12));
      expect(await engine.switchQuality(_online, 'flac'), isTrue);
      expect(engine.resolvedQuality, 'flac');
      expect(player.initialPositions.last, const Duration(seconds: 12));
      expect(player.playing, isTrue);

      await engine.pause();
      expect(await engine.switchQuality(_online, '320'), isTrue);
      expect(player.initialPositions.last, const Duration(seconds: 12));
      expect(player.playing, isFalse);

      music.urlFor = (id, quality) async => SongUrl(id: id, url: '');
      expect(await engine.switchQuality(_online, 'high'), isFalse);
      expect(engine.resolvedQuality, '320');
      expect(player.position, const Duration(seconds: 12));
      expect(music.qualities, ['128', 'flac', '320', 'high']);
      expect(music.hashes, ['song-hash', 'flac-hash', 'hq-hash', 'hires-hash']);
    });

    test(
      'tries the preferred streaming tier before privilege fallback',
      () async {
        engine.qualityLevel = 3;
        music.urlFor = (id, quality) async {
          if (quality == 'high') {
            return SongUrl(id: id, url: '', type: 'mp3');
          }
          return SongUrl(id: id, url: 'https://example.invalid/$quality.mp3');
        };
        engine.resetForNewSong();
        expect(await engine.play(_online), isTrue);
        expect(music.qualities, ['high', 'flac']);
        expect(music.privilegeRequests, 1);
        expect(player.sources, ['https://example.invalid/flac.mp3']);
        expect(engine.resolvedQuality, 'flac');
      },
    );
  });

  testWidgets('暂停与重启后保留进度和倍速，继续播放复用已加载音源', (tester) async {
    final messenger = tester.binding.defaultBinaryMessenger;
    const wakelock =
        'dev.flutter.pigeon.wakelock_plus_platform_interface.WakelockPlusApi.toggle';
    messenger.setMockMessageHandler(
      wakelock,
      (_) async => const StandardMessageCodec().encodeMessage([null]),
    );
    addTearDown(() => messenger.setMockMessageHandler(wakelock, null));
    SharedPreferences.setMockInitialValues({});
    const track = Song(
      id: 44,
      name: 'Local',
      artists: [],
      duration: 42,
      filePath: 'file:///music/local.mp3',
    );
    const position = Duration(seconds: 17);
    final first = _FakePlayer();
    final provider = PlayerProvider(_FakeMusic(), audioPlayer: first);
    await tester.pump();
    await provider.playSong(track);
    await tester.pump();
    first.reportPosition(position);
    await tester.pump();
    provider.setSpeed(1.25);
    await provider.togglePlayPause();
    await tester.pump();
    expect(provider.position, position);
    await provider.togglePlayPause();
    expect(first.sources, ['file:///music/local.mp3']);
    provider.dispose();

    final second = _FakePlayer();
    final restored = PlayerProvider(_FakeMusic(), audioPlayer: second);
    addTearDown(restored.dispose);
    await restored.restorePlaybackState();
    expect(restored.currentSong?.id, track.id);
    expect(restored.position, position);
    expect(restored.currentSpeed, 1.25);
    expect(second.sources, isEmpty);
    await restored.playSong(track);
    expect(second.initialPositions, [position]);
    expect(restored.position, position);

    restored.setSleepTimer(const Duration(seconds: 2));
    await tester.pump(const Duration(seconds: 1));
    expect(restored.isPlaying, isTrue);
    await tester.pump(const Duration(seconds: 1));
    expect(restored.sleepTimerRemaining, isNull);
    expect(restored.isPlaying, isFalse);
    await restored.togglePlayPause();
    expect(restored.isPlaying, isTrue);
    expect(second.sources, ['file:///music/local.mp3']);
  });

  test('播放缓存跨音源复用，缺口从已缓存字节之后请求', () async {
    final directory = await Directory.systemTemp.createTemp('watch-audio-');
    final data = List<int>.generate(256, (i) => i);
    final requests = <String?>[];
    var resolutions = 0;
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(() async {
      await server.close(force: true);
      await directory.delete(recursive: true);
    });
    server.listen((request) async {
      final range = request.headers.value(HttpHeaders.rangeHeader);
      requests.add(range);
      if (request.uri.path == '/expired.mp3') {
        request.response.statusCode = HttpStatus.forbidden;
        await request.response.close();
        return;
      }
      final parts = range!.substring(6).split('-');
      final start = int.parse(parts[0]);
      final end = int.parse(parts[1]);
      request.response
        ..statusCode = HttpStatus.partialContent
        ..headers.set(HttpHeaders.contentRangeHeader, 'bytes $start-$end/256')
        ..headers.contentType = ContentType('audio', 'mpeg')
        ..contentLength = end - start + 1
        ..add(data.sublist(start, end + 1));
      await request.response.close();
    });
    const channel = MethodChannel('plugins.flutter.io/path_provider');
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(channel, (_) async => directory.path);
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));

    Future<CachedAudioSource> open({bool offline = false}) async {
      final source = await AudioCacheService.instance.openStream(
        userId: null,
        songKey: 'track',
        quality: '128',
        variantHash: 'variant',
        resolveUrl: () async {
          if (offline) throw StateError('不应访问远端');
          final file = ++resolutions == 2 ? 'expired.mp3' : 'track.mp3';
          return Uri.parse('http://127.0.0.1:${server.port}/$file');
        },
      );
      return source!;
    }

    Future<List<int>> read(CachedAudioSource source, int start, int end) async {
      return HttpOverrides.runWithHttpOverrides(() async {
        final response = await source.request(start, end);
        return response.stream.expand((chunk) => chunk).toList();
      }, _LocalHttpOverrides());
    }

    final first = await open();
    expect(await read(first, 0, 100), data.sublist(0, 100));
    final resumed = await open();
    expect(await read(resumed, 70, 200), data.sublist(70, 200));
    expect(await read(resumed, 200, 256), data.sublist(200));
    final offline = await open(offline: true);
    expect(await offline.prepare(), isA<UriAudioSource>());
    expect(await read(offline, 150, 256), data.sublist(150));
    expect(requests, [
      'bytes=0-99',
      'bytes=100-199',
      'bytes=100-199',
      'bytes=200-255',
    ]);
    expect(resolutions, 3);
  });

  test(
    'restores mix ID and offline lyrics without serializing cover bytes',
    () {
      final song = Song(
        id: 4,
        mixSongId: 123,
        name: 'Offline',
        artists: const ['Artist'],
        duration: 42,
        filePath: '/music/offline.flac',
        lyrics: '[00:01.00]Local lyrics',
        offlineKrcPath: '/music/lyrics.krc',
        qualities: const {'flac': 'audio-hash'},
        coverData: Uint8List(2048),
      );
      final encoded = jsonEncode(PlayerProvider.serializeSongForPlayback(song));
      final decoded = PlayerProvider.deserializeSongForPlayback(
        jsonDecode(encoded) as Map<String, dynamic>,
      );
      expect(decoded.mixSongId, song.mixSongId);
      expect(decoded.lyrics, song.lyrics);
      expect(decoded.offlineKrcPath, song.offlineKrcPath);
      expect(decoded.filePath, song.filePath);
      expect(decoded.qualities, song.qualities);
      expect(decoded.duration, song.duration);
      expect(decoded.coverData, isNull);
      expect(encoded.length, lessThan(500));
    },
  );
}

class _LocalHttpOverrides extends HttpOverrides {}

const _online = Song(id: 1, name: 'Online', artists: [], hash: 'song-hash');

class _FakeMusic implements MusicService {
  int privilegeRequests = 0;
  final qualities = <String?>[];
  final hashes = <String?>[];
  Map<String, dynamic> privilege = {};
  Future<SongUrl> Function(int, String?)? urlFor;

  @override
  Future<Map<String, dynamic>> getPrivilegeLite(String hash) async {
    privilegeRequests++;
    return privilege;
  }

  @override
  Future<SongUrl> getSongUrl(
    int songId, {
    String? hash,
    String? quality,
  }) async {
    qualities.add(quality);
    hashes.add(hash);
    final resolve = urlFor;
    if (resolve != null) return resolve(songId, quality);
    return SongUrl(id: songId, url: 'https://example.invalid/$songId.mp3');
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _FakePlayer implements AudioPlayer {
  final sources = <String>[];
  final initialPositions = <Duration?>[];
  final positions = StreamController<Duration>.broadcast(sync: true);
  final playStates = StreamController<bool>.broadcast(sync: true);
  int playRequests = 0;
  final playFinished = Completer<void>();

  @override
  Duration position = Duration.zero;
  @override
  AudioSource? audioSource;
  @override
  bool playing = false;
  @override
  Stream<Duration> get positionStream => positions.stream;

  void reportPosition(Duration value) {
    position = value;
    positions.add(value);
  }

  @override
  Stream<Duration?> get durationStream => const Stream.empty();

  @override
  Stream<bool> get playingStream => playStates.stream;

  @override
  Stream<ProcessingState> get processingStateStream => const Stream.empty();

  @override
  Stream<PlaybackEvent> get playbackEventStream => const Stream.empty();

  @override
  Future<Duration?> setUrl(
    String url, {
    Map<String, String>? headers,
    Duration? initialPosition,
    bool preload = true,
    dynamic tag,
  }) async {
    sources.add(url);
    audioSource = AudioSource.uri(Uri.parse(url));
    initialPositions.add(initialPosition);
    reportPosition(initialPosition ?? Duration.zero);
    return const Duration(seconds: 42);
  }

  @override
  Future<void> play() {
    playRequests++;
    playing = true;
    playStates.add(true);
    return playFinished.future;
  }

  @override
  Future<void> pause() async {
    if (!playing) return;
    playing = false;
    playStates.add(false);
  }

  @override
  Future<void> stop() async {
    await pause();
    reportPosition(Duration.zero);
  }

  @override
  Future<void> setSpeed(double speed) async {}

  @override
  Future<void> dispose() async {
    playFinished.complete();
    await positions.close();
    await playStates.close();
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}
