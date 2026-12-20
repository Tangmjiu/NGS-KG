// Copyright (c) 2025-2026 mjiutang
// SPDX-License-Identifier: MIT
//
// Watch GitHub Release 更新检查：只接受 target_commitish=watch 的版本。

import 'dart:async';

import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// GitHub Release 类型筛选。
enum WatchReleaseType { prerelease, release }

enum WatchUpdateStatus { idle, checking, available, upToDate, failed }

class WatchReleaseInfo {
  const WatchReleaseInfo({
    required this.tagName,
    required this.version,
    required this.isPrerelease,
    required this.targetCommitish,
    required this.body,
    required this.htmlUrl,
    this.downloadUrl,
    this.publishedAt,
  });

  final String tagName;
  final String version;
  final bool isPrerelease;
  final String targetCommitish;
  final String body;
  final String htmlUrl;
  final String? downloadUrl;
  final DateTime? publishedAt;

  String get typeLabel => isPrerelease ? '预发布版' : '正式版';
}

class WatchUpdateService extends ChangeNotifier {
  WatchUpdateService({Dio? dio, this.releaseFetcher, String? currentVersion})
    : _dio = dio ?? Dio(_options),
      _currentVersionOverride = currentVersion;

  static const repo = 'Tangmjiu/NGS-KG';
  static const branch = 'watch';
  static const releasesUrl = 'https://api.github.com/repos/$repo/releases';
  static const _keyPrerelease = 'watch_update_include_prerelease';
  static const _keyRelease = 'watch_update_include_release';
  static final _options = BaseOptions(
    connectTimeout: const Duration(seconds: 10),
    receiveTimeout: const Duration(seconds: 10),
    headers: const {
      'Accept': 'application/vnd.github+json',
      'User-Agent': 'NGS-KG-Watch',
    },
  );

  final Dio _dio;
  final Future<List<Map<String, dynamic>>> Function()? releaseFetcher;
  final String? _currentVersionOverride;

  bool _includePrerelease = true;
  bool _includeRelease = true;
  bool _initialized = false;
  bool _checking = false;
  WatchUpdateStatus _status = WatchUpdateStatus.idle;
  String? _error;
  String _currentVersion = '0.0.0';
  WatchReleaseInfo? _latest;

  bool get includePrerelease => _includePrerelease;
  bool get includeRelease => _includeRelease;
  bool get initialized => _initialized;
  bool get isChecking => _checking;
  WatchUpdateStatus get status => _status;
  String? get error => _error;
  String get currentVersion => _currentVersion;
  WatchReleaseInfo? get latest => _latest;

  String get channelSummary {
    if (_includePrerelease && _includeRelease) return '预发布版 + 正式版';
    if (_includePrerelease) return '预发布版';
    return '正式版';
  }

  Future<void> init() async {
    if (_initialized) return;
    try {
      final prefs = await SharedPreferences.getInstance();
      _includePrerelease = prefs.getBool(_keyPrerelease) ?? true;
      _includeRelease = prefs.getBool(_keyRelease) ?? true;
      if (!_includePrerelease && !_includeRelease) {
        _includePrerelease = true;
        _includeRelease = true;
      }
    } catch (_) {
      _includePrerelease = true;
      _includeRelease = true;
    }
    _currentVersion = _currentVersionOverride ?? await _readCurrentVersion();
    _initialized = true;
    notifyListeners();
  }

  Future<bool> setIncludePrerelease(bool enabled) async {
    if (!enabled && !_includeRelease) return false;
    _includePrerelease = enabled;
    await _save(_keyPrerelease, enabled);
    notifyListeners();
    return true;
  }

  Future<bool> setIncludeRelease(bool enabled) async {
    if (!enabled && !_includePrerelease) return false;
    _includeRelease = enabled;
    await _save(_keyRelease, enabled);
    notifyListeners();
    return true;
  }

  Future<WatchReleaseInfo?> check() async {
    if (_checking) return _latest;
    await init();
    _checking = true;
    _status = WatchUpdateStatus.checking;
    _error = null;
    notifyListeners();
    try {
      final raw = await (releaseFetcher?.call() ?? _fetchReleases());
      final releases = [
        for (final item in raw)
          if (_isEligible(item)) _parseRelease(item),
      ]..sort(_newestFirst);
      final candidate = releases.cast<WatchReleaseInfo?>().firstWhere(
        (release) =>
            release!.version != _currentVersion &&
            compareVersions(release.version, _currentVersion) > 0,
        orElse: () => null,
      );
      _latest = candidate;
      _status = candidate == null
          ? WatchUpdateStatus.upToDate
          : WatchUpdateStatus.available;
      return candidate;
    } catch (error) {
      _error = error.toString();
      _status = WatchUpdateStatus.failed;
      return null;
    } finally {
      _checking = false;
      notifyListeners();
    }
  }

  Future<List<Map<String, dynamic>>> _fetchReleases() async {
    final response = await _dio.get<List<dynamic>>(releasesUrl);
    final data = response.data;
    if (data == null) return const [];
    return [
      for (final item in data)
        if (item is Map) Map<String, dynamic>.from(item),
    ];
  }

  bool _isEligible(Map<String, dynamic> item) {
    if (item['draft'] == true) return false;
    // 只允许 GitHub Release 明确指向 watch 分支的版本。
    if (item['target_commitish'] != branch) return false;
    final prerelease = item['prerelease'] == true;
    return prerelease ? _includePrerelease : _includeRelease;
  }

  WatchReleaseInfo _parseRelease(Map<String, dynamic> item) {
    final tag = item['tag_name'] as String? ?? '';
    final assets = item['assets'];
    return WatchReleaseInfo(
      tagName: tag,
      version: _cleanVersion(tag),
      isPrerelease: item['prerelease'] == true,
      targetCommitish: item['target_commitish'] as String? ?? '',
      body: item['body'] as String? ?? '',
      htmlUrl:
          item['html_url'] as String? ?? 'https://github.com/$repo/releases',
      downloadUrl: _apkAssetUrl(assets),
      publishedAt: DateTime.tryParse(item['published_at'] as String? ?? ''),
    );
  }

  String? _apkAssetUrl(dynamic assets) {
    if (assets is! List) return null;
    for (final asset in assets) {
      if (asset is Map) {
        final name = (asset['name'] as String? ?? '').toLowerCase();
        final url = asset['browser_download_url'] as String?;
        if (url != null && name.endsWith('.apk')) return url;
      }
    }
    return null;
  }

  int _newestFirst(WatchReleaseInfo a, WatchReleaseInfo b) {
    final byVersion = compareVersions(b.version, a.version);
    if (byVersion != 0) return byVersion;
    return (b.publishedAt ?? DateTime.fromMillisecondsSinceEpoch(0)).compareTo(
      a.publishedAt ?? DateTime.fromMillisecondsSinceEpoch(0),
    );
  }

  Future<String> _readCurrentVersion() async {
    try {
      final info = await PackageInfo.fromPlatform();
      return _cleanVersion(info.version);
    } catch (_) {
      return '0.0.0';
    }
  }

  Future<void> _save(String key, bool value) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setBool(key, value);
    } catch (_) {}
  }

  static String _cleanVersion(String value) => value
      .replaceFirst(RegExp(r'^v', caseSensitive: false), '')
      .split('+')
      .first;

  /// 语义化版本比较，预发布版低于同数字的正式版。
  @visibleForTesting
  static int compareVersions(String a, String b) {
    final matchA = RegExp(r'^(\d+(?:\.\d+)*)').firstMatch(a);
    final matchB = RegExp(r'^(\d+(?:\.\d+)*)').firstMatch(b);
    final partsA = (matchA?.group(1) ?? a)
        .split('.')
        .map((part) => int.tryParse(part) ?? 0)
        .toList();
    final partsB = (matchB?.group(1) ?? b)
        .split('.')
        .map((part) => int.tryParse(part) ?? 0)
        .toList();
    final length = partsA.length > partsB.length
        ? partsA.length
        : partsB.length;
    for (var i = 0; i < length; i++) {
      final left = i < partsA.length ? partsA[i] : 0;
      final right = i < partsB.length ? partsB[i] : 0;
      if (left != right) return left.compareTo(right);
    }
    final aPre = a.contains('-');
    final bPre = b.contains('-');
    if (aPre != bPre) return aPre ? -1 : 1;
    return 0;
  }
}
