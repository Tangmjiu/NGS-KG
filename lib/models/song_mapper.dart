import '../utils/logger.dart';
import 'song.dart';

class SongMapper {
  /// Kugou-style search results: OriSongName, SingerName, FileHash, Audioid
  static Song? fromKugouJson(Map<String, dynamic> json) {
    try {
      var cover = json['Image'] as String?;
      if (cover != null) {
        cover = cover.replaceAll('{size}', '480');
        if (cover.startsWith('//')) cover = 'https:$cover';
      }
      final fileHash = json['FileHash'] as String?;
      return Song(
        id: tryInt(json['Audioid'] ?? json['id']),
        mixSongId: readMixSongId(json),
        name:
            (json['OriSongName'] ?? json['SongName'] ?? json['name'] ?? '')
                as String,
        artists: [(json['SingerName'] ?? '') as String],
        albumName: json['AlbumName'] as String?,
        albumCoverUrl: cover,
        albumId: tryInt(json['AlbumID']),
        artistId: tryInt(json['SingerID']),
        duration: (json['Duration'] as int?) ?? 0,
        hash: fileHash,
        qualities: fileHash != null && fileHash.isNotEmpty
            ? {'128': fileHash}
            : null,
      );
    } catch (e, s) {
      Log.e('song_mapper', 'error', e, s);
      return null;
    }
  }

  /// Track detail results: audio_info hash_128/320/flac/high, relate_goods
  ///
  /// 同时兼容两种响应格式：
  /// - 扁平格式（playlist/track/all）：{ name, hash, cover, audio_id, timelen, ... }
  /// - 嵌套格式（album/songs）：{ base: { audio_name, author_name, audio_id },
  ///     audio_info: { hash, duration_128 }, album_info: { cover }, trans_param: { union_cover } }
  static Song? fromTrackJson(Map<String, dynamic> json) {
    try {
      // ── 扁平名称（兼容 playlist） ──
      String? rawName = json['name'] as String?;

      // ── 嵌套格式（album/songs）：从 base 中提取名称和歌手 ──
      final base = json['base'] as Map<String, dynamic>?;
      final nestedName = base?['audio_name'] as String?;
      final nestedArtist = base?['author_name'] as String?;
      if (rawName == null || rawName.isEmpty) {
        if (nestedName != null && nestedName.isNotEmpty) {
          rawName = nestedArtist != null && nestedArtist.isNotEmpty
              ? '$nestedArtist - $nestedName'
              : nestedName;
        }
      }
      rawName ??= '';
      final parts = rawName.split(' - ');

      // ── 封面：优先扁平字段，回退到 album_info / trans_param ──
      var cover =
          json['cover'] as String? ??
          json['album_cover'] as String? ??
          json['imgUrl'] as String? ??
          json['album_logo'] as String?;
      if (cover == null || cover.isEmpty) {
        final albumInfo = json['album_info'] as Map<String, dynamic>?;
        cover = albumInfo?['cover'] as String?;
      }
      if (cover == null || cover.isEmpty) {
        final transParam = json['trans_param'] as Map<String, dynamic>?;
        cover = transParam?['union_cover'] as String?;
      }
      if (cover != null) {
        cover = cover.replaceAll('{size}', '480');
        if (cover.startsWith('//')) cover = 'https:$cover';
      }

      // ── hash ──
      final q = <String, String>{};
      String? hash = json['hash'] as String?;
      // 扁平 hash 不存在时从 audio_info 取
      if (hash == null || hash.isEmpty) {
        final audioInfo = json['audio_info'] as Map<String, dynamic>?;
        hash =
            audioInfo?['hash'] as String? ?? audioInfo?['hash_128'] as String?;
      }
      if (hash != null && hash.isNotEmpty) q['128'] = hash;

      // ── 音质哈希（audio_info） ──
      final audioInfo = json['audio_info'];
      if (audioInfo is Map) {
        final fields = {
          '128': 'hash_128',
          '320': 'hash_320',
          'high': 'hash_high',
          'flac': 'hash_flac',
        };
        for (final entry in fields.entries) {
          final v = audioInfo[entry.value] as String?;
          if (v != null && v.isNotEmpty) q[entry.key] = v;
        }
        if (q.containsKey('flac') && !q.containsKey('high')) {
          q['high'] = q['flac']!;
        }
      }
      if (!q.containsKey('320')) {
        final relateGoods = json['relate_goods'];
        if (relateGoods is List) {
          for (final g in relateGoods) {
            if (g is Map) {
              final level = g['level'];
              final gh = g['hash'] as String?;
              if (gh != null && gh.isNotEmpty) {
                if (level == 4) {
                  q['320'] = gh;
                } else if (level == 5) {
                  q['flac'] = gh;
                } else if (!q.containsKey('128')) {
                  q['128'] = gh;
                }
              }
            }
          }
        }
      }

      // ── 歌手 ──
      String artist;
      if (parts.length > 1) {
        artist = parts[0];
      } else {
        artist =
            json['singername'] as String? ??
            json['artist'] as String? ??
            json['author'] as String? ??
            json['singer'] as String? ??
            nestedArtist ??
            '';
      }

      // ── 时长：优先扁平 timelen，回退到 audio_info.duration_128 ──
      int? timelen = json['timelen'] as int?;
      if (timelen == null || timelen <= 0) {
        final ai = json['audio_info'] as Map<String, dynamic>?;
        timelen = ai?['duration_128'] as int?;
      }
      timelen ??= 0;

      // ── album_id 回退到 base ──
      int? albumId = tryInt(json['album_id']);
      if (albumId == 0 && base != null) {
        albumId = tryInt(base['album_id']);
      }
      int? artistId = tryInt(json['author_id']);
      if (artistId == 0 && base != null) {
        artistId = tryInt(base['author_id']);
      }

      return Song(
        id: tryInt(json['audio_id'] ?? base?['audio_id'] ?? json['id']),
        mixSongId:
            readMixSongId(json) ?? (base == null ? null : readMixSongId(base)),
        name: parts.length > 1 ? parts.sublist(1).join(' - ') : rawName,
        artists: [artist],
        albumCoverUrl: cover,
        albumId: albumId,
        artistId: artistId,
        duration: timelen ~/ 1000,
        hash: hash,
        qualities: q.isNotEmpty ? q : null,
        fileId: tryInt(json['fileid']),
      );
    } catch (e, s) {
      Log.e('song_mapper', 'error', e, s);
      return null;
    }
  }

  /// Ranking list entries: audio_info hash_128/320/flac/high, trans_param union_cover
  static Song? fromRankJson(Map<String, dynamic> json) {
    try {
      var cover = json['trans_param'] is Map
          ? (json['trans_param'] as Map)['union_cover'] as String?
          : null;
      if (cover != null) {
        cover = cover.replaceAll('{size}', '480');
        if (cover.startsWith('//')) cover = 'https:$cover';
      }
      final rawName = json['songname'] as String? ?? '';
      final parts = rawName.split(' - ');
      String? hash;
      final q = <String, String>{};
      final audioInfo = json['audio_info'];
      if (audioInfo is Map) {
        final v128 = audioInfo['hash_128'] as String?;
        if (v128 != null && v128.isNotEmpty) {
          q['128'] = v128;
          hash = v128;
        }
        final v320 = audioInfo['hash_320'] as String?;
        if (v320 != null && v320.isNotEmpty) q['320'] = v320;
        final vFlac = audioInfo['hash_flac'] as String?;
        if (vFlac != null && vFlac.isNotEmpty) q['flac'] = vFlac;
        final vHigh = audioInfo['hash_high'] as String?;
        if (vHigh != null && vHigh.isNotEmpty) q['high'] = vHigh;
      }
      if (hash == null || hash.isEmpty) {
        final deprecated = json['deprecated'];
        if (deprecated is Map) hash = deprecated['hash'] as String?;
      }
      return Song(
        id: tryInt(json['audio_id'] ?? json['album_audio_id'] ?? 0),
        mixSongId: readMixSongId(json),
        name: parts.length > 1 ? parts.sublist(1).join(' - ') : rawName,
        artists: [json['author_name'] as String? ?? ''],
        albumCoverUrl: cover,
        albumId: tryInt(json['album_id']),
        artistId: tryInt(json['author_id']),
        duration: _durationFromAudioInfo(json['audio_info']),
        hash: hash,
        qualities: q.isNotEmpty ? q : null,
      );
    } catch (e, s) {
      Log.e('song_mapper', 'error', e, s);
      return null;
    }
  }

  /// 私人 FM 推荐结果映射（/personal/fm 专用）
  ///
  /// FM API 返回字段与常规歌曲接口不同：
  /// - name 在 songname / ori_audio_name
  /// - artist 在 author_name
  /// - 时长在 time_length（秒）
  /// - 封面在 trans_param.union_cover
  /// - rec_song_info.rec_desc / similar_desc / language 等推荐元数据
  static Song? fromFmJson(Map<String, dynamic> json) {
    try {
      // ── 名称 ──
      final rawName =
          (json['songname'] ?? json['ori_audio_name'] ?? '') as String;
      var parts = rawName.split(' - ');
      if (parts.length == 1 && rawName.contains('、')) {
        parts = ['', rawName];
      }

      // ── 歌手 ──
      final artist = parts.length > 1
          ? parts[0]
          : (json['author_name'] as String? ?? '');

      // ── 封面 ──
      var cover = json['cover'] as String? ?? json['imgUrl'] as String?;
      if (cover == null || cover.isEmpty) {
        final transParam = json['trans_param'] as Map<String, dynamic>?;
        cover = transParam?['union_cover'] as String?;
      }
      if (cover != null) {
        cover = cover.replaceAll('{size}', '480');
        if (cover.startsWith('//')) cover = 'https:$cover';
      }

      // ── hash 与音质映射 ──
      final q = <String, String>{};
      String? hash = json['hash'] as String?;
      if (hash != null && hash.isNotEmpty) q['128'] = hash;

      // 逐级读取各音质 hash（FM 响应直接带 hash_128/320/flac）
      for (final entry in _qualityFields.entries) {
        final v = json[entry.value] as String?;
        if (v != null && v.isNotEmpty) q[entry.key] = v;
      }

      // 从 relate_goods 补充音质
      final relateGoods = json['relate_goods'] as List<dynamic>?;
      if (relateGoods != null && q.length < 2) {
        for (final g in relateGoods) {
          if (g is Map) {
            final level = g['level'];
            final gh = g['hash'] as String?;
            if (gh != null && gh.isNotEmpty) {
              if (level == 4 && !q.containsKey('320')) q['320'] = gh;
              if (level == 5 && !q.containsKey('flac')) q['flac'] = gh;
              if (level == 6 && !q.containsKey('high')) q['high'] = gh;
            }
          }
        }
      }

      if (!q.containsKey('320')) {
        final v = json['hash_320'] as String?;
        if (v != null && v.isNotEmpty) q['320'] = v;
      }

      // ── 时长 ──
      int duration = safeInt(json['time_length']) ?? 0;
      if (duration <= 0) {
        duration = safeInt(json['timelength_320']) ?? 0;
      }
      if (duration <= 0) {
        duration = safeInt(json['timelength']) ?? 0;
        if (duration > 1000) duration = duration ~/ 1000; // 毫秒转秒
      }

      // ── ID ──
      final mixSongId = readMixSongId(json);
      final id =
          mixSongId ??
          safeInt(json['songid']) ??
          safeInt(json['audio_id']) ??
          safeInt(json['id']) ??
          0;

      // ── artistId ──
      int? artistId;
      final singerInfo = json['singerinfo'] as List<dynamic>?;
      if (singerInfo != null && singerInfo.isNotEmpty) {
        final first = singerInfo.first as Map<String, dynamic>?;
        artistId = safeInt(first?['id']);
      }

      // ── FM 元数据 ──
      final recInfo = json['rec_song_info'] as Map<String, dynamic>?;

      return Song(
        id: id,
        mixSongId: mixSongId,
        name: parts.length > 1 ? parts.sublist(1).join(' - ') : rawName,
        artists: [artist],
        albumName: json['album_name'] as String?,
        albumCoverUrl: cover,
        duration: duration,
        hash: hash,
        qualities: q.isNotEmpty ? q : null,
        albumId: safeInt(json['album_id']) ?? 0,
        artistId: artistId,
        fileId: safeInt(json['scid']),
        recDesc: recInfo?['rec_desc'] as String?,
        language: json['language'] as String?,
        similarDesc: recInfo?['similar_desc'] as String?,
        relateGoods: relateGoods
            ?.map((e) => e as Map<String, dynamic>)
            .toList(),
      );
    } catch (e, s) {
      Log.e('song_mapper', 'fromFmJson error', e, s);
      return null;
    }
  }

  /// 只接受接口明确标注的 MixSongID（专辑音频 ID）。
  static int? readMixSongId(Map<String, dynamic> json) {
    for (final field in const [
      'MixSongID',
      'mixsongid',
      'album_audio_id',
      'mixSongId',
      'mix_song_id',
    ]) {
      final id = switch (json[field]) {
        final int value => value,
        final String value => int.tryParse(value.trim()),
        final double value
            when value.isFinite && value == value.truncateToDouble() =>
          value.toInt(),
        _ => null,
      };
      if (id != null && id > 0) return id;
    }
    return null;
  }

  /// 音质 hash 字段映射表
  static const Map<String, String> _qualityFields = {
    '128': 'hash_128',
    '320': 'hash_320',
    'flac': 'hash_flac',
    'high': 'hash_high',
  };

  /// 安全解析 int?，兼容 String 和 num 类型
  /// 返回 null 当值为 null 或无法解析时。
  static int? safeInt(dynamic v) {
    if (v is int) return v;
    if (v is String) return int.tryParse(v);
    if (v is num) return v.toInt();
    return null;
  }

  /// 安全解析 int，兼容 String 和 num 类型
  /// 返回 0 当值为 null 或无法解析时。
  static int tryInt(dynamic v) {
    if (v is int) return v;
    if (v is String) return int.tryParse(v) ?? 0;
    if (v is num) return v.toInt();
    return 0;
  }

  static int _durationFromAudioInfo(dynamic audioInfo) {
    if (audioInfo is Map) {
      final d = audioInfo['duration_128'];
      if (d is int) return d ~/ 1000;
      if (d is double) return (d / 1000).round();
    }
    return 0;
  }
}
