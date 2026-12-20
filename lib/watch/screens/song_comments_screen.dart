// Copyright (c) 2025-2026 mjiutang
// SPDX-License-Identifier: MIT

import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../models/song.dart';
import '../../models/song_comment.dart';
import '../../providers/auth_provider.dart';
import '../../services/api_exception.dart';
import '../../services/song_comments_service.dart';
import '../utils/watch_layout.dart';
import '../widgets/watch_scaffold.dart';
import '../widgets/watch_scroll_list.dart';
import 'login_screen.dart';

class WatchSongCommentsScreen extends StatefulWidget {
  const WatchSongCommentsScreen({
    super.key,
    required this.song,
    required this.service,
  }) : _root = null;

  const WatchSongCommentsScreen._floor(
    this._root, {
    required this.song,
    required this.service,
  });

  final Song song;
  final SongCommentsService service;
  final SongComment? _root;

  @override
  State<WatchSongCommentsScreen> createState() =>
      _WatchSongCommentsScreenState();
}

class _WatchSongCommentsScreenState extends State<WatchSongCommentsScreen> {
  final _scroll = ScrollController();
  final _comments = <SongComment>[];
  bool _loading = false;
  bool _changed = false;
  int _nextPage = 1;
  int? _total;
  String? _loadError;

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void dispose() {
    _scroll.dispose();
    super.dispose();
  }

  Future<void> _load({bool refresh = false}) async {
    if (_loading || (widget.song.mixSongId ?? 0) <= 0) return;
    final root = widget._root;
    if (root != null && !_hasId(root.specialChildId)) return;
    final page = refresh ? 1 : _nextPage;
    if (page == 0) return;
    setState(() {
      _loading = true;
      _loadError = null;
      if (refresh) {
        _nextPage = 1;
        _total = null;
        _comments.clear();
      }
    });
    try {
      final result = root == null
          ? await widget.service.fetchComments(
              widget.song.mixSongId!,
              page: page,
            )
          : await widget.service.fetchFloor(widget.song, root, page: page);
      if (!mounted) return;
      final seen = {for (final item in _comments) item.id};
      setState(() {
        _comments.addAll(result.comments.where((item) => seen.add(item.id)));
        _total = result.count;
        _nextPage =
            result.comments.isNotEmpty && result.currentPage < result.maxPage
            ? page + 1
            : 0;
      });
    } catch (error) {
      if (!mounted) return;
      setState(() => _loadError = _errorText(error, '评论加载失败'));
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  Future<void> _openComment(SongComment comment) async {
    final root = widget._root;
    final changed = await Navigator.of(context).push<bool>(
      MaterialPageRoute(
        builder: (_) => root == null
            ? WatchSongCommentsScreen._floor(
                comment,
                song: widget.song,
                service: widget.service,
              )
            : _ReplyDetails(
                song: widget.song,
                service: widget.service,
                root: root,
                reply: comment,
              ),
      ),
    );
    if (mounted && changed == true) _refreshAfterWrite();
  }

  Future<void> _writeComment() async {
    final changed = await _compose(
      context,
      widget.song,
      widget.service,
      root: widget._root,
    );
    if (mounted && changed) _refreshAfterWrite();
  }

  void _refreshAfterWrite() {
    setState(() => _changed = true);
    if (_scroll.hasClients) _scroll.jumpTo(0);
    _load(refresh: true);
  }

  @override
  Widget build(BuildContext context) {
    final uid = context.select((AuthProvider? auth) => auth?.user?.userId);
    final root = widget._root;
    if ((widget.song.mixSongId ?? 0) <= 0) {
      return const WatchScaffold(body: WatchCatalogNotice('这首歌暂不支持评论'));
    }
    final canReply =
        root == null || (_hasId(root.id) && _hasId(root.specialChildId));
    return PopScope<bool>(
      canPop: !_changed || root == null,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop && _changed && root != null) {
          Navigator.of(context).pop(true);
        }
      },
      child: WatchScaffold(
        scrollController: _scroll,
        body: WatchScrollList(
          controller: _scroll,
          bottomPadding: 24,
          itemCount: _comments.length + 2,
          itemBuilder: (_, index) {
            if (index == 0) {
              return Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  WatchCatalogTitle(
                    root == null ? '歌曲评论' : '评论详情',
                    caption: _total == null
                        ? widget.song.name
                        : '${_total!} 条${root == null ? '评论' : '回复'}',
                  ),
                  if (root != null) _CommentCard(comment: root),
                  if (canReply)
                    _action(
                      uid == null
                          ? '登录后${root == null ? '评论' : '回复'}'
                          : root == null
                          ? '写评论'
                          : '回复楼主',
                      _loading ? null : _writeComment,
                    ),
                  if (root != null && _ownsComment(root, uid))
                    _action(
                      '删除评论',
                      _loading
                          ? null
                          : () async {
                              final removed = await _delete(
                                context,
                                widget.song,
                                widget.service,
                                root,
                              );
                              if (!mounted) return;
                              if (removed == true) {
                                Navigator.of(this.context).pop(true);
                              } else if (removed == null) {
                                _refreshAfterWrite();
                              }
                            },
                    ),
                ],
              );
            }
            if (index <= _comments.length) {
              final comment = _comments[index - 1];
              return _CommentCard(
                comment: comment,
                preview: true,
                onTap: _loading ? null : () => _openComment(comment),
              );
            }
            if (!canReply) return _notice('暂不支持回复这条评论');
            if (_loading) {
              return const Center(
                child: SizedBox.square(
                  dimension: 24,
                  child: CircularProgressIndicator(strokeWidth: 2),
                ),
              );
            }
            if (_loadError case final String error) {
              return Column(children: [_notice(error), _action('重试加载', _load)]);
            }
            if (_nextPage != 0) return Center(child: _action('加载更多', _load));
            if (_comments.isEmpty) {
              return _notice(root == null ? '还没有评论' : '还没有回复');
            }
            return _notice('已显示全部');
          },
        ),
      ),
    );
  }
}

class _ReplyDetails extends StatelessWidget {
  const _ReplyDetails({
    required this.song,
    required this.service,
    required this.root,
    required this.reply,
  });

  final Song song;
  final SongCommentsService service;
  final SongComment root;
  final SongComment reply;

  @override
  Widget build(BuildContext context) {
    final uid = context.select((AuthProvider? auth) => auth?.user?.userId);
    return WatchScaffold(
      body: WatchScrollList(
        bottomPadding: 24,
        itemCount: 1,
        itemBuilder: (_, _) => Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            const WatchCatalogTitle('回复详情'),
            _CommentCard(comment: reply),
            if (_hasId(reply.id) && _hasId(root.specialChildId))
              _action(uid == null ? '登录后回复' : '回复此人', () async {
                final changed = await _compose(
                  context,
                  song,
                  service,
                  root: root,
                  reply: reply,
                );
                if (context.mounted && changed) Navigator.of(context).pop(true);
              }),
            if (_ownsComment(reply, uid))
              _action('删除回复', () async {
                final removed = await _delete(
                  context,
                  song,
                  service,
                  reply,
                  parentId: root.id,
                );
                if (context.mounted && removed != false) {
                  Navigator.of(context).pop(true);
                }
              }),
          ],
        ),
      ),
    );
  }
}

class _CommentCard extends StatelessWidget {
  const _CommentCard({required this.comment, this.preview = false, this.onTap});

  final SongComment comment;
  final bool preview;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final layout = WatchLayout.of(context);
    final avatar = _avatarUri(comment.userPic);
    final date = comment.addTime.split(' ').first;
    return Padding(
      padding: const EdgeInsets.only(bottom: 4),
      child: Material(
        color: theme.colorScheme.surfaceContainerHigh,
        borderRadius: BorderRadius.circular(16),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: onTap,
          child: ConstrainedBox(
            constraints: const BoxConstraints(minHeight: 48),
            child: Padding(
              padding: const EdgeInsets.all(10),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      SizedBox.square(
                        dimension: 20,
                        child: ClipOval(
                          child: avatar == null
                              ? const Icon(Icons.person_rounded, size: 18)
                              : Image.network(
                                  avatar.toString(),
                                  fit: BoxFit.cover,
                                  errorBuilder: (_, _, _) => const Icon(
                                    Icons.person_rounded,
                                    size: 18,
                                  ),
                                ),
                        ),
                      ),
                      const SizedBox(width: 6),
                      Expanded(
                        child: Text(
                          comment.userName,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: theme.textTheme.labelMedium,
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 4),
                  Text(
                    comment.content.isEmpty ? '（无文字）' : comment.content,
                    softWrap: true,
                    maxLines: preview ? layout.pick(3, 4, 4) : null,
                    overflow: preview
                        ? TextOverflow.ellipsis
                        : TextOverflow.clip,
                    style: theme.textTheme.bodySmall,
                  ),
                  if (date.isNotEmpty ||
                      comment.likeCount > 0 ||
                      comment.replyCount > 0) ...[
                    const SizedBox(height: 5),
                    Text(
                      [
                        if (date.isNotEmpty) date,
                        if (comment.replyCount > 0 && !comment.isReply)
                          '${comment.replyCount} 回复',
                        if (comment.likeCount > 0) '${comment.likeCount} 赞',
                      ].join(' · '),
                      style: theme.textTheme.labelSmall?.copyWith(
                        color: theme.colorScheme.onSurfaceVariant,
                      ),
                    ),
                  ],
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  static Uri? _avatarUri(String? raw) {
    if (raw == null) return null;
    final url = raw.startsWith('//') ? 'https:$raw' : raw;
    final uri = Uri.tryParse(url.replaceAll('{size}', '165'));
    return uri != null &&
            uri.host.isNotEmpty &&
            (uri.scheme == 'http' || uri.scheme == 'https')
        ? uri.replace(scheme: 'https')
        : null;
  }
}

Future<bool> _compose(
  BuildContext context,
  Song song,
  SongCommentsService service, {
  SongComment? root,
  SongComment? reply,
}) async {
  if (context.read<AuthProvider?>()?.isLoggedIn != true) {
    await Navigator.of(
      context,
    ).push<void>(MaterialPageRoute(builder: (_) => const WatchLoginScreen()));
    return false;
  }
  return await Navigator.of(context).push<bool>(
        MaterialPageRoute(
          builder: (_) => _CommentWritePage(
            song: song,
            label: root == null ? '发布评论' : '发送回复',
            target: reply?.userName ?? root?.userName,
            submit: (text) => root == null
                ? service.sendComment(song, text)
                : service.replyToComment(song, root, text, reply: reply),
          ),
        ),
      ) ??
      false;
}

/// Returns false on cancel, true after deletion and null if the result is unknown.
Future<bool?> _delete(
  BuildContext context,
  Song song,
  SongCommentsService service,
  SongComment comment, {
  String? parentId,
}) async {
  final uid = context.read<AuthProvider?>()?.user?.userId;
  if (!_ownsComment(comment, uid)) return false;
  final result = await Navigator.of(context).push<bool>(
    MaterialPageRoute(
      builder: (_) => _CommentWritePage(
        song: song,
        label: '确认删除',
        deletion: true,
        submit: (_) {
          if (!context.mounted ||
              context.read<AuthProvider?>()?.user?.userId != uid) {
            throw const NeedLoginException();
          }
          return service.deleteOwnComment(
            song,
            comment,
            currentUserId: '$uid',
            parentCommentId: parentId,
          );
        },
      ),
    ),
  );
  return result == null
      ? false
      : result
      ? true
      : null;
}

class _CommentWritePage extends StatefulWidget {
  const _CommentWritePage({
    required this.song,
    required this.label,
    required this.submit,
    this.target,
    this.deletion = false,
  });

  final Song song;
  final String label;
  final String? target;
  final bool deletion;
  final Future<void> Function(String) submit;

  @override
  State<_CommentWritePage> createState() => _CommentWritePageState();
}

class _CommentWritePageState extends State<_CommentWritePage> {
  final _input = TextEditingController();
  bool _sending = false;
  bool _unknown = false;
  String? _error;

  @override
  void dispose() {
    _input.dispose();
    super.dispose();
  }

  Future<void> _send() async {
    if (_sending || _unknown) return;
    final text = _input.text.trim();
    if (!widget.deletion && text.isEmpty) return;
    if (context.read<AuthProvider?>()?.isLoggedIn != true) {
      setState(() => _error = '登录已失效，请重新登录');
      return;
    }
    FocusScope.of(context).unfocus();
    setState(() {
      _sending = true;
      _error = null;
    });
    try {
      await widget.submit(text);
      if (mounted) Navigator.of(context).pop(true);
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _unknown = error is CommentResultUnknown;
        _error = _errorText(error, '操作失败');
      });
    } finally {
      if (mounted) setState(() => _sending = false);
    }
  }

  void _leaveUnknown() => Navigator.of(context).pop(!widget.deletion);

  @override
  Widget build(BuildContext context) {
    final target = widget.target;
    return PopScope<bool>(
      canPop: !_sending && !_unknown,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop && _unknown) _leaveUnknown();
      },
      child: WatchScaffold(
        body: WatchScrollList(
          bottomPadding: 20,
          itemCount: 1,
          itemBuilder: (_, _) => Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              WatchCatalogTitle(
                widget.label,
                caption: target == null ? widget.song.name : '回复 $target',
              ),
              if (widget.deletion)
                _notice('删除后无法恢复')
              else
                TextField(
                  controller: _input,
                  enabled: !_sending && !_unknown,
                  minLines: 1,
                  maxLines: 3,
                  textCapitalization: TextCapitalization.sentences,
                  style: Theme.of(context).textTheme.bodyMedium,
                  decoration: const InputDecoration(
                    hintText: '输入内容',
                    constraints: BoxConstraints(minHeight: 48),
                    contentPadding: EdgeInsets.all(8),
                  ),
                  onChanged: (_) => setState(() {}),
                ),
              if (_error case final String error) _notice(error),
              if (_unknown)
                _action('返回查看', _leaveUnknown)
              else ...[
                _action(
                  _sending
                      ? '正在处理…'
                      : widget.deletion
                      ? '删除'
                      : '发布',
                  _sending || (!widget.deletion && _input.text.trim().isEmpty)
                      ? null
                      : _send,
                ),
                if (!_sending) _action('取消', () => Navigator.of(context).pop()),
              ],
            ],
          ),
        ),
      ),
    );
  }
}

Widget _action(String label, VoidCallback? action) => FilledButton.tonal(
  style: FilledButton.styleFrom(
    minimumSize: const Size(48, 48),
    tapTargetSize: MaterialTapTargetSize.padded,
    padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
  ),
  onPressed: action,
  child: Text(label, textAlign: TextAlign.center),
);

Widget _notice(String text) => Padding(
  padding: const EdgeInsets.symmetric(vertical: 8),
  child: Text(text, textAlign: TextAlign.center),
);

bool _hasId(String? id) => id != null && (int.tryParse(id) ?? 0) > 0;

bool _ownsComment(SongComment comment, int? uid) =>
    uid != null &&
    uid > 0 &&
    comment.userId == '$uid' &&
    _hasId(comment.id) &&
    _hasId(comment.specialChildId);

String _errorText(Object error, String fallback) => switch (error) {
  NeedLoginException() => '登录已失效，请重新登录',
  ApiException(:final message) => message,
  _ => fallback,
};
