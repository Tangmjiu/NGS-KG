// Copyright (c) 2025-2026 mjiutang
// SPDX-License-Identifier: MIT

import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ngskg_plus/providers/local_music_provider.dart';
import 'package:ngskg_plus/services/local_music_service.dart';
import 'package:ngskg_plus/services/metadata_reader.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MetadataReader.channel;

  late Directory temporaryDirectory;

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    temporaryDirectory = await Directory.systemTemp.createTemp(
      'local-metadata-',
    );
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
          const MethodChannel('plugins.flutter.io/path_provider'),
          (call) async => temporaryDirectory.path,
        );
  });

  tearDown(() async {
    await temporaryDirectory.delete(recursive: true);
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
          const MethodChannel('plugins.flutter.io/path_provider'),
          null,
        );
  });

  tearDown(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, null);
  });

  group('Android MediaStore scan', () {
    test('keeps URI playable and transfers tags, art path, lyrics to Song', () {
      final song = LocalMusicService.mapMediaStoreRecord(
        {
          'id': 12,
          'uri': 'content://media/external/audio/media/12',
          'displayName': 'fallback-title.mp3',
          'title': 'MediaStore title',
          'artist': 'MediaStore artist',
          'album': 'MediaStore album',
          'duration': 91_000,
          'size': 42,
        },
        metadata: AudioMetadata(
          title: 'Tagged title',
          artist: 'Tagged artist',
          album: 'Tagged album',
          durationMs: 123_000,
          bitrate: 320,
          albumArt: Uint8List.fromList([1, 2, 3]),
          lyrics: '[00:00.00]embedded lyric',
        ),
        coverPath: '/cache/cover.jpg',
      );

      expect(song, isNotNull);
      final local = song!;
      final queued = LocalMusicProvider.localSongToSong(local);
      expect(local.filePath, 'content://media/external/audio/media/12');
      expect(local.sourcePath, isNull);
      expect(local.title, 'Tagged title');
      expect(local.duration, 123);
      expect(queued.filePath, local.filePath);
      expect(queued.name, 'Tagged title');
      expect(queued.lyrics, '[00:00.00]embedded lyric');
      expect(queued.albumCoverUrl, Uri.file('/cache/cover.jpg').toString());
      expect(queued.isLocal, isTrue);
    });

    test(
      'writes embedded cover and carries it into the playback Song',
      () async {
        const uri = 'content://media/external/audio/media/41';
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(channel, (call) async {
              switch (call.method) {
                case 'scanMediaStore':
                  return [
                    {
                      'id': 41,
                      'uri': uri,
                      'displayName': 'art.flac',
                      'duration': 10_000,
                    },
                  ];
                case 'readMetadata':
                  return {
                    'albumArt': Uint8List.fromList([0x89, 0x50, 0x4e, 0x47]),
                  };
                case 'readCompanionLyrics':
                  return null;
                default:
                  return null;
              }
            });

        final local = await LocalMusicService().scanAndroid();
        expect(local, hasLength(1));
        final coverPath = local.single.albumCoverPath;
        expect(coverPath, isNotNull);
        expect(await File(coverPath!).readAsBytes(), [0x89, 0x50, 0x4e, 0x47]);
        final queued = LocalMusicProvider.localSongToSong(local.single);
        expect(queued.filePath, uri);
        expect(queued.albumCoverUrl, Uri.file(coverPath).toString());
      },
    );

    test(
      'uses companion LRC ahead of embedded lyric in the real scan path',
      () async {
        final invocations = <String>[];
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(channel, (call) async {
              invocations.add(call.method);
              switch (call.method) {
                case 'scanMediaStore':
                  return [
                    {
                      'id': 31,
                      'uri': 'content://media/external/audio/media/31',
                      'displayName': 'recording.mp3',
                      'title': 'Recording',
                      'duration': 70_000,
                      'size': 99,
                    },
                  ];
                case 'readMetadata':
                  return {'lyrics': '[00:01.00]embedded'};
                case 'readCompanionLyrics':
                  return '[ti:Recording]\n[00:00.00]sibling LRC';
                default:
                  return null;
              }
            });

        final local = await LocalMusicService().scanAndroid();
        expect(
          invocations,
          containsAll([
            'scanMediaStore',
            'readMetadata',
            'readCompanionLyrics',
          ]),
        );
        expect(local, hasLength(1));
        expect(local.single.lyrics, '[ti:Recording]\n[00:00.00]sibling LRC');
        final queued = LocalMusicProvider.localSongToSong(local.single);
        expect(queued.lyrics, local.single.lyrics);
        expect(queued.filePath, 'content://media/external/audio/media/31');
      },
    );

    test('maps a MediaStore row with no raw path or tags', () {
      final song = LocalMusicService.mapMediaStoreRecord({
        'id': 6,
        'uri': 'content://media/external/audio/media/6',
        'displayName': 'only-name.flac',
        'duration': 64_999,
      });

      expect(song, isNotNull);
      expect(song!.title, 'only-name');
      expect(song.sourcePath, isNull);
      expect(song.duration, 64);
      expect(song.codec, 'FLAC');
    });

    test('ignores unsupported extension and missing URI', () {
      expect(
        LocalMusicService.mapMediaStoreRecord({
          'uri': 'content://media/external/audio/media/1',
          'displayName': 'notes.txt',
        }),
        isNull,
      );
      expect(
        LocalMusicService.mapMediaStoreRecord({'displayName': 'audio.mp3'}),
        isNull,
      );
    });
  });
}
