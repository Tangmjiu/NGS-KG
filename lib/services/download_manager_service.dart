// Copyright (c) 2025-2026 mjiutang
// SPDX-License-Identifier: MIT

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data' show BytesBuilder;

import 'package:crypto/crypto.dart';
import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:ym_lyric/utils/krc_lyric_util.dart';

import '../constants/quality.dart';
import '../models/concept_vip.dart';
import '../models/song.dart';
import '../providers/auth_provider.dart';
import '../utils/logger.dart';
import 'music_service.dart';

class DownloadVariant {
  const DownloadVariant(this.quality, this.hash, this.bytes);
  final String quality;
  final String hash;
  final int bytes;

  /// [isVip] 是当前账号是否持有有效概念版权益。
  ///
  /// 免费档和概念版免费听档人人可下；标记需要 VIP 的档位只有在本账号确实
  /// 有权益时才列出，没 VIP 时保持原来的「无可用音质」，不误报也不放开。
  static List<DownloadVariant> fromPrivilege(
    Map<String, dynamic> response, {
    bool isVip = false,
  }) {
    final tracks = response['quality_vip'];
    if (tracks is! List || tracks.length != 1 || tracks.single is! Map) {
      return const [];
    }
    final rows = (tracks.single as Map)['qualities'];
    if (rows is! List) return const [];
    final result = <String, DownloadVariant>{};
    for (final row in rows.whereType<Map>()) {
      final quality = row['quality']?.toString() ?? '';
      final hash = row['hash']?.toString().toLowerCase() ?? '';
      final bytes = int.tryParse('${row['size']}') ?? 0;
      if (!Quality.levels.contains(quality) ||
          row['exists'] != true ||
          !RegExp(r'^[a-f0-9]{32}$').hasMatch(hash) ||
          bytes <= 0) {
        continue;
      }
      final freeListen = row['free_listen'] == true;
      final needVip =
          row['need_vip'] == true ||
          (int.tryParse('${row['privilege']}') ?? 0) != 0;
      if (needVip && !freeListen && !isVip) continue;
      result.putIfAbsent(quality, () => DownloadVariant(quality, hash, bytes));
    }
    return [
      for (final quality in Quality.levels.reversed)
        if (result.containsKey(quality)) result[quality]!,
    ];
  }
}

class DownloadedTrack {
  const DownloadedTrack._(this.directory, this._record);

  final Directory directory;
  final Map<String, dynamic> _record;
  String get title => _record['name'] as String;
  String get quality => _record['quality'] as String;
  String get format => _record['format'] as String;
  String? get sourceHash => _record['hash'] as String?;
  bool get hasCover => _asset('cover.img').existsSync();
  bool get hasLyrics =>
      _asset('lyrics.krc').existsSync() || _asset('lyrics.lrc').existsSync();
  File _asset(String name) => File(p.join(directory.path, name));
  File get _audio => _asset('audio.$format');

  bool get _hasCompleteAudio {
    try {
      final bytes = _record['bytes'];
      return bytes is int && bytes > 0 && _audio.lengthSync() == bytes;
    } on FileSystemException {
      return false;
    }
  }

  Song toSong() => Song(
    id: _record['id'] as int,
    mixSongId: _record['mixSongId'] as int?,
    name: title,
    artists: List<String>.from(_record['artists'] as List),
    albumName: _record['album'] as String?,
    albumId: _record['albumId'] as int,
    duration: _record['duration'] as int,
    hash: sourceHash,
    filePath: _audio.path,
    qualities: {quality: _audio.path},
    albumCoverUrl: hasCover
        ? p.toUri(_asset('cover.img').path).toString()
        : null,
    offlineKrcPath: _asset('lyrics.krc').existsSync()
        ? _asset('lyrics.krc').path
        : null,
    lyrics: _readLrc(),
  );

  String? _readLrc() {
    try {
      final file = _asset('lyrics.lrc');
      return file.existsSync() ? file.readAsStringSync() : null;
    } on FileSystemException {
      return null;
    } on FormatException {
      return null;
    }
  }
}

class DownloadManagerService extends ChangeNotifier {
  DownloadManagerService(
    this._music, {
    this._auth,
    Future<Directory> Function()? documents,
    Dio? media,
  }) : _documents = documents ?? getApplicationDocumentsDirectory,
       _media =
           media ??
           Dio(
             BaseOptions(
               connectTimeout: const Duration(seconds: 12),
               // 手表网络较慢，两次数据包间隔放宽到 90s，避免大文件被误掐断
               receiveTimeout: const Duration(seconds: 90),
             ),
           );

  static const _formats = {'mp3', 'flac', 'ogg', 'm4a', 'wav', 'aac', 'opus'};
  static final _keyPattern = RegExp(r'^[a-f0-9]{64}$');
  final MusicService _music;
  final AuthProvider? _auth;
  final Future<Directory> Function() _documents;
  final Dio _media;
  List<DownloadedTrack> _tracks = const [];
  List<DownloadedTrack> get tracks => _tracks;
  bool get isBusy => _busy;
  double? get progress => _progress;

  /// 音频已落盘、正在补封面和歌词。此时没有进度百分比，
  /// 界面应把进度条收起来，只说明还在收尾。
  bool get isAttaching => _attaching;
  String? get activeTitle => _activeTitle;
  bool get loading => _loading != null;
  bool get loadFailed => _loadFailed;
  Future<void>? _loading;
  bool _loadFailed = false;
  bool _loaded = false;
  bool _busy = false;
  bool _attaching = false;
  Completer<void>? _operationDone;
  bool _disposed = false;
  double? _progress;
  String? _activeTitle;
  CancelToken? _cancelToken;

  void _notify() {
    if (!_disposed) notifyListeners();
  }

  Future<Directory> _root() async => Directory(
    p.join((await _documents()).path, 'offline_music'),
  ).create(recursive: true);

  Future<void> load({bool refresh = false}) {
    if (_loading != null) return _loading!;
    if (_loaded && !refresh) return Future.value();
    // Refresh after a mutation commits, so an older scan cannot hide a new
    // download or reintroduce a deleted entry.
    if (_busy) {
      return _operationDone!.future.then((_) => load(refresh: refresh));
    }
    final pending = _scan();
    _loading = pending;
    _notify();
    return pending;
  }

  Future<void> _scan() async {
    try {
      final tracks = <DownloadedTrack>[];
      await for (final entry in (await _root()).list(followLinks: false)) {
        if (entry is! Directory ||
            !_keyPattern.hasMatch(p.basename(entry.path))) {
          continue;
        }
        final track = await _readTrack(entry);
        if (track != null) tracks.add(track);
      }
      tracks.sort(
        (a, b) => (b._record['downloadedAt'] as int? ?? 0).compareTo(
          a._record['downloadedAt'] as int? ?? 0,
        ),
      );
      _tracks = List.unmodifiable(tracks);
      _loaded = true;
      _loadFailed = false;
    } catch (_) {
      _loadFailed = true;
    } finally {
      _loading = null;
      _notify();
    }
  }

  Future<DownloadedTrack?> _readTrack(Directory directory) async {
    try {
      final file = File(p.join(directory.path, 'track.json'));
      if (await file.length() > 64 * 1024) return null;
      final record = jsonDecode(await file.readAsString());
      if (record is! Map<String, dynamic> ||
          !_formats.contains(record['format']) ||
          !Quality.levels.contains(record['quality'])) {
        return null;
      }
      final track = DownloadedTrack._(directory, record);
      track.toSong();
      return track._hasCompleteAudio ? track : null;
    } catch (_) {
      return null;
    }
  }

  /// 当前账号是否持有有效概念版权益（含超级 VIP）。退出登录或权益查询失败
  /// 时按无权益处理，只开放免费档，避免把会员档误显示给未登录用户。
  bool get _isVip {
    final auth = _auth;
    if (auth == null || !auth.isLoggedIn) return false;
    final snapshot = auth.conceptVipSnapshot;
    if (snapshot == null) return false;
    if (snapshot.hasSuperVip) return true;
    return snapshot.entitlements.any(
      (item) =>
          item.status == ConceptVipStatus.active && item.displayName != null,
    );
  }

  Future<List<DownloadVariant>> variantsFor(Song song) async {
    final hash = song.hash;
    if (song.isLocal || hash == null || hash.trim().isEmpty) return const [];
    return DownloadVariant.fromPrivilege(
      await _music.getPrivilegeLite(hash),
      isVip: _isVip,
    );
  }

  DownloadedTrack? existing(Song song, String quality) {
    final hash = song.hash?.toLowerCase();
    if (hash == null) return null;
    for (final track in _tracks) {
      if (track.sourceHash == hash &&
          track.quality == quality &&
          track._hasCompleteAudio) {
        return track;
      }
    }
    return null;
  }

  ///  hash 解析本地已下载曲目为可播放 Song（带 filePath/封面/歌词）。
  /// 任一音质命中即返回；无缓存返回 null。
  ///
  /// 播放器用它做「缓存优先」：有网也先播本地整文件，省流量且秒开。
  Song? localResolve(Song song) {
    final hash = song.hash?.toLowerCase();
    if (hash == null || hash.isEmpty) return null;
    for (final track in _tracks) {
      if (track.sourceHash == hash) return track.toSong();
    }
    return null;
  }

  /// 已下载歌曲占用的磁盘字节数（音频+封面+歌词，含未登记成功的残留目录）。
  /// 统计整个 offline_music 目录，反映真实占用。
  Future<int> storageBytes() async {
    try {
      final root = await _root();
      var total = 0;
      await for (final entity in root.list(followLinks: false, recursive: true)) {
        if (entity is File) {
          try {
            total += await entity.length();
          } catch (_) {}
        }
      }
      return total;
    } catch (_) {
      return 0;
    }
  }

  Future<DownloadedTrack> save(Song song, DownloadVariant variant) async {
    if (_busy) throw StateError('Download in progress');
    await load();
    if (_busy) throw StateError('Download in progress');
    _busy = true;
    _operationDone = Completer<void>();
    _activeTitle = song.name;
    final token = _cancelToken = CancelToken();
    _notify();
    Directory? staging;
    try {
      final cached = existing(song, variant.quality);
      if (cached != null) return cached;
      final available = await variantsFor(song);
      // 接口两次返回的 size 可能有微小漂移，严格匹配失败时放宽到
      // quality+hash，再不行直接沿用调用方传入的档位，
      // 避免 firstWhere 抛 StateError 被当成下载失败。
      final selected = available.firstWhere(
        (v) =>
            v.quality == variant.quality &&
            v.hash == variant.hash &&
            v.bytes == variant.bytes,
        orElse: () => available.firstWhere(
          (v) => v.quality == variant.quality && v.hash == variant.hash,
          orElse: () => variant,
        ),
      );
      final resolve = await _music.getSongUrl(
        song.id,
        hash: selected.hash,
        quality: selected.quality,
      );
      final format = resolve.type.toLowerCase();
      final uri = _networkUri(resolve.url);
      if (uri == null || !_formats.contains(format)) {
        throw const FormatException('Audio format unavailable');
      }
      final root = await _root();
      final hash = song.hash!.toLowerCase();
      final key = sha256
          .convert(utf8.encode('$hash/${selected.quality}'))
          .toString();
      staging = await root.createTemp('pending-');
      final audio = File(p.join(staging.path, 'audio.$format'));
      await _media.downloadUri(
        uri,
        audio.path,
        cancelToken: token,
        onReceiveProgress: (received, total) {
          // 接口报的 size 只是估值，CDN 实际字节数常有出入。
          // 超限保护放宽到 1.5×+1MB，防错误页/爆量，不误杀正常文件。
          if (received > selected.bytes * 1.5 + 1024 * 1024) {
            token.cancel('Too many bytes');
          }
          // 进度分母优先用服务器 Content-Length（total<=0 表示未知），回落到接口估值
          final expected = total > 0 ? total : selected.bytes;
          final next = (received / expected).clamp(0.0, 1.0);
          if (_progress == null || (next - _progress!).abs() >= .01) {
            _progress = next;
            _notify();
          }
        },
      );
      // 收尾校验以实际文件为准：
      //   1) 大小下限防错误页/空响应
      //   2) 音频魔数确认是真音频（JSON/HTML 错误页必不匹配）
      //   3) 与接口 size 出入只警告——CDN 字节数与 quality_vip 的 size
      //      字段不一致是常态，不能拿估值做硬校验（会导致进度条走完仍报失败）
      final actualBytes = await audio.length();
      if (actualBytes < 16 * 1024) {
        Log.w('download_manager', '下载文件过小 ${actualBytes}B，丢弃');
        throw const FormatException('Audio too small');
      }
      if (!await _looksLikeAudio(audio, format)) {
        Log.w('download_manager', '魔数校验失败（format=$format），疑似错误页，丢弃');
        throw const FormatException('Not an audio file');
      }
      if (actualBytes != selected.bytes) {
        Log.w(
          'download_manager',
          '实际大小 $actualBytes 与接口 size ${selected.bytes} 不一致，按实际大小入库',
        );
      }
      final digest = (await md5.bind(audio.openRead()).first).toString();
      if (digest != selected.hash) {
        Log.w('download_manager', '音质哈希与文件摘要不一致，按魔数校验通过继续');
      }
      final record = <String, dynamic>{
        'id': song.id,
        'mixSongId': song.mixSongId,
        'name': song.name,
        'artists': song.artists,
        'album': song.albumName,
        'albumId': song.albumId,
        'duration': song.duration,
        'hash': hash,
        'quality': selected.quality,
        'format': format,
        'bytes': actualBytes,
        'downloadedAt': DateTime.now().millisecondsSinceEpoch,
        'coverUrl': song.albumCoverUrl,
      };
      await File(
        p.join(staging.path, 'track.json'),
      ).writeAsString(jsonEncode(record), flush: true);
      final destination = Directory(p.join(root.path, key));
      var track = await _readTrack(destination);
      if (track == null) {
        // 新文件校验通过后才替换旧目录（损坏/截断条目不再阻止重新下载）。
        if (await destination.exists()) {
          Log.w('download_manager', '清理残留目录 $key');
          await destination.delete(recursive: true);
        }
        track = DownloadedTrack._(
          await staging.rename(destination.path),
          record,
        );
        staging = null;
      }
      _tracks = List.unmodifiable([
        track,
        ..._tracks.where(
          (item) => !p.equals(item.directory.path, destination.path),
        ),
      ]);
      // 音频已经可用：立刻收掉进度条，封面和歌词在后台补。
      _progress = null;
      _attaching = true;
      _notify();
      await _attachments(track, token);
      return track;
    } finally {
      if (staging != null && p.basename(staging.path).startsWith('pending-')) {
        try {
          await staging.delete(recursive: true);
        } on FileSystemException {
          /* No playable entry was committed. */
        }
      }
      _done();
    }
  }

  Future<void> fillAttachments(DownloadedTrack track) async {
    if (_busy) return;
    await load();
    if (_busy) return;
    final current = _tracks
        .where((item) => p.equals(item.directory.path, track.directory.path))
        .firstOrNull;
    if (current == null) return;
    _busy = true;
    _operationDone = Completer<void>();
    _attaching = true;
    _activeTitle = current.title;
    final token = _cancelToken = CancelToken();
    _notify();
    try {
      await _attachments(current, token);
    } finally {
      _done();
    }
  }

  void _done() {
    _busy = false;
    _attaching = false;
    _progress = null;
    _activeTitle = null;
    _cancelToken = null;
    _operationDone?.complete();
    _operationDone = null;
    _notify();
  }

  Future<void> _attachments(DownloadedTrack track, CancelToken token) async {
    await Future.wait([_cover(track, token), _lyrics(track, token)]);
    _notify();
  }

  Future<void> _cover(DownloadedTrack track, CancelToken token) async {
    if (track.hasCover || token.isCancelled) return;
    final uri = _networkUri(track._record['coverUrl'] as String?);
    if (uri == null) return;
    final coverToken = CancelToken();
    try {
      final response = await _media.getUri<ResponseBody>(
        uri,
        cancelToken: coverToken,
        options: Options(responseType: ResponseType.stream),
      );
      if (response.data == null) return;
      final contentType =
          response.headers.value(Headers.contentTypeHeader) ?? '';
      final bytes = BytesBuilder(copy: false);
      await for (final chunk in response.data!.stream) {
        if (token.isCancelled ||
            bytes.length + chunk.length > 2 * 1024 * 1024 ||
            !contentType.startsWith('image/')) {
          coverToken.cancel();
          return;
        }
        bytes.add(chunk);
      }
      if (bytes.isNotEmpty && !token.isCancelled) {
        await _writeAsset(track._asset('cover.img'), bytes.takeBytes());
      }
    } catch (_) {
      /* Audio remains playable without cover art. */
    }
  }

  Future<void> _lyrics(DownloadedTrack track, CancelToken token) async {
    if (track.hasLyrics || token.isCancelled || track.sourceHash == null) {
      return;
    }
    try {
      final result = await _music.searchLyricByHash(
        track.sourceHash!,
        keywords: track.title,
      );
      final data = result['data'] is Map ? result['data'] as Map : result;
      final candidates = data['candidates'];
      if (candidates is! List ||
          candidates.isEmpty ||
          candidates.first is! Map) {
        return;
      }
      final first = candidates.first as Map;
      final id = int.tryParse('${first['id']}');
      final key = first['accesskey'];
      if (id == null || key is! String || key.isEmpty || token.isCancelled) {
        return;
      }
      try {
        final krc = await _music.fetchKrcContent(id, key);
        if (krc.isNotEmpty &&
            krc.length < 256 * 1024 &&
            KrcLyricUtil.parseLyrics(krc).krcLyricList.isNotEmpty &&
            !token.isCancelled) {
          await _writeAsset(track._asset('lyrics.krc'), krc);
          return;
        }
      } catch (_) {
        /* Fall back to plain LRC. */
      }
      final lrc = await _music.fetchLyricContent(id, key);
      if (lrc.trim().isNotEmpty &&
          lrc.length < 256 * 1024 &&
          !token.isCancelled) {
        await _writeAsset(track._asset('lyrics.lrc'), utf8.encode(lrc));
      }
    } catch (_) {
      /* Audio remains playable without lyrics. */
    }
  }

  Future<void> _writeAsset(File destination, List<int> bytes) async {
    final temporary = File('${destination.path}.pending');
    await temporary.writeAsBytes(bytes, flush: true);
    await temporary.rename(destination.path);
  }

  Future<void> remove(DownloadedTrack track) async {
    if (_busy) throw StateError('Download in progress');
    await load();
    if (_busy) throw StateError('Download in progress');
    final current = _tracks
        .where((item) => p.equals(item.directory.path, track.directory.path))
        .firstOrNull;
    if (current == null) return;
    _busy = true;
    _operationDone = Completer<void>();
    _notify();
    try {
      final root = await _root();
      if (p.dirname(current.directory.path) != root.path ||
          !_keyPattern.hasMatch(p.basename(current.directory.path))) {
        throw const FileSystemException('Unexpected download location');
      }
      await current.directory.delete(recursive: true);
      _tracks = List.unmodifiable(_tracks.where((item) => item != current));
    } finally {
      _done();
    }
  }

  /// 校验文件头魔数，确认是真音频而非 JSON/HTML 错误页
  Future<bool> _looksLikeAudio(File file, String format) async {
    RandomAccessFile? raf;
    try {
      raf = await file.open();
      final head = await raf.read(12);
      if (head.length < 4) return false;
      bool eq(int i, List<int> sig) {
        if (head.length < i + sig.length) return false;
        for (var k = 0; k < sig.length; k++) {
          if (head[i + k] != sig[k]) return false;
        }
        return true;
      }

      switch (format) {
        case 'mp3':
          // ID3 标签 或 MPEG 帧同步头
          return eq(0, [0x49, 0x44, 0x33]) ||
              (head[0] == 0xFF && (head[1] & 0xE0) == 0xE0);
        case 'flac':
          return eq(0, [0x66, 0x4C, 0x61, 0x43]); // 'fLaC'
        case 'ogg':
        case 'opus':
          return eq(0, [0x4F, 0x67, 0x67, 0x53]); // 'OggS'
        case 'wav':
          return eq(0, [0x52, 0x49, 0x46, 0x46]); // 'RIFF'
        case 'm4a':
          return eq(4, [0x66, 0x74, 0x79, 0x70]); // 'ftyp'
        case 'aac':
          // ADTS 帧同步 或 MP4 容器
          return (head[0] == 0xFF && (head[1] & 0xF0) == 0xF0) ||
              eq(4, [0x66, 0x74, 0x79, 0x70]);
        default:
          return true; // 未知格式不过滤
      }
    } catch (_) {
      return false;
    } finally {
      await raf?.close();
    }
  }

  static Uri? _networkUri(String? value) {
    if (value == null || value.isEmpty) return null;
    final uri = Uri.tryParse(value.startsWith('//') ? 'https:$value' : value);
    if (uri == null ||
        !(uri.scheme == 'https' || uri.scheme == 'http') ||
        uri.host.isEmpty ||
        uri.userInfo.isNotEmpty) {
      return null;
    }
    return uri;
  }

  @override
  void dispose() {
    _disposed = true;
    _cancelToken?.cancel();
    _media.close(force: true);
    super.dispose();
  }
}
