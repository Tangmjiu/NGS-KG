import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter/services.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import '../models/local_song.dart';
import '../utils/logger.dart';

/// Reads audio metadata from Android MediaMetadataRetriever or legacy files.
class MetadataReader {
  static const channel = MethodChannel('com.mjiutang.ngskg/metadata');
  static final _cache = <String, AudioMetadata>{};

  static Future<AudioMetadata?> read(File file) => readSource(file.path);

  /// Reads either an Android content URI or a filesystem path.
  static Future<AudioMetadata?> readSource(String source) async {
    try {
      final result = await channel.invokeMapMethod<String, Object?>(
        'readMetadata',
        Uri.tryParse(source)?.scheme == 'content'
            ? {'uri': source}
            : {'path': source},
      );
      return result == null ? null : AudioMetadata.fromMap(result);
    } on MissingPluginException {
      return null;
    } on PlatformException catch (e, s) {
      Log.e('metadata_reader', 'metadata read failed', e, s);
      return null;
    }
  }

  /// Loads and caches embedded tags/art for the selected local track.
  static Future<AudioMetadata?> readDeferred(LocalSong song) async {
    final cached = _cache[song.filePath];
    if (cached != null) return cached;

    final isContentUri = Uri.tryParse(song.filePath)?.scheme == 'content';
    if (!isContentUri && !await File(song.filePath).exists()) return null;
    final metadata = await readSource(song.filePath);
    if (metadata == null) return null;

    final art = metadata.albumArt;
    final coverPath = art == null || art.isEmpty
        ? null
        : await cacheAlbumArt(song.filePath, art);
    final result = AudioMetadata(
      title: metadata.title,
      artist: metadata.artist,
      album: metadata.album,
      durationMs: metadata.durationMs,
      bitrate: metadata.bitrate,
      albumArt: art,
      lyrics: metadata.lyrics,
      albumCoverCachePath: coverPath,
    );
    _cache[song.filePath] = result;
    return result;
  }

  static Future<String?> cacheAlbumArt(String source, Uint8List art) async {
    try {
      final directory = await getTemporaryDirectory();
      final identity = sha256.convert(utf8.encode(source));
      final image = sha256.convert(art);
      final file = File(
        p.join(directory.path, 'album_art_${identity}_$image.jpg'),
      );
      if (!await file.exists()) await file.writeAsBytes(art);
      return file.path;
    } catch (e, s) {
      Log.e('metadata_reader', 'cover cache error', e, s);
      return null;
    }
  }

  static Future<String?> cachedCoverPath(String source) async {
    final cached = _cache[source]?.albumCoverCachePath;
    if (cached != null) return cached;
    try {
      final directory = await getTemporaryDirectory();
      final prefix = 'album_art_${sha256.convert(utf8.encode(source))}_';
      final matches = Directory(directory.path)
          .listSync()
          .whereType<File>()
          .where((file) => p.basename(file.path).startsWith(prefix));
      return matches.isEmpty ? null : matches.first.path;
    } catch (_) {
      return null;
    }
  }

  static void clearCache() => _cache.clear();
}

class AudioMetadata {
  final String? title;
  final String? artist;
  final String? album;
  final int durationMs;
  final int? bitrate;
  final Uint8List? albumArt;
  final String? lyrics;
  final String? albumCoverCachePath;

  const AudioMetadata({
    this.title,
    this.artist,
    this.album,
    this.durationMs = 0,
    this.bitrate,
    this.albumArt,
    this.lyrics,
    this.albumCoverCachePath,
  });

  factory AudioMetadata.fromMap(Map<String, Object?> map) {
    final art = map['albumArt'];
    return AudioMetadata(
      title: map['title'] as String?,
      artist: map['artist'] as String?,
      album: map['album'] as String?,
      durationMs: (map['duration'] as num?)?.toInt() ?? 0,
      bitrate: (map['bitrate'] as num?)?.toInt(),
      albumArt: art is Uint8List ? art : null,
      lyrics: map['lyrics'] as String?,
    );
  }
}
