// Copyright (c) 2025-2026 mjiutang
// SPDX-License-Identifier: MIT

import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter/services.dart' hide Uint8List;
import 'package:flutter_test/flutter_test.dart';
import 'package:just_audio/just_audio.dart';
import 'package:ngskg_plus/models/song.dart';
import 'package:ngskg_plus/providers/audio_engine.dart';
import 'package:ngskg_plus/providers/audio_settings_provider.dart';
import 'package:ngskg_plus/providers/player_provider.dart';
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

const _online = Song(id: 1, name: 'Online', artists: [], hash: 'song-hash');

class _FakeMusic implements MusicService {
  int privilegeRequests = 0;
  final qualities = <String?>[];
  Future<SongUrl> Function(int, String?)? urlFor;

  @override
  Future<Map<String, dynamic>> getPrivilegeLite(String hash) async {
    privilegeRequests++;
    return {};
  }

  @override
  Future<SongUrl> getSongUrl(
    int songId, {
    String? hash,
    String? quality,
  }) async {
    qualities.add(quality);
    final resolve = urlFor;
    if (resolve != null) return resolve(songId, quality);
    return SongUrl(id: songId, url: 'https://example.invalid/$songId.mp3');
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _FakePlayer implements AudioPlayer {
  final sources = <String>[];
  int playRequests = 0;
  final playFinished = Completer<void>();

  @override
  Stream<Duration> get positionStream => const Stream.empty();

  @override
  Stream<Duration?> get durationStream => const Stream.empty();

  @override
  Stream<bool> get playingStream => const Stream.empty();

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
    return const Duration(seconds: 42);
  }

  @override
  Future<void> play() {
    playRequests++;
    return playFinished.future;
  }

  @override
  Future<void> stop() async {}

  @override
  Future<void> dispose() async => playFinished.complete();

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}
