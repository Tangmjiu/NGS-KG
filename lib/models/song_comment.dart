// Copyright (c) 2025-2026 mjiutang
// SPDX-License-Identifier: MIT

/// 一条歌曲评论或评论楼层。
class SongComment {
  const SongComment({
    required this.id,
    required this.content,
    required this.userId,
    required this.userName,
    required this.addTime,
    required this.replyCount,
    required this.likeCount,
    this.userPic,
    this.specialChildId,
    this.isReply = false,
    this.parentUserName,
    this.parentContent,
  });

  /// 评论 ID；楼层请求将顶层评论 ID 作为 `tid`。
  final String id;
  final String content;
  final String userId;
  final String userName;
  final String? userPic;
  final String addTime;
  final int replyCount;
  final int likeCount;
  final String? specialChildId;
  final bool isReply;
  final String? parentUserName;
  final String? parentContent;

  factory SongComment.fromJson(
    Map<String, dynamic> json, {
    String? fallbackSpecialChildId,
  }) {
    final like = _asStringKeyedMap(json['like']);
    final parentId = _asText(json['puser_id']);
    final explicitReply = _asInt(json['is_reply']);
    return SongComment(
      id: _asText(json['id']),
      content: _asText(json['content']),
      userId: _asText(json['user_id']),
      userName: _asText(json['user_name'], fallback: '酷狗用户'),
      userPic: _nullableText(json['user_pic']),
      addTime: _asText(json['addtime']),
      replyCount: _asInt(json['reply_num'] ?? json['comments_num']),
      likeCount: _asInt(like?['count'] ?? like?['likenum']),
      specialChildId: _nullableText(
        json['special_child_id'] ?? fallbackSpecialChildId,
      ),
      isReply: explicitReply != 0 || (parentId.isNotEmpty && parentId != '0'),
      parentUserName: _nullableText(json['puser_name']),
      parentContent: _nullableText(json['pcontent']),
    );
  }

  static Map<String, dynamic>? _asStringKeyedMap(Object? value) {
    if (value is Map<String, dynamic>) return value;
    if (value is Map) {
      return value.map((key, value) => MapEntry(key.toString(), value));
    }
    return null;
  }

  static String _asText(Object? value, {String fallback = ''}) {
    if (value == null) return fallback;
    final text = value.toString();
    return text.isEmpty ? fallback : text;
  }

  static String? _nullableText(Object? value) {
    if (value == null) return null;
    final text = value.toString();
    return text.isEmpty || text == '0' ? null : text;
  }

  static int _asInt(Object? value) {
    if (value is int) return value;
    if (value is num) return value.toInt();
    if (value is String) return int.tryParse(value) ?? 0;
    return 0;
  }
}

/// `/comment/music` 或 `/comment/floor` 返回的一页数据。
class SongCommentPage {
  const SongCommentPage({
    required this.comments,
    required this.count,
    required this.currentPage,
    required this.maxPage,
    required this.specialChildId,
  });

  final List<SongComment> comments;
  final int count;
  final int currentPage;
  final int maxPage;
  final String? specialChildId;

  factory SongCommentPage.fromMusicJson(
    Map<String, dynamic> response, {
    int pageSize = 30,
  }) => _fromJson(response, pageSize: pageSize, floor: false);

  factory SongCommentPage.fromFloorJson(
    Map<String, dynamic> response, {
    int pageSize = 30,
  }) => _fromJson(response, pageSize: pageSize, floor: true);

  static SongCommentPage _fromJson(
    Map<String, dynamic> response, {
    required int pageSize,
    required bool floor,
  }) {
    final body = _unwrap(response);
    final rawList = body['list'];
    if (rawList is! List) {
      throw const FormatException('评论响应缺少 list 列表');
    }
    final specialChildId = _textOrNull(body['childrenid']);
    final count = _int(body[floor ? 'comments_num' : 'count']);
    final currentPage = _int(body['current_page'], fallback: 1);
    final reportedMaxPage = _int(body['maxPage']);
    final maxPage = reportedMaxPage > 0
        ? reportedMaxPage
        : (count / pageSize).ceil().clamp(1, 1 << 31);
    final comments = <SongComment>[];
    for (final item in rawList) {
      final json = _stringKeyedMap(item);
      if (json == null) {
        throw const FormatException('评论列表中含有无效条目');
      }
      comments.add(
        SongComment.fromJson(json, fallbackSpecialChildId: specialChildId),
      );
    }
    return SongCommentPage(
      comments: List.unmodifiable(comments),
      count: count,
      currentPage: currentPage,
      maxPage: maxPage,
      specialChildId: specialChildId,
    );
  }

  static Map<String, dynamic> _unwrap(Map<String, dynamic> response) {
    if (response['list'] is List) return response;
    final data = response['data'];
    if (data is Map<String, dynamic>) return data;
    if (data is Map) return _stringKeyedMap(data)!;
    return response;
  }

  static Map<String, dynamic>? _stringKeyedMap(Object? value) {
    if (value is Map<String, dynamic>) return value;
    if (value is Map) {
      return value.map((key, value) => MapEntry(key.toString(), value));
    }
    return null;
  }

  static String? _textOrNull(Object? value) {
    if (value == null || value.toString().isEmpty || value.toString() == '0') {
      return null;
    }
    return value.toString();
  }

  static int _int(Object? value, {int fallback = 0}) {
    if (value is int) return value;
    if (value is num) return value.toInt();
    if (value is String) return int.tryParse(value) ?? fallback;
    return fallback;
  }
}
