// Copyright (c) 2025-2026 mjiutang
// SPDX-License-Identifier: MIT

import '../models/song.dart';
import '../models/song_comment.dart';
import '../repositories/comment_repository.dart';

export '../repositories/comment_repository.dart' show CommentResultUnknown;

/// 评论领域服务：限定歌曲评论池，并集中校验请求数据。
class SongCommentsService {
  SongCommentsService({CommentRepository? repository})
    : _repository = repository ?? const CommentRepository();

  final CommentRepository _repository;

  Future<SongCommentPage> fetchComments(
    int mixSongId, {
    int page = 1,
    int pageSize = 20,
  }) async {
    _validateId(mixSongId, 'MixSongID');
    _validatePage(page, pageSize);
    final response = await _repository.read('/comment/music', {
      'mixsongid': mixSongId,
      'page': page,
      'pagesize': pageSize,
      'show_classify': 0,
      'show_hotword_list': 0,
    });
    return SongCommentPage.fromMusicJson(response, pageSize: pageSize);
  }

  Future<SongCommentPage> fetchFloor(
    Song song,
    SongComment comment, {
    int page = 1,
    int pageSize = 20,
  }) async {
    final mixSongId = _requireMixSongId(song);
    final specialId = _requireSpecialChildId(comment);
    _validatePage(page, pageSize);
    final response = await _repository.read('/comment/floor', {
      'special_id': specialId,
      'mixsongid': mixSongId,
      'tid': comment.id,
      'page': page,
      'pagesize': pageSize,
    });
    return SongCommentPage.fromFloorJson(response, pageSize: pageSize);
  }

  /// 评论发送失败时结果会标记为未确认；上游没有任何自动重试。
  Future<void> sendComment(Song song, String content) async {
    final mixSongId = _requireMixSongId(song);
    final text = content.trim();
    if (text.isEmpty) throw ArgumentError('评论内容不能为空');
    await _repository.write('/comment/music/send', {
      'mixsongid': mixSongId,
      'name': _songName(song),
      'content': text,
    });
  }

  /// 回复顶层评论；未传 pid 时上游回复接口按顶层回复处理。
  Future<void> replyToComment(
    Song song,
    SongComment comment,
    String content, {
    SongComment? reply,
  }) async {
    final mixSongId = _requireMixSongId(song);
    final text = content.trim();
    if (text.isEmpty) throw ArgumentError('回复内容不能为空');
    await _repository.write('/comment/floor/send', {
      'special_id': _requireSpecialChildId(comment),
      'mixsongid': mixSongId,
      'tid': comment.id,
      'resource_type': 'song',
      'name': _songName(song),
      'content': text,
      if (reply != null) 'pid': reply.id,
      if (reply != null) 'reply_user_name': reply.userName,
      if (reply != null) 'reply_content': reply.content,
    });
  }

  /// 只允许删除明确属于当前用户的评论。
  Future<void> deleteOwnComment(
    Song song,
    SongComment comment, {
    required String currentUserId,
    String? parentCommentId,
  }) async {
    final userId = currentUserId.trim();
    if (userId.isEmpty || userId == '0' || comment.userId != userId) {
      throw StateError('只能删除当前账号发布的评论');
    }
    await _repository.write('/comment/music/del', {
      'mixsongid': _requireMixSongId(song),
      'cid': comment.id,
      'special_id': _requireSpecialChildId(comment),
      if (parentCommentId != null) 'tid': parentCommentId,
    });
  }

  static int _requireMixSongId(Song song) {
    final id = song.mixSongId;
    if (id == null || id <= 0) {
      throw ArgumentError('该歌曲缺少有效 MixSongID，不能获取或写入评论');
    }
    return id;
  }

  static String _requireSpecialChildId(SongComment comment) {
    final id = comment.specialChildId;
    if (id == null || id.isEmpty || id == '0') {
      throw const FormatException('缺少评论资源 special_child_id');
    }
    return id;
  }

  static void _validateId(int id, String name) {
    if (id <= 0) throw ArgumentError('$name 无效');
  }

  static void _validatePage(int page, int pageSize) {
    if (page < 1 || pageSize < 1 || pageSize > 100) {
      throw ArgumentError('评论页码或每页数量无效');
    }
  }

  static String _songName(Song song) =>
      song.artists.isEmpty || song.artists.first.isEmpty
      ? song.name
      : '${song.artists.first} - ${song.name}';
}
