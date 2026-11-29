// Copyright (c) 2025-2026 mjiutang
// SPDX-License-Identifier: MIT

// just_audio 0.9 提供的字节流接口，用于复用播放器的 Range 请求。
// ignore_for_file: experimental_member_use

import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;

import 'package:crypto/crypto.dart';
import 'package:just_audio/just_audio.dart';
import 'package:path_provider/path_provider.dart';

/// 流式播放缓存，以及旧版本音频缓存的兼容读取。
class AudioCacheService {
  AudioCacheService._();
  static final AudioCacheService instance = AudioCacheService._();

  Directory? _cacheDir;
  int _generation = 0;
  final _writing = <String>{};
  static const _maxTrackBytes = 64 * 1024 * 1024;
  static const _maxCacheBytes = 128 * 1024 * 1024;

  Future<Directory> _getCacheDir() async {
    if (_cacheDir != null) return _cacheDir!;
    final dir = await getApplicationDocumentsDirectory();
    final cacheDir = Directory('${dir.path}/audio_cache');
    if (!cacheDir.existsSync()) cacheDir.createSync(recursive: true);
    _cacheDir = cacheDir;
    return cacheDir;
  }

  /// 获取缓存文件路径 (如果存在).
  Future<String?> getCachedPath(String hash) async {
    if (!RegExp(r'^[a-zA-Z0-9_-]+$').hasMatch(hash)) return null;
    final dir = await _getCacheDir();
    for (final ext in ['mp3', 'flac', 'm4a', 'ogg', 'wav']) {
      final file = File('${dir.path}/$hash.$ext');
      if (file.existsSync() && file.lengthSync() > 0) return file.path;
    }
    return null;
  }

  Future<CachedAudioSource?> openStream({
    required String? userId,
    required String songKey,
    required String quality,
    required String? variantHash,
    required Future<Uri> Function() resolveUrl,
  }) async {
    try {
      final dir = await _getCacheDir();
      final key = sha256.convert(
        utf8.encode(
          jsonEncode([userId, songKey, quality, variantHash?.toLowerCase()]),
        ),
      );
      final file = File('${dir.path}/$key.stream');
      return CachedAudioSource._(this, file, resolveUrl);
    } catch (_) {
      return null;
    }
  }

  void _trim() {
    try {
      final files =
          _cacheDir!
              .listSync()
              .whereType<File>()
              .where((file) => file.path.endsWith('.stream'))
              .map((file) => (file, file.statSync()))
              .toList()
            ..sort((a, b) => a.$2.modified.compareTo(b.$2.modified));
      var bytes = files.fold(0, (sum, entry) => sum + entry.$2.size);
      for (final (file, stat) in files) {
        if (bytes <= _maxCacheBytes) break;
        if (_writing.contains(file.path)) continue;
        file.deleteSync();
        final metadata = File('${file.path}.json');
        if (metadata.existsSync()) metadata.deleteSync();
        bytes -= stat.size;
      }
    } on FileSystemException {
      // 缓存整理失败不影响播放。
    }
  }

  /// 清除全部音频缓存.
  Future<void> clearCache() async {
    _generation++;
    try {
      final dir = await _getCacheDir();
      for (final entity in dir.listSync()) {
        entity.deleteSync();
      }
    } catch (_) {}
  }

  /// 获取当前缓存总大小 (字节).
  Future<int> getCacheSize() async {
    try {
      final dir = await _getCacheDir();
      return dir.listSync().whereType<File>().fold<int>(
        0,
        (sum, f) => sum + f.lengthSync(),
      );
    } catch (_) {
      return 0;
    }
  }

  /// 格式化缓存大小.
  Future<String> getCacheSizeFormatted() async {
    final bytes = await getCacheSize();
    if (bytes < 1024) return '$bytes B';
    if (bytes < 1024 * 1024) return '${(bytes / 1024).toStringAsFixed(1)} KB';
    return '${(bytes / 1024 / 1024).toStringAsFixed(1)} MB';
  }
}

/// 将播放器请求过的连续音频前缀写入磁盘。文件长度始终等于已缓存的
/// 字节数，进程中止后仍可直接用 Range 请求续接缺失部分。
class CachedAudioSource extends StreamAudioSource {
  CachedAudioSource._(this._cache, this._file, this._resolveUrl)
    : _generation = _cache._generation;

  final AudioCacheService _cache;
  final File _file;
  final Future<Uri> Function() _resolveUrl;
  final int _generation;
  Future<Uri>? _url;

  File get _metadata => File('${_file.path}.json');
  bool get _cacheEnabled => _generation == _cache._generation;

  ({int length, int cached, String type, bool ranges})? _readCache() {
    if (!_cacheEnabled) return null;
    try {
      final info = jsonDecode(_metadata.readAsStringSync()) as Map;
      final length = info['length'] as int;
      final type = info['type'] as String;
      final cached = _file.lengthSync();
      if (cached > 0 && cached <= length) {
        return (
          length: length,
          cached: cached,
          type: type,
          ranges: info['ranges'] == true,
        );
      }
    } catch (_) {
      // 缓存缺失或不完整时按网络音源处理。
    }
    return null;
  }

  Future<AudioSource> prepare() async {
    final cached = _readCache();
    if (cached != null) {
      if (cached.cached == cached.length &&
          RegExp(r'^[a-z0-9]+$').hasMatch(cached.type)) {
        return AudioSource.uri(
          Uri.file(_file.path).replace(fragment: '.${cached.type}'),
        );
      }
      return this;
    }
    await _getUrl();
    return this;
  }

  Future<Uri> _getUrl() async {
    final pending = _url ??= _resolveUrl();
    try {
      return await pending;
    } catch (_) {
      if (identical(_url, pending)) _url = null;
      rethrow;
    }
  }

  @override
  Future<StreamAudioResponse> request([int? start, int? end]) async {
    final cached = _readCache();
    final offset = start ?? 0;
    if (cached != null) {
      final limit = math.min(end ?? cached.length, cached.length);
      if (offset < limit && limit <= cached.cached) {
        return StreamAudioResponse(
          sourceLength: cached.length,
          contentLength: limit - offset,
          offset: start,
          contentType: _mimeType(cached.type),
          stream: _file.openRead(offset, limit),
        );
      }
      if (offset < cached.cached && cached.cached < limit && cached.ranges) {
        return StreamAudioResponse(
          sourceLength: cached.length,
          contentLength: limit - offset,
          offset: start,
          contentType: _mimeType(cached.type),
          stream: (() async* {
            yield* _file.openRead(offset, cached.cached);
            final remainder = await _requestRemote(
              cached.cached,
              limit,
              cachedPrefix: (length: cached.length, type: cached.type),
            );
            yield* remainder.stream;
          })(),
        );
      }
    }
    return _requestRemote(start, end);
  }

  Future<StreamAudioResponse> _requestRemote(
    int? start,
    int? end, {
    ({int length, String type})? cachedPrefix,
  }) async {
    final client = HttpClient()
      ..connectionTimeout = const Duration(seconds: 10)
      ..autoUncompress = false;
    try {
      Future<HttpClientResponse> fetch(Uri uri) async {
        final request = await client.getUrl(uri);
        request.headers.set(HttpHeaders.acceptEncodingHeader, 'identity');
        if (start != null || end != null) {
          request.headers.set(
            HttpHeaders.rangeHeader,
            'bytes=${start ?? 0}-${end == null ? '' : end - 1}',
          );
        }
        return request.close().timeout(const Duration(seconds: 15));
      }

      var uri = await _getUrl();
      var response = await fetch(uri);
      if (response.statusCode == 401 ||
          response.statusCode == 403 ||
          response.statusCode == 410) {
        await response.listen((_) {}).cancel();
        if (await _getUrl() == uri) _url = null;
        uri = await _getUrl();
        response = await fetch(uri);
      }
      final length = response.contentLength;
      final int offset;
      final int? total;
      switch (response.statusCode) {
        case HttpStatus.ok:
          offset = 0;
          total = length > 0 ? length : null;
        case HttpStatus.partialContent:
          final range = RegExp(r'^bytes (\d+)-(\d+)/(\d+)$').firstMatch(
            response.headers.value(HttpHeaders.contentRangeHeader) ?? '',
          );
          if (range == null) throw const FormatException('无效的音频范围');
          offset = int.parse(range[1]!);
          total = int.parse(range[3]!);
          final last = int.parse(range[2]!);
          if (offset != (start ?? 0) ||
              last < offset ||
              last >= total ||
              (end != null && last >= end) ||
              length != last - offset + 1) {
            throw const FormatException('无效的音频范围');
          }
        default:
          throw HttpException('音频请求失败（${response.statusCode}）');
      }
      final ext = uri.path.split('.').last.toLowerCase();
      final contentType = response.headers.contentType?.mimeType;
      final type = switch (contentType) {
        'audio/ogg' || 'application/ogg' => 'ogg',
        'audio/flac' || 'audio/x-flac' => 'flac',
        'audio/mp4' || 'audio/x-m4a' => 'm4a',
        'audio/wav' || 'audio/x-wav' => 'wav',
        'audio/aac' => 'aac',
        'audio/mpeg' => 'mp3',
        _ =>
          const {'ogg', 'flac', 'm4a', 'wav', 'aac'}.contains(ext)
              ? ext
              : 'mp3',
      };
      final partial = response.statusCode == HttpStatus.partialContent;
      if (cachedPrefix != null &&
          (!partial ||
              total != cachedPrefix.length ||
              type != cachedPrefix.type ||
              length != end! - start!)) {
        throw const FormatException('音频字节范围已变化');
      }
      final ranges =
          partial ||
          response.headers.value(HttpHeaders.acceptRangesHeader) == 'bytes';
      return StreamAudioResponse(
        rangeRequestsSupported: ranges,
        sourceLength: total,
        contentLength: length >= 0 ? length : null,
        offset: partial ? offset : null,
        contentType: _mimeType(type),
        stream: _readRemote(client, response, offset, total, type, ranges),
      );
    } catch (_) {
      client.close(force: true);
      rethrow;
    }
  }

  Stream<List<int>> _readRemote(
    HttpClient client,
    HttpClientResponse response,
    int offset,
    int? total,
    String type,
    bool ranges,
  ) async* {
    RandomAccessFile? writer;
    var ownsWriter = false;
    try {
      if (_cacheEnabled &&
          total != null &&
          total <= AudioCacheService._maxTrackBytes) {
        final cached = _readCache();
        if ((offset == 0 ||
                (cached?.cached == offset &&
                    cached?.length == total &&
                    cached?.type == type)) &&
            _cache._writing.add(_file.path)) {
          ownsWriter = true;
          try {
            if (offset == 0) {
              writer = _file.openSync(mode: FileMode.write);
              _metadata.writeAsStringSync(
                jsonEncode({'length': total, 'type': type, 'ranges': ranges}),
              );
            } else {
              writer = _file.openSync(mode: FileMode.append);
            }
          } on FileSystemException {
            // 空间不足等情况下继续流式播放。
          }
        }
      }
      await for (final bytes in response.timeout(const Duration(seconds: 15))) {
        if (writer != null) {
          try {
            if (_cacheEnabled) await writer.writeFrom(bytes);
          } on FileSystemException {
            await writer.close();
            writer = null;
          }
        }
        yield bytes;
      }
    } finally {
      client.close(force: true);
      if (ownsWriter) {
        try {
          await writer?.close();
        } finally {
          _cache._writing.remove(_file.path);
          _cache._trim();
        }
      }
    }
  }

  static String _mimeType(String type) => switch (type) {
    'm4a' => 'audio/mp4',
    'mp3' => 'audio/mpeg',
    _ => 'audio/$type',
  };
}
