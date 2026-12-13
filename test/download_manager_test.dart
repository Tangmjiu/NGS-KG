import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ngskg_plus/models/song.dart';
import 'package:ngskg_plus/services/download_manager_service.dart';
import 'package:ngskg_plus/services/music_service.dart';

// 20KB 合成 mp3：ID3 魔数 + 填充，满足 save() 的 16KB 下限与格式校验
final _audioBytes = Uint8List.fromList(<int>[
  0x49, 0x44, 0x33, 0x04, 0x00, 0x00, // 'ID3' + 版本/标志
  ...List<int>.filled(20 * 1024 - 6, 0),
]);
final _audioHash = md5.convert(_audioBytes).toString();
const _lrc = '[00:01.00]第一句';
const _song = Song(
  id: 123,
  mixSongId: 302362878,
  name: '测试歌曲',
  artists: ['测试歌手'],
  albumName: '测试专辑',
  albumCoverUrl: 'https://media.example/cover.png',
  duration: 219,
  hash: 'cccccccccccccccccccccccccccccccc',
);

Map<String, dynamic> _privilegeFixture() {
  Map<String, dynamic> quality(
    String name, {
    int privilege = 0,
    bool listenOnly = false,
  }) => {
    'quality': name,
    'hash': _audioHash,
    'size': _audioBytes.length,
    'exists': true,
    'obtainable': true,
    'free_listen': listenOnly,
    'need_vip': privilege != 0,
    'privilege': privilege,
  };
  return {
    'quality_vip': [
      {
        'qualities': [
          quality('128'),
          quality('320', privilege: 1),
          quality('flac', listenOnly: true),
        ],
      },
    ],
  };
}

class _Music extends Fake implements MusicService {
  Completer<SongUrl>? pendingUrl;
  final urlRequested = Completer<void>();

  @override
  Future<Map<String, dynamic>> getPrivilegeLite(String hash) async =>
      _privilegeFixture();

  @override
  Future<SongUrl> getSongUrl(int id, {String? hash, String? quality}) async {
    if (!urlRequested.isCompleted) urlRequested.complete();
    return pendingUrl?.future ??
        SongUrl(id: id, url: 'https://media.example/track.mp3');
  }

  @override
  Future<Map<String, dynamic>> searchLyricByHash(
    String hash, {
    String? keywords,
  }) async => {
    'candidates': [
      {'id': '123', 'accesskey': 'fixture'},
    ],
  };

  @override
  Future<Uint8List> fetchKrcContent(int lyricId, String accessKey) async =>
      Uint8List(0);

  @override
  Future<String> fetchLyricContent(int lyricId, String accessKey) async => _lrc;
}

class _MediaAdapter implements HttpClientAdapter {
  _MediaAdapter({this.corrupt = false});
  final bool corrupt;
  final requests = <String>[];

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    requests.add(options.uri.path);
    final cover = options.uri.path == '/cover.png';
    final bytes = cover
        ? base64Decode(
            'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8/x8AAwMCAO3SZhkAAAAASUVORK5CYII=',
          )
        : corrupt
        ? _audioBytes.sublist(0, 8)
        : _audioBytes;
    return ResponseBody.fromBytes(
      bytes,
      200,
      headers: {
        Headers.contentLengthHeader: ['${bytes.length}'],
        Headers.contentTypeHeader: [cover ? 'image/png' : 'audio/mpeg'],
      },
    );
  }

  @override
  void close({bool force = false}) {}
}

void main() {
  test('未登录/无权益隐藏会员档，VIP 账号才多列会员档', () {
    final anonymous = DownloadVariant.fromPrivilege(_privilegeFixture());
    // 320 需要会员，无权益时不显示；128 与免费试听档保留。
    expect(anonymous.map((option) => option.quality), ['flac', '128']);
    final vip = DownloadVariant.fromPrivilege(_privilegeFixture(), isVip: true);
    expect(vip.map((option) => option.quality), ['flac', '320', '128']);
  });

  test('重启后从本地恢复音频、资料、封面和歌词', () async {
    final root = await Directory.systemTemp.createTemp('watch-download-test-');
    addTearDown(() => root.delete(recursive: true));
    final media = _MediaAdapter();
    final manager = DownloadManagerService(
      _Music(),
      documents: () async => root,
      media: Dio()..httpClientAdapter = media,
    );
    addTearDown(manager.dispose);
    final variants = await manager.variantsFor(_song);
    final saved = await manager.save(
      _song,
      variants.firstWhere((v) => v.quality == '128'),
    );
    expect(media.requests, ['/track.mp3', '/cover.png']);
    final restored = DownloadManagerService(
      _Music(),
      documents: () async => root,
    );
    addTearDown(restored.dispose);
    await restored.load();
    final track = restored.tracks.single;
    final song = track.toSong();
    expect(track.quality, '128');
    expect(track.hasCover, isTrue);
    expect(track.hasLyrics, isTrue);
    expect(song.filePath, saved.toSong().filePath);
    expect(await File(song.filePath!).readAsBytes(), _audioBytes);
    expect(song.mixSongId, _song.mixSongId);
    expect(song.artistDisplay, _song.artistDisplay);
    expect(song.albumName, _song.albumName);
    expect(song.lyrics, _lrc);
    await restored.remove(track);
    await restored.load(refresh: true);
    expect(restored.tracks, isEmpty);
  });

  test('音频落盘后进度条状态清空，不必切换歌曲', () async {
    final root = await Directory.systemTemp.createTemp('watch-download-test-');
    addTearDown(() => root.delete(recursive: true));
    final manager = DownloadManagerService(
      _Music(),
      documents: () async => root,
      media: Dio()..httpClientAdapter = _MediaAdapter(),
    );
    addTearDown(manager.dispose);
    final variant = (await manager.variantsFor(
      _song,
    )).firstWhere((v) => v.quality == '128');
    final observed = <double?>[];
    var notifiedAfterAudio = false;
    manager.addListener(() {
      if (manager.tracks.isNotEmpty && !notifiedAfterAudio) {
        notifiedAfterAudio = true;
        observed.add(manager.progress);
      }
    });
    await manager.save(_song, variant);
    expect(notifiedAfterAudio, isTrue, reason: '音频写入后应当通知界面刷新');
    expect(observed.first, isNull, reason: '进度条应当在音频完成时立刻清掉');
    expect(manager.isBusy, isFalse);
    expect(manager.progress, isNull);
    expect(manager.activeTitle, isNull);
  });

  test('解析下载地址时不误报为保存封面和歌词', () async {
    final root = await Directory.systemTemp.createTemp('watch-download-phase-');
    addTearDown(() => root.delete(recursive: true));
    final music = _Music()..pendingUrl = Completer<SongUrl>();
    final manager = DownloadManagerService(
      music,
      documents: () async => root,
      media: Dio()..httpClientAdapter = _MediaAdapter(),
    );
    addTearDown(manager.dispose);
    final variant = (await manager.variantsFor(_song)).last;
    final phases = <bool>[];
    manager.addListener(() {
      if (manager.isBusy && manager.tracks.isEmpty) {
        phases.add(manager.isAttaching);
      }
    });
    final saving = manager.save(_song, variant);
    music.pendingUrl!.complete(
      const SongUrl(id: 123, url: 'https://media.example/track.mp3'),
    );
    await saving;
    expect(phases, isNotEmpty);
    expect(phases, everyElement(isFalse));
  });

  test('损坏下载扫描后可以重新下载同一音质', () async {
    final root = await Directory.systemTemp.createTemp(
      'watch-download-repair-',
    );
    addTearDown(() => root.delete(recursive: true));
    final manager = DownloadManagerService(
      _Music(),
      documents: () async => root,
      media: Dio()..httpClientAdapter = _MediaAdapter(),
    );
    addTearDown(manager.dispose);
    final variant = (await manager.variantsFor(_song)).last;
    final old = await manager.save(_song, variant);
    await File(old.toSong().filePath!).writeAsBytes(_audioBytes.sublist(0, 8));
    await manager.load(refresh: true);
    expect(manager.tracks, isEmpty);
    final repaired = await manager.save(_song, variant);
    expect(await File(repaired.toSong().filePath!).readAsBytes(), _audioBytes);
    expect(manager.tracks, hasLength(1));
  });

  test('刷新下载列表后旧详情仍能补封面歌词并删除下载', () async {
    final root = await Directory.systemTemp.createTemp(
      'watch-download-refresh-',
    );
    addTearDown(() => root.delete(recursive: true));
    final manager = DownloadManagerService(
      _Music(),
      documents: () async => root,
      media: Dio()..httpClientAdapter = _MediaAdapter(),
    );
    addTearDown(manager.dispose);
    final variant = (await manager.variantsFor(_song)).last;
    final old = await manager.save(_song, variant);
    await File('${old.directory.path}/cover.img').delete();
    await File('${old.directory.path}/lyrics.lrc').delete();
    await manager.load(refresh: true);
    expect(identical(old, manager.tracks.single), isFalse);
    await manager.fillAttachments(old);
    expect(manager.tracks.single.hasCover, isTrue);
    expect(manager.tracks.single.hasLyrics, isTrue);
    await manager.remove(old);
    expect(manager.tracks, isEmpty);
    expect(await old.directory.exists(), isFalse);
  });

  test('下载过程中刷新会等待文件提交完成', () async {
    final root = await Directory.systemTemp.createTemp('watch-download-scan-');
    addTearDown(() => root.delete(recursive: true));
    var documentReads = 0;
    final music = _Music()..pendingUrl = Completer<SongUrl>();
    final manager = DownloadManagerService(
      music,
      documents: () async {
        documentReads++;
        return root;
      },
      media: Dio()..httpClientAdapter = _MediaAdapter(),
    );
    addTearDown(manager.dispose);
    final variant = (await manager.variantsFor(_song)).last;
    final saving = manager.save(_song, variant);
    await music.urlRequested.future;
    final readsBeforeRefresh = documentReads;
    final refreshing = manager.load(refresh: true);
    final readsWhenRefreshStarted = documentReads;
    music.pendingUrl!.complete(
      const SongUrl(id: 123, url: 'https://media.example/track.mp3'),
    );
    await saving;
    await refreshing;
    expect(readsWhenRefreshStarted, readsBeforeRefresh);
    expect(manager.tracks, hasLength(1));
    expect(manager.loading, isFalse);
  });

  test('文件损坏后不继续标为已下载且可直接修复', () async {
    final root = await Directory.systemTemp.createTemp(
      'watch-download-repair-',
    );
    addTearDown(() => root.delete(recursive: true));
    final manager = DownloadManagerService(
      _Music(),
      documents: () async => root,
      media: Dio()..httpClientAdapter = _MediaAdapter(),
    );
    addTearDown(manager.dispose);
    final variant = (await manager.variantsFor(_song)).last;
    final old = await manager.save(_song, variant);
    await File(old.toSong().filePath!).delete();
    expect(manager.existing(_song, variant.quality), isNull);
    final repaired = await manager.save(_song, variant);
    expect(await File(repaired.toSong().filePath!).readAsBytes(), _audioBytes);
    expect(manager.tracks, hasLength(1));
  });

  test('坏编码歌词不使有效下载从列表消失', () async {
    final root = await Directory.systemTemp.createTemp(
      'watch-download-lyrics-',
    );
    addTearDown(() => root.delete(recursive: true));
    final manager = DownloadManagerService(
      _Music(),
      documents: () async => root,
      media: Dio()..httpClientAdapter = _MediaAdapter(),
    );
    addTearDown(manager.dispose);
    final variant = (await manager.variantsFor(_song)).last;
    final saved = await manager.save(_song, variant);
    await File('${saved.directory.path}/lyrics.lrc').writeAsBytes([0xff, 0xfe]);
    await manager.load(refresh: true);
    expect(manager.tracks, hasLength(1));
    expect(manager.tracks.single.toSong().lyrics, isNull);
  });

  test('音质文件校验不符时不会加入已下载', () async {
    final root = await Directory.systemTemp.createTemp('watch-download-test-');
    addTearDown(() => root.delete(recursive: true));
    final manager = DownloadManagerService(
      _Music(),
      documents: () async => root,
      media: Dio()..httpClientAdapter = _MediaAdapter(corrupt: true),
    );
    addTearDown(manager.dispose);
    final variants = await manager.variantsFor(_song);
    final variant = variants.firstWhere((v) => v.quality == '128');
    await expectLater(manager.save(_song, variant), throwsFormatException);
    await manager.load(refresh: true);
    expect(manager.tracks, isEmpty);
  });
}
