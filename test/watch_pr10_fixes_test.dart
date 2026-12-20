// Copyright (c) 2025-2026 mjiutang
// SPDX-License-Identifier: MIT

import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_lyric/flutter_lyric.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ngskg_plus/models/playlist.dart';
import 'package:ngskg_plus/models/rank_entry.dart';
import 'package:ngskg_plus/models/song.dart';
import 'package:ngskg_plus/providers/liked_songs_provider.dart';
import 'package:ngskg_plus/providers/mixins.dart';
import 'package:ngskg_plus/providers/player_provider.dart';
import 'package:ngskg_plus/services/download_manager_service.dart';
import 'package:ngskg_plus/services/music_service.dart';
import 'package:ngskg_plus/services/offline_playlist_service.dart';
import 'package:ngskg_plus/services/playlist_download_service.dart';
import 'package:ngskg_plus/watch/screens/offline_playlists_screen.dart';
import 'package:ngskg_plus/watch/screens/player_screen.dart';
import 'package:ngskg_plus/watch/screens/rank_list_screen.dart';
import 'package:ngskg_plus/watch/screens/sleep_timer_screen.dart';
import 'package:ngskg_plus/watch/screens/theme_settings_screen.dart';
import 'package:ngskg_plus/watch/theme/watch_theme.dart';
import 'package:ngskg_plus/watch/theme/watch_theme_provider.dart';
import 'package:ngskg_plus/watch/utils/gesture_config.dart';
import 'package:ngskg_plus/watch/utils/rotary_input.dart';
import 'package:ngskg_plus/watch/widgets/watch_scroll_list.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:wear_plus/wear_plus.dart';

class _TestPlayer extends Fake
    with ChangeNotifier, SleepTimerMixin
    implements PlayerProvider {
  @override
  final Song currentSong = const Song(id: 1, name: '星光', artists: ['小夜']);
  @override
  List<Song> get playlist => [currentSong];
  @override
  int get currentIndex => 0;
  @override
  bool isPlaying = true;
  @override
  bool get isFmMode => false;
  @override
  PlayMode get playMode => PlayMode.sequential;
  @override
  double currentSpeed = 1.0;
  @override
  Duration get position => const Duration(seconds: 30);
  @override
  Duration get duration => const Duration(minutes: 3);
  @override
  double get progress => 30 / 180;
  @override
  Null get palette => null;
  @override
  String get resolvedQualityLabel => '标准';
  @override
  bool get isLoading => false;
  @override
  final lyricController = LyricController();

  double _volume = 0.5;
  @override
  double get volume => _volume;
  @override
  void setVolume(double value) {
    _volume = value.clamp(0.0, 1.0);
    notifyListeners();
  }

  @override
  void onSleepTimerExpired() {
    isPlaying = false;
  }

  @override
  void dispose() {
    disposeSleepTimer();
    lyricController.dispose();
    super.dispose();
  }
}

class _TestLikes extends Fake with ChangeNotifier implements LikedSongsProvider {
  @override
  Set<int> get likedIds => const {};
}

class _TestMusic extends Fake implements MusicService {
  @override
  Future<List<Song>> getRankAudios(
    int rankId, {
    int page = 1,
    int pageSize = 200,
    int? rankCid,
  }) async => const [
    Song(id: 1, name: '星光', artists: ['小夜'], hash: 'h1'),
    Song(id: 2, name: '微风', artists: ['山川'], hash: 'h2'),
  ];
}

class _BlockingDownloads extends DownloadManagerService {
  _BlockingDownloads(super.music, {super.documents});
  final gate = Completer<void>();

  @override
  Future<void> load({bool refresh = false}) async {}

  @override
  Future<List<DownloadVariant>> variantsFor(Song song) async => [
    DownloadVariant('128', song.hash ?? '', 1000),
  ];

  @override
  Future<DownloadedTrack> save(Song song, DownloadVariant variant) async {
    await gate.future;
    throw const FormatException('stop');
  }
}

void _setupViewport(
  WidgetTester tester, {
  required double side,
  ScreenShapeMode shape = ScreenShapeMode.round,
}) {
  tester.view.devicePixelRatio = 1;
  tester.view.physicalSize = Size.square(side);
  addTearDown(tester.view.resetDevicePixelRatio);
  addTearDown(tester.view.resetPhysicalSize);
  SharedPreferences.setMockInitialValues({});
  final messenger = tester.binding.defaultBinaryMessenger;
  messenger.setMockMethodCallHandler(
    const MethodChannel('wear'),
    (call) async => switch (call.method) {
      'getShape' => shape == ScreenShapeMode.square ? 'square' : 'round',
      'isAmbient' => false,
      _ => null,
    },
  );
  addTearDown(() => messenger.setMockMethodCallHandler(const MethodChannel('wear'), null));
  GestureConfig.instance.setScreenShape(shape);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('方向语义与音量/列表滚动', () {
    test('VOLUME_UP 映射到 clockwise，VOLUME_DOWN 映射到 counterClockwise', () {
      expect(
        rotaryDirectionForKey(LogicalKeyboardKey.audioVolumeUp),
        RotaryDirection.clockwise,
      );
      expect(
        rotaryDirectionForKey(LogicalKeyboardKey.audioVolumeDown),
        RotaryDirection.counterClockwise,
      );
      expect(
        rotaryDirectionForKey(LogicalKeyboardKey.arrowDown),
        RotaryDirection.clockwise,
      );
      expect(
        rotaryDirectionForKey(LogicalKeyboardKey.arrowUp),
        RotaryDirection.counterClockwise,
      );
      expect(rotaryDirectionFromFallback('clockwise'), RotaryDirection.clockwise);
      expect(
        rotaryDirectionFromFallback('counterClockwise'),
        RotaryDirection.counterClockwise,
      );
      expect(rotaryDirectionFromFallback('unmapped'), isNull);
    });

    testWidgets('播放主屏音量键方向与独立音量页滑块/加减按钮一致', (tester) async {
      _setupViewport(tester, side: 192);
      final messenger = tester.binding.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(
        const MethodChannel('flutter.wearable_rotary.channel'),
        (_) async => null,
      );
      messenger.setMockMethodCallHandler(
        const MethodChannel('com.mjiutang.ngskg/rotary_fallback'),
        (_) async => null,
      );
      addTearDown(
        () {
          messenger.setMockMethodCallHandler(
            const MethodChannel('flutter.wearable_rotary.channel'),
            null,
          );
          messenger.setMockMethodCallHandler(
            const MethodChannel('com.mjiutang.ngskg/rotary_fallback'),
            null,
          );
        },
      );
      final player = _TestPlayer();
      addTearDown(player.dispose);

      await tester.pumpWidget(
        MultiProvider(
          providers: [
            ChangeNotifierProvider<PlayerProvider>.value(value: player),
            ChangeNotifierProvider<LikedSongsProvider>(
              create: (_) => _TestLikes(),
            ),
          ],
          child: MaterialApp(
            theme: buildWatchTheme(WatchThemeProvider.defaultSeed),
            builder: (_, child) => WatchShape(builder: (_, _, _) => child!),
            home: const WatchPlayerScreen(),
          ),
        ),
      );
      await tester.pump();

      // 播放主屏收听音量键经 HardwareKeyboard → rotaryEvents
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 20)),
      );
      await tester.sendKeyDownEvent(LogicalKeyboardKey.audioVolumeUp);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.audioVolumeUp);
      await tester.pump();
      expect(player.volume, closeTo(0.54, 0.001));

      // 等 8ms 去重冷却过去后再发 VOLUME_DOWN
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 20)),
      );
      await tester.sendKeyDownEvent(LogicalKeyboardKey.audioVolumeDown);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.audioVolumeDown);
      await tester.pump();
      expect(player.volume, closeTo(0.50, 0.001));

      // 等待音量环隐藏后进入独立音量页验证 +/- 与滑块方向
      await tester.pump(const Duration(milliseconds: 1400));
      await tester.tap(find.byTooltip('更多操作'));
      await tester.pumpAndSettle();
      await tester.scrollUntilVisible(find.text('音量'), 60);
      await tester.tap(find.text('音量'));
      await tester.pumpAndSettle();

      await tester.tap(find.byTooltip('增大'));
      await tester.pump();
      expect(player.volume, closeTo(0.55, 0.001));
      await tester.tap(find.byTooltip('减小'));
      await tester.pump();
      expect(player.volume, closeTo(0.50, 0.001));
      final slider = tester.widget<Slider>(find.byType(Slider));
      slider.onChanged!(0.75);
      await tester.pump();
      expect(player.volume, closeTo(0.75, 0.001));
      expect(tester.takeException(), isNull);
    });

    testWidgets('WatchScrollList 收到顺时针事件向下滚动、逆时针向上滚动', (tester) async {
      _setupViewport(tester, side: 192);
      final messenger = tester.binding.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(
        const MethodChannel('flutter.wearable_rotary.channel'),
        (_) async => null,
      );
      messenger.setMockMethodCallHandler(
        const MethodChannel('com.mjiutang.ngskg/rotary_fallback'),
        (_) async => null,
      );
      addTearDown(() {
        messenger.setMockMethodCallHandler(
          const MethodChannel('flutter.wearable_rotary.channel'),
          null,
        );
        messenger.setMockMethodCallHandler(
          const MethodChannel('com.mjiutang.ngskg/rotary_fallback'),
          null,
        );
      });
      await GestureConfig.instance.setPlatformMode(PlatformMode.aosp);
      final controller = ScrollController();
      addTearDown(controller.dispose);
      await tester.pumpWidget(
        MaterialApp(
          theme: buildWatchTheme(WatchThemeProvider.defaultSeed),
          home: Scaffold(
            body: WatchScrollList(
              controller: controller,
              itemCount: 20,
              itemExtent: 52,
              itemBuilder: (_, i) => Text('Item $i'),
            ),
          ),
        ),
      );
      await tester.pump();
      expect(controller.offset, 0);

      // 冷却时间后发 arrowDown → 顺时针 → 向下滚动
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 20)),
      );
      await tester.sendKeyDownEvent(LogicalKeyboardKey.arrowDown);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.arrowDown);
      await tester.pump();
      final afterDown = controller.offset;
      expect(
        afterDown,
        greaterThan(0),
        reason: 'platform=${GestureConfig.instance.isWearOs} count=$rotaryEventCount src=$rotaryLastSource dir=$rotaryLastDirection max=${controller.position.maxScrollExtent}',
      );

      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 20)),
      );
      await tester.sendKeyDownEvent(LogicalKeyboardKey.arrowUp);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.arrowUp);
      await tester.pump();
      expect(controller.offset, lessThan(afterDown));
      expect(tester.takeException(), isNull);
    });
  });

  group('窄圆屏与方屏布局', () {
    for (final (label, side, shape) in [
      ('192dp 圆屏', 192.0, ScreenShapeMode.round),
      ('225dp 圆屏', 225.0, ScreenShapeMode.round),
      ('225dp 方屏', 225.0, ScreenShapeMode.square),
    ]) {
      testWidgets('空态与错误态内容水平居中 ($label)', (tester) async {
        _setupViewport(tester, side: side, shape: shape);
        final center = side / 2;
        for (final (label, notice) in [
          (
            '空态',
            const WatchCatalogNotice(
              '榜单里没有歌',
              icon: Icons.music_note_outlined,
            ),
          ),
          (
            '错误态',
            WatchCatalogNotice(
              '歌曲加载失败',
              icon: Icons.cloud_off_rounded,
              action: TextButton(
                onPressed: () {},
                child: const Text('重试'),
              ),
            ),
          ),
          (
            '登录提示',
            WatchCatalogNotice(
              '登录后查看歌单',
              icon: Icons.library_music_outlined,
              action: FilledButton(
                onPressed: () {},
                child: const Text('登录'),
              ),
            ),
          ),
        ]) {
          await tester.pumpWidget(
            MaterialApp(
              theme: buildWatchTheme(WatchThemeProvider.defaultSeed),
              home: Scaffold(
                body: Column(
                  children: [
                    const Text('标题'),
                    Expanded(child: notice),
                  ],
                ),
              ),
            ),
          );
          await tester.pumpAndSettle();
          final icon = find.descendant(
            of: find.byType(WatchCatalogNotice),
            matching: find.byType(Icon),
          );
          final rect = tester.getRect(icon);
          expect(
            rect.center.dx,
            closeTo(center, 0.5),
            reason: '$label 内容应水平居中于 $center，实际 ${rect.center.dx}',
          );
          expect(tester.takeException(), isNull);
        }
      });

      testWidgets('离线歌单详情无溢出 ($label)', (tester) async {
        _setupViewport(tester, side: side, shape: shape);
        final dir = Directory.systemTemp.createTempSync('watch-off-layout-');
        addTearDown(() => dir.deleteSync(recursive: true));
        final music = _TestMusic();
        final downloads = _BlockingDownloads(music, documents: () async => dir);
        addTearDown(downloads.dispose);
        final offline = OfflinePlaylistService(downloads);
        addTearDown(offline.dispose);
        await tester.runAsync(() async {
          await offline.register(
            const Playlist(id: 1, name: '离线测试', trackCount: 2),
            const [
              Song(id: 1, name: '星光', artists: ['小夜'], hash: 'h1'),
              Song(id: 2, name: '微风', artists: ['山川'], hash: 'h2'),
            ],
          );
        });
        final player = _TestPlayer();
        addTearDown(player.dispose);

        await tester.pumpWidget(
          MultiProvider(
            providers: [
              ChangeNotifierProvider<PlayerProvider>.value(value: player),
              ChangeNotifierProvider<DownloadManagerService>.value(
                value: downloads,
              ),
              ChangeNotifierProvider<OfflinePlaylistService>.value(
                value: offline,
              ),
            ],
            child: MaterialApp(
              theme: buildWatchTheme(WatchThemeProvider.defaultSeed),
              home: const WatchOfflinePlaylistSongsScreen(playlistKey: 'id_1'),
            ),
          ),
        );
        await tester.pumpAndSettle();
        expect(find.byTooltip('随机播放'), findsOneWidget);
        expect(find.byTooltip('播放全部'), findsOneWidget);
        expect(find.byTooltip('移除离线歌单'), findsOneWidget);
        expect(tester.takeException(), isNull);
      });

      testWidgets('榜单详情三态无溢出 ($label)', (tester) async {
        _setupViewport(tester, side: side, shape: shape);
        final dir = Directory.systemTemp.createTempSync('watch-rank-layout-');
        addTearDown(() => dir.deleteSync(recursive: true));
        final music = _TestMusic();
        final downloads = _BlockingDownloads(music, documents: () async => dir);
        addTearDown(downloads.dispose);
        final offline = OfflinePlaylistService(downloads);
        addTearDown(offline.dispose);
        final batch = PlaylistDownloadService(downloads, offline);
        addTearDown(batch.dispose);
        final player = _TestPlayer();
        addTearDown(player.dispose);

        await tester.pumpWidget(
          MultiProvider(
            providers: [
              ChangeNotifierProvider<PlayerProvider>.value(value: player),
              Provider<MusicService>.value(value: music),
              ChangeNotifierProvider<DownloadManagerService>.value(
                value: downloads,
              ),
              ChangeNotifierProvider<OfflinePlaylistService>.value(
                value: offline,
              ),
              ChangeNotifierProvider<PlaylistDownloadService>.value(
                value: batch,
              ),
            ],
            child: MaterialApp(
              theme: buildWatchTheme(WatchThemeProvider.defaultSeed),
              home: const WatchRankSongsScreen(
                rank: RankEntry(id: 7, name: '新歌榜'),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
        // 空闲
        expect(find.byTooltip('下载全部'), findsOneWidget);
        expect(tester.takeException(), isNull);

        const songs = [
          Song(id: 1, name: '星光', artists: ['小夜'], hash: 'h1'),
          Song(id: 2, name: '微风', artists: ['山川'], hash: 'h2'),
        ];
        // 当前下载中
        unawaited(
          batch.start(
            songs,
            '128',
            playlist: const Playlist(id: 1, name: '榜单A', trackCount: 2),
          ),
        );
        await tester.pump();
        expect(find.byTooltip('停止当前歌单'), findsOneWidget);
        expect(tester.takeException(), isNull);

        // 当前下载中 + 排队
        unawaited(
          batch.start(
            songs,
            '128',
            playlist: const Playlist(id: 2, name: '榜单B', trackCount: 2),
          ),
        );
        await tester.pump();
        expect(find.text('排队 1'), findsOneWidget);
        expect(find.byTooltip('清空排队'), findsOneWidget);
        expect(tester.takeException(), isNull);

        downloads.gate.complete();
        await tester.pumpAndSettle();
      });
    }
  });

  group('睡眠定时交互融合', () {
    testWidgets('选档→开始→重进不重置→取消回选档，支持播完这首和播完列表', (tester) async {
      _setupViewport(tester, side: 192);
      final player = _TestPlayer();
      addTearDown(player.dispose);

      Future<void> mountTimer() async {
        await tester.pumpWidget(
          ChangeNotifierProvider<PlayerProvider>.value(
            value: player,
            child: MaterialApp(
              key: UniqueKey(),
              theme: buildWatchTheme(WatchThemeProvider.defaultSeed),
              home: const WatchSleepTimerScreen(),
            ),
          ),
        );
        await tester.pump();
      }

      await mountTimer();
      expect(find.text('30 分钟'), findsOneWidget);
      await tester.tap(find.text('30 分钟'));
      await tester.pump();
      expect(find.text('已选 30 分钟'), findsOneWidget);
      expect(player.sleepMode, SleepTimerMode.off);

      await tester.tap(find.text('开始'));
      await tester.pump();
      expect(player.sleepMode, SleepTimerMode.timed);
      expect(find.text('取消定时'), findsOneWidget);
      expect(find.byType(CircularProgressIndicator), findsOneWidget);

      // 推进 5 秒后重新打开页面，倒计时不能被重置
      await tester.pump(const Duration(seconds: 5));
      await mountTimer();
      expect(find.text('取消定时'), findsOneWidget);
      final remaining = player.sleepTimerRemaining!;
      expect(remaining.inMinutes, lessThanOrEqualTo(29));
      expect(find.byType(CircularProgressIndicator), findsOneWidget);

      // 取消定时回到选档页
      await tester.tap(find.text('取消定时'));
      await tester.pump();
      expect(player.sleepMode, SleepTimerMode.off);
      expect(find.text('30 分钟'), findsOneWidget);

      // 播完这首
      await tester.scrollUntilVisible(find.text('播完这首'), 60);
      await tester.tap(find.text('播完这首'));
      await tester.pump();
      expect(player.sleepMode, SleepTimerMode.afterSong);
      await mountTimer();
      expect(find.text('这首结束后暂停'), findsOneWidget);
      await tester.tap(find.text('取消定时'));
      await tester.pump();
      expect(player.sleepMode, SleepTimerMode.off);

      // 播完列表
      await tester.scrollUntilVisible(find.text('播完列表'), 60);
      await tester.tap(find.text('播完列表'));
      await tester.pump();
      expect(player.sleepMode, SleepTimerMode.afterPlaylist);
      await mountTimer();
      expect(find.text('列表结束后暂停'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  });

  group('WatchThemeProvider 莫奈取色', () {
    test('默认开启莫奈取色，关闭后回退原主题色并持久化，重启保持', () async {
      SharedPreferences.setMockInitialValues({
        WatchThemeProvider.keyAccent: 'purple',
      });
      const monetColor = Color(0xFF12AB34);
      final theme = WatchThemeProvider(monetColorReader: () async => monetColor);
      await theme.init();
      expect(theme.useMonet, isTrue);
      expect(theme.monetSupported, isTrue);
      expect(theme.colorSeed, monetColor);
      expect(theme.baseColorSeed, WatchThemeProvider.presetColors['purple']);

      await theme.setUseMonet(false);
      expect(theme.useMonet, isFalse);
      expect(theme.colorSeed, WatchThemeProvider.presetColors['purple']);

      // 模拟重启
      final reloaded = WatchThemeProvider(
        monetColorReader: () async => monetColor,
      );
      await reloaded.init();
      expect(reloaded.useMonet, isFalse);
      expect(reloaded.colorSeed, WatchThemeProvider.presetColors['purple']);

      // 重新开启恢复动态色
      await reloaded.setUseMonet(true);
      expect(reloaded.colorSeed, monetColor);
    });

    test('系统不支持或取色失败时安全回退到自定义/预设色，且不丢失自定义色', () async {
      const custom = Color(0xFFE06C75);
      SharedPreferences.setMockInitialValues({
        WatchThemeProvider.keyAccent: 'custom',
        WatchThemeProvider.keyCustomColor: custom.toARGB32(),
      });
      final theme = WatchThemeProvider(
        monetColorReader: () async => throw PlatformException(code: 'no_monet'),
      );
      await theme.init();
      expect(theme.useMonet, isTrue);
      expect(theme.monetSupported, isFalse);
      expect(theme.customColor, custom);
      expect(theme.colorSeed, custom);
    });

    testWidgets('主题设置页展示莫奈开关、预设色和自定义色且 192dp 无溢出', (tester) async {
      _setupViewport(tester, side: 192);
      const custom = Color(0xFFE06C75);
      SharedPreferences.setMockInitialValues({
        WatchThemeProvider.keyAccent: 'custom',
        WatchThemeProvider.keyCustomColor: custom.toARGB32(),
      });
      final theme = WatchThemeProvider(
        monetColorReader: () async => const Color(0xFF12AB34),
      );
      await theme.init();

      await tester.pumpWidget(
        ChangeNotifierProvider<WatchThemeProvider>.value(
          value: theme,
          child: MaterialApp(
            theme: buildWatchTheme(theme.colorSeed),
            home: const WatchThemeSettingsScreen(),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('莫奈取色'), findsOneWidget);
      expect(find.text('使用系统配色'), findsOneWidget);
      expect(find.text('自定义色'), findsOneWidget);

      await tester.tap(find.byType(Switch));
      await tester.pump();
      expect(theme.useMonet, isFalse);
      expect(find.text('已关闭'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  });
}
