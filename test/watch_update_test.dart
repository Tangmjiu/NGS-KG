// Copyright (c) 2025-2026 mjiutang
// SPDX-License-Identifier: MIT

import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ngskg_plus/watch/screens/update_settings_screen.dart';
import 'package:ngskg_plus/watch/services/watch_update_service.dart';
import 'package:ngskg_plus/watch/theme/watch_theme.dart';
import 'package:ngskg_plus/watch/utils/gesture_config.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

List<Map<String, dynamic>> _fixtureReleases() => [
  {
    'tag_name': 'v1.8.0-preview-watch',
    'prerelease': true,
    'draft': false,
    'target_commitish': 'watch',
    'body': '手表预发布版本',
    'html_url':
        'https://github.com/Tangmjiu/NGS-KG/releases/tag/v1.8.0-preview-watch',
    'published_at': '2026-12-20T00:00:00Z',
    'assets': [
      {
        'name': 'ngskg-watch-preview.apk',
        'browser_download_url': 'https://example.com/watch-preview.apk',
      },
    ],
  },
  {
    'tag_name': 'v1.7.0-watch',
    'prerelease': false,
    'draft': false,
    'target_commitish': 'watch',
    'body': '手表正式版本',
    'html_url': 'https://github.com/Tangmjiu/NGS-KG/releases/tag/v1.7.0-watch',
    'published_at': '2026-12-19T00:00:00Z',
    'assets': [
      {
        'name': 'ngskg-watch-release.apk',
        'browser_download_url': 'https://example.com/watch-release.apk',
      },
    ],
  },
  {
    'tag_name': 'v9.0.0-phone',
    'prerelease': false,
    'draft': false,
    'target_commitish': 'main',
    'body': '手机版本，不应被选中',
    'html_url': 'https://example.com/phone',
    'published_at': '2026-12-21T00:00:00Z',
    'assets': const [],
  },
];

Future<void> _capture(WidgetTester tester, GlobalKey key, String name) async {
  final root = Platform.environment['WATCH_SCREENSHOTS'];
  if (root == null || root.isEmpty) return;
  await tester.pump();
  await tester.runAsync(() async {
    final boundary =
        key.currentContext!.findRenderObject()! as RenderRepaintBoundary;
    final image = await boundary.toImage(pixelRatio: 3);
    try {
      final data = (await image.toByteData(format: ui.ImageByteFormat.png))!;
      final dir = await Directory(
        '$root/${tester.view.physicalSize.width.toInt()}dp',
      ).create(recursive: true);
      await File('${dir.path}/$name.png').writeAsBytes(
        data.buffer.asUint8List(data.offsetInBytes, data.lengthInBytes),
      );
    } finally {
      image.dispose();
    }
  });
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(() async {
    final loader = FontLoader('Roboto');
    for (final weight in ['Regular', 'Medium', 'Bold', 'Light']) {
      loader.addFont(rootBundle.load('assets/fonts/HarmonyOS_Sans_$weight.ttf'));
    }
    await loader.load();
    await (FontLoader('MaterialIcons')
          ..addFont(rootBundle.load('fonts/MaterialIcons-Regular.otf')))
        .load();
  });

  group('WatchUpdateService', () {
    test('只选 watch 分支，默认同时包含预发布和正式版', () async {
      SharedPreferences.setMockInitialValues({});
      final service = WatchUpdateService(
        currentVersion: '1.6.0',
        releaseFetcher: () async => _fixtureReleases(),
      );
      await service.init();
      expect(service.includePrerelease, isTrue);
      expect(service.includeRelease, isTrue);
      await service.check();
      expect(service.status, WatchUpdateStatus.available);
      expect(service.latest?.tagName, 'v1.8.0-preview-watch');
      expect(service.latest?.targetCommitish, 'watch');
      expect(service.latest?.downloadUrl, contains('watch-preview.apk'));
    });

    test('只选正式版并在重启后保持，不能关闭最后一个渠道', () async {
      SharedPreferences.setMockInitialValues({});
      final service = WatchUpdateService(
        currentVersion: '1.6.0',
        releaseFetcher: () async => _fixtureReleases(),
      );
      await service.init();
      expect(await service.setIncludePrerelease(false), isTrue);
      expect(await service.setIncludeRelease(false), isFalse);
      await service.check();
      expect(service.latest?.tagName, 'v1.7.0-watch');

      final reloaded = WatchUpdateService(
        currentVersion: '1.6.0',
        releaseFetcher: () async => _fixtureReleases(),
      );
      await reloaded.init();
      expect(reloaded.includePrerelease, isFalse);
      expect(reloaded.includeRelease, isTrue);
      await reloaded.check();
      expect(reloaded.latest?.tagName, 'v1.7.0-watch');
    });

    test('当前版本已是最新时不提示更新', () async {
      SharedPreferences.setMockInitialValues({});
      final service = WatchUpdateService(
        currentVersion: '1.8.0',
        releaseFetcher: () async => _fixtureReleases(),
      );
      await service.check();
      expect(service.status, WatchUpdateStatus.upToDate);
      expect(service.latest, isNull);
    });
  });

  for (final side in [192.0, 225.0]) {
    testWidgets('更新设置页 ${side.toInt()}dp 截图与交互', (tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = Size.square(side);
      addTearDown(tester.view.resetDevicePixelRatio);
      addTearDown(tester.view.resetPhysicalSize);
      SharedPreferences.setMockInitialValues({});
      await GestureConfig.instance.setScreenShape(ScreenShapeMode.round);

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

      final service = WatchUpdateService(
        currentVersion: '1.6.0',
        releaseFetcher: () async => _fixtureReleases(),
      );
      await service.init();
      final boundary = GlobalKey();
      await tester.pumpWidget(
        ChangeNotifierProvider<WatchUpdateService>.value(
          value: service,
          child: MaterialApp(
            theme: buildWatchTheme(WatchUpdateServiceTestSeed.color),
            builder: (_, child) => RepaintBoundary(
              key: boundary,
              child: ColoredBox(color: Colors.black, child: child),
            ),
            home: const WatchUpdateSettingsScreen(),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('更新'), findsOneWidget);
      expect(find.text('预发布版'), findsOneWidget);
      expect(find.text('正式版'), findsOneWidget);
      expect(
        find.text('只检查 GitHub 的 watch 分支 Release。默认同时检查预发布版和正式版。'),
        findsOneWidget,
      );
      expect(tester.takeException(), isNull);
      await _capture(tester, boundary, 'update-settings-default');

      await tester.ensureVisible(find.text('检查更新'));
      await tester.tap(find.text('检查更新'));
      await tester.pumpAndSettle();
      expect(find.text('v1.8.0-preview-watch'), findsOneWidget);
      expect(find.text('打开下载'), findsOneWidget);
      expect(tester.takeException(), isNull);
      await tester.ensureVisible(find.text('打开下载'));
      await _capture(tester, boundary, 'update-settings-available');

      await tester.ensureVisible(find.byType(Switch).first);
      await tester.tap(find.byType(Switch).first);
      await tester.pump();
      expect(service.includePrerelease, isFalse);
      expect(find.text('预发布版'), findsOneWidget);
    });
  }
}

abstract final class WatchUpdateServiceTestSeed {
  static const color = Color(0xFF2CA1F4);
}
