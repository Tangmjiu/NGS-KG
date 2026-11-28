import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import '../utils/logger.dart';
import '../models/local_song.dart';
import 'metadata_reader.dart';

class LocalMusicService {
  static const _audioExtensions = [
    '.mp3',
    '.flac',
    '.wav',
    '.aac',
    '.ogg',
    '.wma',
    '.m4a',
    '.opus',
    '.ape',
    '.dsd',
    '.dff',
    '.aiff',
    '.alac',
    '.mka',
    '.tta',
    '.amr',
  ];
  static const _persistedDirsKey = 'local_music_folders';

  // ─── Public API ─────────────────────────────────────────────

  Future<List<LocalSong>> scanMusic() async {
    if (Platform.isAndroid) {
      return scanAndroid();
    }
    return _scanLegacy();
  }

  Future<List<String>> getPersistedDirs() async {
    final prefs = await SharedPreferences.getInstance();
    return prefs.getStringList(_persistedDirsKey) ?? [];
  }

  Future<void> addSearchDir(String path) async {
    final prefs = await SharedPreferences.getInstance();
    final dirs = prefs.getStringList(_persistedDirsKey) ?? [];
    if (!dirs.contains(path)) {
      dirs.add(path);
      await prefs.setStringList(_persistedDirsKey, dirs);
    }
  }

  Future<void> removeSearchDir(String path) async {
    final prefs = await SharedPreferences.getInstance();
    final dirs = prefs.getStringList(_persistedDirsKey) ?? [];
    dirs.remove(path);
    await prefs.setStringList(_persistedDirsKey, dirs);
  }

  // ─── Android: MediaStore ─────────────────────────────────────

  static const _androidChannel = MetadataReader.channel;

  @visibleForTesting
  Future<List<LocalSong>> scanAndroid() async {
    final raw = await _androidChannel.invokeListMethod<Map<dynamic, dynamic>>(
      'scanMediaStore',
    );
    if (raw == null) return [];

    // 自定义目录可填写目录本身或 MediaStore 的 content URI；不会用
    // DATA 列作为实际播放位置（Android 10+ 受限存储上可能为空）。
    final customDirs = (await getPersistedDirs()).map((dir) {
      if (Uri.tryParse(dir)?.scheme == 'content') return dir.toLowerCase();
      return p.normalize(dir).toLowerCase();
    }).toList();

    final songs = List<LocalSong?>.filled(raw.length, null);
    var nextIndex = 0;
    Future<void> scanWorker() async {
      while (true) {
        final index = nextIndex++;
        if (index >= raw.length) return;
        final record = Map<String, dynamic>.from(raw[index]);
        final uri = record['uri'] as String?;
        final displayName = record['displayName'] as String?;
        if (uri == null || displayName == null || displayName.isEmpty) continue;
        final sourcePath = record['sourcePath'] as String?;
        final relativePath = record['relativePath'] as String?;
        if (customDirs.isNotEmpty &&
            !_matchesCustomDir(
              uri: uri,
              sourcePath: sourcePath,
              relativePath: relativePath,
              directories: customDirs,
            )) {
          continue;
        }

        final ext = p.extension(displayName).toLowerCase();
        if (!_audioExtensions.contains(ext)) continue;
        final meta = await _readAndroidMetadata(uri, sourcePath);
        String? coverPath;
        final embeddedCover = meta?.albumArt;
        if (embeddedCover != null && embeddedCover.isNotEmpty) {
          coverPath = await MetadataReader.cacheAlbumArt(uri, embeddedCover);
        }
        if (coverPath == null && sourcePath != null && sourcePath.isNotEmpty) {
          coverPath = await _findFolderCover(sourcePath);
          coverPath ??= await _findCachedCover(sourcePath);
        }
        final lyrics = await _readAndroidCompanionLyrics(
          sourcePath: sourcePath,
          displayName: displayName,
          relativePath: relativePath,
        );
        songs[index] = mapMediaStoreRecord(
          record,
          metadata: meta,
          companionLyrics: lyrics,
          coverPath: coverPath,
        );
      }
    }

    // Keep MediaStore sort order while allowing a few retrievers to run at once.
    await Future.wait(List.generate(4, (_) => scanWorker()));
    return songs.whereType<LocalSong>().toList();
  }

  /// Maps a native MediaStore row plus the metadata already read for it into
  /// the exact model used by the list and playback queue.
  @visibleForTesting
  static LocalSong? mapMediaStoreRecord(
    Map<String, dynamic> record, {
    AudioMetadata? metadata,
    String? companionLyrics,
    String? coverPath,
  }) {
    final uri = record['uri'] as String?;
    final displayName = record['displayName'] as String?;
    if (uri == null || displayName == null || displayName.isEmpty) return null;
    final extension = p.extension(displayName).toLowerCase();
    if (!_audioExtensions.contains(extension)) return null;

    final codec = _detectCodec(extension);
    final durationMs = metadata?.durationMs ?? 0;
    return LocalSong(
      title:
          _nonEmpty(metadata?.title) ??
          _nonEmpty(record['title'] as String?) ??
          p.basenameWithoutExtension(displayName),
      artist:
          _nonEmpty(metadata?.artist) ?? _nonEmpty(record['artist'] as String?),
      album:
          _nonEmpty(metadata?.album) ?? _nonEmpty(record['album'] as String?),
      filePath: uri,
      sourcePath: record['sourcePath'] as String?,
      relativePath: record['relativePath'] as String?,
      mediaStoreId: (record['id'] as num?)?.toInt(),
      size: (record['size'] as num?)?.toInt() ?? 0,
      duration:
          (durationMs > 0
              ? durationMs
              : (record['duration'] as num?)?.toInt() ?? 0) ~/
          1000,
      codec: codec,
      bitrate: metadata?.bitrate ?? _estimateBitrate(codec),
      lyrics: _nonEmpty(companionLyrics) ?? _nonEmpty(metadata?.lyrics),
      albumCoverPath: coverPath,
    );
  }

  static bool _matchesCustomDir({
    required String uri,
    required String? sourcePath,
    required String? relativePath,
    required List<String> directories,
  }) {
    final uriLower = uri.toLowerCase();
    final path = sourcePath == null
        ? null
        : p.normalize(sourcePath).toLowerCase();
    final relative = relativePath == null
        ? null
        : p.normalize(relativePath).toLowerCase();
    return directories.any((rawDir) {
      final dir = rawDir.toLowerCase();
      if (uriLower == dir) return true;
      if (path != null && (path == dir || p.isWithin(dir, path))) return true;
      final relativeDir = dir
          .replaceAll('\\', '/')
          .replaceFirst(RegExp(r'^/+'), '');
      if (relative != null &&
          relativeDir.isNotEmpty &&
          (relative == relativeDir || relative.startsWith('$relativeDir/'))) {
        return true;
      }
      return uriLower.startsWith(dir);
    });
  }

  static String? _nonEmpty(String? value) =>
      value == null || value.trim().isEmpty ? null : value.trim();

  static Future<AudioMetadata?> _readAndroidMetadata(
    String uri,
    String? sourcePath,
  ) async {
    final metadata = await MetadataReader.readSource(uri);
    if (metadata != null || sourcePath == null || sourcePath.isEmpty) {
      return metadata;
    }
    return MetadataReader.readSource(sourcePath);
  }

  static Future<String?> _readAndroidCompanionLyrics({
    required String? sourcePath,
    required String displayName,
    required String? relativePath,
  }) async {
    try {
      return await _androidChannel.invokeMethod<String>('readCompanionLyrics', {
        'sourcePath': sourcePath,
        'displayName': displayName,
        'relativePath': relativePath,
      });
    } catch (e, s) {
      Log.e('local_music_service', 'lrc read error', e, s);
      return null;
    }
  }

  // ─── Windows fallback: filesystem crawl + per-file MMR ──────

  Future<List<LocalSong>> _scanLegacy() async {
    final songs = <LocalSong>[];
    final dirs = await _getSearchDirs();
    for (final dir in dirs) {
      await _scanDirLegacy(dir, songs);
    }
    return songs;
  }

  Future<List<Directory>> _getSearchDirs() async {
    final dirs = <Directory>[];
    if (Platform.isWindows) {
      final userProfile = Platform.environment['USERPROFILE'];
      if (userProfile != null && userProfile.isNotEmpty) {
        dirs.add(Directory(p.join(userProfile, 'Music')));
        dirs.add(Directory(p.join(userProfile, 'Downloads')));
      }
    }
    try {
      final appDir = await getApplicationDocumentsDirectory();
      dirs.add(Directory(p.join(appDir.path, 'music')));
    } catch (e, s) {
      Log.e('local_music_service', 'error', e, s);
    }
    try {
      final prefs = await SharedPreferences.getInstance();
      final saved = prefs.getStringList(_persistedDirsKey) ?? [];
      for (final path in saved) {
        dirs.add(Directory(path));
      }
    } catch (_) {}
    return dirs;
  }

  Future<void> _scanDirLegacy(Directory dir, List<LocalSong> results) async {
    if (!await dir.exists()) return;
    try {
      await for (final entry in dir.list(recursive: true, followLinks: false)) {
        if (entry is File && _isAudioFile(entry.path)) {
          final name = entry.path.split('/').last;
          final ext = p.extension(entry.path).toLowerCase();

          String title = name.replaceAll(RegExp(r'\.[^.]+$'), '');
          String? artist;
          String? album;
          int duration = 0;
          int? bitrate;
          String? codec;
          String? coverCachePath;

          final meta = await MetadataReader.read(entry);
          if (meta != null) {
            if (meta.title != null && meta.title!.isNotEmpty) {
              title = meta.title!;
            }
            if (meta.artist != null && meta.artist!.isNotEmpty) {
              artist = meta.artist!;
            }
            if (meta.album != null && meta.album!.isNotEmpty) {
              album = meta.album!;
            }
            if (meta.durationMs > 0) {
              duration = (meta.durationMs / 1000).round();
            }
            if (meta.bitrate != null && meta.bitrate! > 0) {
              bitrate = meta.bitrate!;
            }
            if (meta.albumArt != null && meta.albumArt!.isNotEmpty) {
              coverCachePath = await MetadataReader.cacheAlbumArt(
                entry.path,
                meta.albumArt!,
              );
            }
          }
          coverCachePath ??= await _findFolderCover(entry.path);

          if (ext == '.flac') {
            codec = 'FLAC';
            bitrate ??= 900;
          } else if (ext == '.wav') {
            codec = 'WAV';
            bitrate ??= 1411;
          } else if (ext == '.mp3') {
            codec = 'MP3';
          } else if (ext == '.aac' || ext == '.m4a') {
            codec = 'AAC';
          } else if (ext == '.ogg') {
            codec = 'OGG';
          } else if (ext == '.wma') {
            codec = 'WMA';
          }

          String? lyrics = await _readCompanionLrc(entry.path);
          if ((lyrics == null || lyrics.isEmpty) &&
              meta?.lyrics != null &&
              meta!.lyrics!.isNotEmpty) {
            lyrics = meta.lyrics;
          }

          final stat = await entry.stat();
          results.add(
            LocalSong(
              title: title,
              artist: artist,
              album: album,
              filePath: entry.path,
              size: stat.size,
              duration: duration,
              codec: codec,
              bitrate: bitrate,
              lyrics: lyrics,
              albumCoverPath: coverCachePath,
            ),
          );
        }
      }
    } catch (e, s) {
      Log.e('local_music_service', 'error', e, s);
    }
  }

  // ─── Shared helpers ─────────────────────────────────────────

  bool _isAudioFile(String path) {
    final lower = path.toLowerCase();
    return _audioExtensions.any((ext) => lower.endsWith(ext));
  }

  static Future<String?> _findFolderCover(String audioPath) async {
    final dir = p.dirname(audioPath);
    const candidates = [
      'cover.jpg',
      'cover.png',
      'folder.jpg',
      'folder.png',
      'Cover.jpg',
      'Front.jpg',
      'Folder.jpg',
      'AlbumArtSmall.jpg',
    ];
    for (final name in candidates) {
      final candidate = p.join(dir, name);
      if (await File(candidate).exists()) return candidate;
    }
    return null;
  }

  static Future<String?> _readCompanionLrc(String audioPath) async {
    final lrcPath = p.setExtension(audioPath, '.lrc');
    try {
      final lrcFile = File(lrcPath);
      if (await lrcFile.exists()) return await lrcFile.readAsString();
    } catch (e, s) {
      Log.e('local_music_service', 'lrc read error', e, s);
    }
    return null;
  }

  static Future<String?> _findCachedCover(String audioPath) async {
    try {
      final cacheDir = await getTemporaryDirectory();
      final baseName = p.basenameWithoutExtension(audioPath);
      final cacheFile = File('${cacheDir.path}/album_art_$baseName.jpg');
      return await cacheFile.exists() ? cacheFile.path : null;
    } catch (_) {
      return null;
    }
  }

  static String _detectCodec(String ext) {
    switch (ext) {
      case '.flac':
        return 'FLAC';
      case '.wav':
        return 'WAV';
      case '.mp3':
        return 'MP3';
      case '.aac':
      case '.m4a':
        return 'AAC';
      case '.ogg':
        return 'OGG';
      case '.wma':
        return 'WMA';
      default:
        return '';
    }
  }

  static int _estimateBitrate(String codec) {
    switch (codec) {
      case 'FLAC':
        return 900;
      case 'WAV':
        return 1411;
      default:
        return 0;
    }
  }
}
