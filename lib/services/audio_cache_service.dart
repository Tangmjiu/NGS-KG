// Copyright (c) 2025-2026 mjiutang
// SPDX-License-Identifier: MIT
//
// 已有音频缓存的兼容读取与清理

import 'dart:io';

import 'package:path_provider/path_provider.dart';

/// 兼容读取旧版本的音频缓存。新增离线歌曲由独立的下载功能管理。
class AudioCacheService {
  AudioCacheService._();
  static final AudioCacheService instance = AudioCacheService._();

  Directory? _cacheDir;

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
    if (hash.isEmpty) return null;
    final dir = await _getCacheDir();
    for (final ext in ['mp3', 'flac', 'm4a', 'ogg', 'wav']) {
      final file = File('${dir.path}/$hash.$ext');
      if (file.existsSync() && file.lengthSync() > 0) return file.path;
    }
    return null;
  }

  /// 清除全部音频缓存.
  Future<void> clearCache() async {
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
