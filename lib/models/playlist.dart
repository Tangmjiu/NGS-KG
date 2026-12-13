import 'song.dart';
import 'song_mapper.dart';

class Playlist {
  final int id;
  final String name;
  final String? coverUrl;
  final String? description;
  final int trackCount;
  final List<Song>? songs;
  final String? globalCollectionId;
  final int? createUserId;

  /// 创建/添加时间（Unix 秒）。接口未提供时为 null，排序时回退接口顺序。
  final int? createTime;

  const Playlist({
    required this.id,
    required this.name,
    this.coverUrl,
    this.description,
    this.trackCount = 0,
    this.songs,
    this.globalCollectionId,
    this.createUserId,
    this.createTime,
  });

  factory Playlist.fromJson(Map<String, dynamic> json) {
    return Playlist(
      id: _toInt(json['specialid'] ?? json['id'] ?? json['listid'] ?? 0),
      name: (json['specialname'] ?? json['name'] ?? '') as String? ?? '',
      coverUrl: _fixCover(json['imgurl'] as String? ?? json['coverImgUrl'] as String? ?? json['pic'] as String?),
      description: json['intro'] as String? ?? json['description'] as String?,
      trackCount: _toInt(json['songcount'] ?? json['trackCount'] ?? json['count'] ?? 0),
      globalCollectionId: json['global_collection_id'] as String? ?? json['parent_global_collection_id'] as String?,
      createUserId: _toInt(json['list_create_userid'] ?? json['create_userid'] ?? json['suid'] ?? 0) != 0
          ? _toInt(json['list_create_userid'] ?? json['create_userid'] ?? json['suid'] ?? 0)
          : null,
      createTime: _parseTime(json),
    );
  }

  /// 兼容各种时间字段与格式（int 秒/毫秒、数字串、日期串）
  static int? _parseTime(Map<String, dynamic> json) {
    for (final key in const [
      'create_time',
      'createTime',
      'addtime',
      'add_time',
      'publish_time',
      'list_create_time',
      'uptime',
    ]) {
      final t = _toEpoch(json[key]);
      if (t != null) return t;
    }
    return null;
  }

  static int? _toEpoch(dynamic v) {
    if (v == null) return null;
    if (v is int) return v > 20000000000 ? v ~/ 1000 : v;
    if (v is num) {
      final i = v.toInt();
      return i > 20000000000 ? i ~/ 1000 : i;
    }
    if (v is String) {
      final n = int.tryParse(v);
      if (n != null && n > 0) return n > 20000000000 ? n ~/ 1000 : n;
      final d = DateTime.tryParse(v) ?? DateTime.tryParse(v.replaceFirst(' ', 'T'));
      if (d != null) return d.millisecondsSinceEpoch ~/ 1000;
    }
    return null;
  }

  static int _toInt(dynamic v) {
    if (v is int) return v;
    if (v is num) return v.toInt();
    if (v is String) return int.tryParse(v) ?? 0;
    return 0;
  }

  static String? _fixCover(String? url) {
    if (url == null || url.isEmpty) return null;
    if (url.contains('{size}')) {
      return url.replaceAll(RegExp(r'\{size\}'), '480');
    }
    if (!url.startsWith('http')) {
      return 'https:$url';
    }
    return url;
  }
}

class PlaylistDetail {
  final Playlist playlist;
  final List<Song> songs;

  const PlaylistDetail({required this.playlist, required this.songs});

  factory PlaylistDetail.fromJson(Map<String, dynamic> json) {
    final pl = Playlist.fromJson(json);
    List<Song> songList = [];
    final songsData = json['songs'] ?? json['info'] ?? json['list'];
    if (songsData is List) {
      songList = songsData
          .map((e) => SongMapper.fromTrackJson(e as Map<String, dynamic>))
          .whereType<Song>()
          .toList();
    }
    return PlaylistDetail(playlist: pl, songs: songList);
  }

  factory PlaylistDetail.fromKugouJson(Map<String, dynamic> json) {
    final pl = Playlist.fromJson(json);
    List<Song> songList = [];
    final songsData = json['lists'] ?? json['songs'] ?? json['info'] ?? json['list'] ?? json['plist'];
    if (songsData is List) {
      songList = songsData
          .map((e) => SongMapper.fromTrackJson(e as Map<String, dynamic>))
          .whereType<Song>()
          .toList();
    }
    return PlaylistDetail(playlist: pl, songs: songList);
  }
}
