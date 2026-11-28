// Copyright (c) 2025-2026 mjiutang
// SPDX-License-Identifier: MIT

import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ngskg_plus/models/song.dart';
import 'package:ngskg_plus/models/song_comment.dart';
import 'package:ngskg_plus/models/song_mapper.dart';
import 'package:ngskg_plus/repositories/comment_repository.dart';
import 'package:ngskg_plus/services/api_exception.dart';
import 'package:ngskg_plus/services/song_comments_service.dart';
import 'package:ngskg_plus/watch/screens/song_comments_screen.dart';
import 'package:ngskg_plus/watch/theme/watch_theme.dart';
import 'package:wear_plus/wear_plus.dart';

const _songResponse = {
  'status': 1,
  'childrenid': '100285259',
  'count': 4274,
  'current_page': 1,
  'maxPage': 855,
  'list': [
    {
      'id': 1650568368,
      'content': '用很长的评论文字描述这首歌曲的记忆与感受，重复阅读也不会造成横向布局溢出。',
      'user_name': '听众',
      'user_pic': '',
      'addtime': '2023-12-28 02:43:51',
      'reply_num': 95,
      'user_id': 119370262,
      'like': {'count': 635},
    },
  ],
};

const _floorResponse = {
  'status': 1,
  'childrenid': '100285259',
  'comments_num': 95,
  'current_page': 1,
  'list': [
    {
      'id': 729832179,
      'content': '回复楼层',
      'user_name': '听众',
      'user_id': '119370262',
      'puser_id': '1',
      'is_reply': 1,
    },
  ],
};

void main() {
  group('评论响应解析', () {
    test('歌曲评论使用顶层 count 和 childrenid，并保留只读赞数', () {
      final page = SongCommentPage.fromMusicJson(_songResponse);
      expect((page.count, page.currentPage, page.maxPage), (4274, 1, 855));
      expect(page.specialChildId, '100285259');
      expect(page.comments.single.id, '1650568368');
      expect(page.comments.single.replyCount, 95);
      expect(page.comments.single.likeCount, 635);
    });

    test('楼层评论使用 comments_num 并容忍字符数字', () {
      final page = SongCommentPage.fromFloorJson(_floorResponse);
      expect(page.count, 95);
      expect(page.comments.single.isReply, isTrue);
      expect(page.comments.single.userId, '119370262');
    });

    test('解析嵌套 data 并拒绝坏条目，而不静默丢失', () {
      final page = SongCommentPage.fromMusicJson({
        'data': {..._songResponse},
      });
      expect(page.comments, hasLength(1));
      expect(
        () => SongCommentPage.fromMusicJson({
          'list': [null],
        }),
        throwsFormatException,
      );
    });
  });

  group('MixSongID', () {
    test('区分真实 MixSongID 与 Audioid / special_id', () {
      const searchResult = {
        'Audioid': 100285259,
        'ID': '302362878',
        'MixSongID': '302362878',
      };
      expect(SongMapper.readMixSongId(searchResult), 302362878);
      expect(
        SongMapper.readMixSongId({'audio_id': 100285259, 'special_id': 1}),
        isNull,
      );
      expect(SongMapper.fromKugouJson(searchResult)?.id, 100285259);
      expect(SongMapper.fromKugouJson(searchResult)?.mixSongId, 302362878);
      expect(
        SongMapper.fromTrackJson({
          'base': {'audio_id': 100285259, 'album_audio_id': '302362878'},
        })?.mixSongId,
        302362878,
      );
    });
  });

  group('评论 service', () {
    const song = Song(
      id: 100285259,
      mixSongId: 302362878,
      name: '出现又离开',
      artists: ['梁博'],
    );
    late List<(String, Map<String, dynamic>, Options)> reads;
    late List<(String, Map<String, dynamic>, Options)> writes;
    late SongCommentsService service;

    setUp(() {
      reads = [];
      writes = [];
      service = SongCommentsService(
        repository: CommentRepository(
          reader: (path, params, options) async {
            reads.add((path, params, options));
            return path.endsWith('/floor') ? _floorResponse : _songResponse;
          },
          writer: (path, data, options) async {
            writes.add((path, data, options));
            return {'status': 1, 'error_code': 0, 'data': {}};
          },
        ),
      );
    });

    test('评论和楼层请求分别使用真实 MixSongID 与 special_child_id', () async {
      await service.fetchComments(song.mixSongId!);
      final comment = SongCommentPage.fromMusicJson(
        _songResponse,
      ).comments.single;
      await service.fetchFloor(song, comment);
      expect(reads[0].$1, '/comment/music');
      expect(reads[0].$2['mixsongid'], 302362878);
      expect(reads[0].$3.extra, containsPair('silent', true));
      expect(reads[1].$1, '/comment/floor');
      expect(reads[1].$2['special_id'], '100285259');
      expect(reads[1].$2['tid'], comment.id);
    });

    test('评论发布 POST 只使用内容和 MixSongID，禁重试并静默', () async {
      await service.sendComment(song, '  好听  ');
      expect(writes.single.$1, '/comment/music/send');
      expect(writes.single.$2, {
        'mixsongid': 302362878,
        'name': '梁博 - 出现又离开',
        'content': '好听',
      });
      expect(writes.single.$3.extra, containsPair('noRetry', true));
      expect(writes.single.$3.extra, containsPair('silent', true));
    });

    test('校验发布者，非本人评论不允许删除', () async {
      final comment = SongComment.fromJson({
        'id': 1650568368,
        'content': '别人的评论',
        'user_id': 99,
        'user_name': '听众',
        'special_child_id': '100285259',
      });
      await expectLater(
        service.deleteOwnComment(song, comment, currentUserId: '1'),
        throwsStateError,
      );
      expect(writes, isEmpty);
    });

    test('楼中楼回复与本人删除分别使用顶层 tid 和楼层 ID', () async {
      final root = SongCommentPage.fromMusicJson(_songResponse).comments.single;
      final reply = SongCommentPage.fromFloorJson(
        _floorResponse,
      ).comments.single;
      await service.replyToComment(song, root, '回复内容', reply: reply);
      await service.deleteOwnComment(
        song,
        reply,
        currentUserId: reply.userId,
        parentCommentId: root.id,
      );
      expect(writes[0].$1, '/comment/floor/send');
      expect(writes[0].$2, containsPair('tid', root.id));
      expect(writes[0].$2, containsPair('pid', reply.id));
      expect(writes[1].$1, '/comment/music/del');
      expect(writes[1].$2, containsPair('tid', root.id));
      expect(writes[1].$2, containsPair('cid', reply.id));
      expect(writes[1].$2, containsPair('special_id', '100285259'));
    });

    test('未知写入结果会被标记，不会发起第二次写请求', () async {
      var attempts = 0;
      final uncertain = SongCommentsService(
        repository: CommentRepository(
          writer: (path, data, options) async {
            attempts++;
            throw const RequestOutcomeUnknownException();
          },
        ),
      );
      await expectLater(
        uncertain.sendComment(song, '测试评论'),
        throwsA(isA<CommentResultUnknown>()),
      );
      expect(attempts, 1);
    });
  });

  testWidgets('192dp/225dp 圆屏长评论不发生布局溢出', (tester) async {
    const wear = MethodChannel('wear');
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(
      wear,
      (call) async => switch (call.method) {
        'getShape' => 'round',
        'isAmbient' => false,
        _ => null,
      },
    );
    addTearDown(() => messenger.setMockMethodCallHandler(wear, null));
    for (final diameter in [192.0, 225.0]) {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = Size.square(diameter);
      final service = SongCommentsService(
        repository: CommentRepository(
          reader: (path, _, _) async =>
              path == '/comment/floor' ? _floorResponse : _songResponse,
        ),
      );
      await tester.pumpWidget(
        MaterialApp(
          darkTheme: buildWatchTheme(Colors.teal),
          themeMode: ThemeMode.dark,
          builder: (_, child) =>
              WatchShape(builder: (_, _, _) => ClipOval(child: child)),
          home: WatchSongCommentsScreen(
            song: const Song(
              id: 1,
              mixSongId: 302362878,
              name: '歌名',
              artists: ['歌手'],
            ),
            service: service,
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull, reason: 'diameter=$diameter');
      final content = find.textContaining('用很长的评论文字描述这首歌曲');
      await tester.ensureVisible(content);
      final summary = tester.widget<Text>(content);
      expect(summary.maxLines, isNotNull);
      await tester.tap(content);
      await tester.pumpAndSettle();
      expect(find.text('评论详情'), findsOneWidget);
      expect(tester.widget<Text>(content).maxLines, isNull);
      expect(tester.takeException(), isNull, reason: 'detail diameter=$diameter');
      await tester.pumpWidget(const SizedBox.shrink());
    }
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
  });
}
