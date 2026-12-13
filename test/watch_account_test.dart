import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ngskg_plus/models/concept_vip.dart';
import 'package:ngskg_plus/models/user.dart';
import 'package:ngskg_plus/providers/auth_provider.dart';
import 'package:ngskg_plus/services/api_client.dart';
import 'package:ngskg_plus/services/api_exception.dart';
import 'package:ngskg_plus/services/auth_service.dart';
import 'package:ngskg_plus/services/music_service.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _Documents extends PathProviderPlatform {
  _Documents(this.directory);
  final Directory directory;

  @override
  Future<String> getApplicationDocumentsPath() async => directory.path;
}

class _Adapter implements HttpClientAdapter {
  _Adapter(this.respond);
  final Future<ResponseBody> Function(RequestOptions) respond;

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) => respond(options);

  @override
  void close({bool force = false}) {}
}

class _MembershipMusic extends Fake implements MusicService {
  final requests = <Completer<ConceptVipSnapshot>>[];

  @override
  Future<ConceptVipSnapshot> getConceptVip() {
    final response = Completer<ConceptVipSnapshot>();
    requests.add(response);
    return response.future;
  }
}

ResponseBody _json(int status, Object body) => ResponseBody.fromString(
  jsonEncode(body),
  status,
  headers: {
    Headers.contentTypeHeader: [Headers.jsonContentType],
  },
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('认证失败', () {
    late ApiClient client;

    setUp(() {
      SharedPreferences.setMockInitialValues({});
      ApiClient.clearAuth();
      ApiClient.instance.reinitialize();
      client = ApiClient.instance;
    });

    tearDown(ApiClient.clearAuth);

    test('参数无效、风控、限流与嵌套文本不能作为会话失效证据', () {
      expect(
        ApiClient.isAuthFailure(502, {
          'error_code': 20010,
          'error': 'request params invalid',
        }),
        isFalse,
      );
      for (final code in [20010, 20028, 20006, 31136]) {
        expect(
          ApiClient.isAuthFailure(200, {'status': 0, 'error_code': code}),
          isFalse,
        );
      }
      expect(
        ApiClient.isAuthFailure(200, {
          'status': 1,
          'data': {'message': 'token expired'},
        }),
        isFalse,
      );
      expect(
        ApiClient.isAuthFailure(200, {
          'status': 0,
          'error_code': 20010,
          'error': '登录已过期，请重新登录',
        }),
        isTrue,
      );
    });

    test('当前已认证请求的 401 清除会话，匿名请求的 401 不清除', () async {
      ApiClient.setAuth('current', '42');
      final generation = ApiClient.authGeneration;
      client.dio.httpClientAdapter = _Adapter((_) async => _json(401, {}));
      await expectLater(
        client.get('/captcha/sent'),
        throwsA(isA<DioException>()),
      );
      expect(ApiClient.authGeneration, generation);
      expect(ApiClient.userId, '42');
      await expectLater(
        client.get('/user/detail'),
        throwsA(isA<NeedLoginException>()),
      );
      expect(ApiClient.userId, isNull);
    });

    test('旧会话回应 401 后，新会话仍有效', () async {
      final arrived = Completer<void>();
      final response = Completer<ResponseBody>();
      client.dio.httpClientAdapter = _Adapter((options) {
        expect(options.headers['Authorization'], contains('token=old'));
        arrived.complete();
        return response.future;
      });
      ApiClient.setAuth('old', '1');
      final request = client.get('/user/detail');
      final failure = expectLater(request, throwsA(isA<DioException>()));
      await arrived.future;
      ApiClient.setAuth('new', '2');
      response.complete(_json(401, {}));
      await failure;
      expect(ApiClient.userId, '2');
    });

    test('当前会话失效只提示一次并清除持久态', () async {
      final directory = await Directory.systemTemp.createTemp('watch-auth-');
      final old = PathProviderPlatform.instance;
      PathProviderPlatform.instance = _Documents(directory);
      final provider = AuthProvider(AuthService());
      addTearDown(() {
        provider.dispose();
        PathProviderPlatform.instance = old;
      });
      final file = File('${directory.path}/user.json');
      await provider.ready;
      await provider.loginWithQr(const User(userId: 42, token: 'saved'));
      expect(await file.exists(), isTrue);
      final session = provider.sessionGeneration!;
      final responses = List.generate(2, (_) => Completer<ResponseBody>());
      final bothArrived = Completer<void>();
      var count = 0;
      client.dio.httpClientAdapter = _Adapter((_) {
        final response = responses[count++];
        if (count == 2) bothArrived.complete();
        return response.future;
      });
      final first = expectLater(
        client.get('/user/detail', options: Options(extra: {'silent': true})),
        throwsA(isA<NeedLoginException>()),
      );
      final next = expectLater(
        client.get('/youth/union/vip'),
        throwsA(isA<DioException>()),
      );
      await bothArrived.future;
      responses[0].complete(
        _json(200, {'status': 0, 'message': 'token expired'}),
      );
      await first;
      responses[1].complete(_json(401, {}));
      await next;
      expect(provider.isLoggedIn, isFalse);
      expect(ApiClient.userId, isNull);
      expect(provider.consumeExpirationNotice(session), isTrue);
      expect(provider.consumeExpirationNotice(session), isFalse);
      await provider.persistenceSettled;
      expect(await file.exists(), isFalse);
    });

    test('POST 传递参数和 Options，网络失败只发送一次', () async {
      var calls = 0;
      client.dio.httpClientAdapter = _Adapter((request) async {
        calls++;
        expect(request.queryParameters, {'mixsongid': 123});
        expect(request.extra['silent'], isTrue);
        expect(request.method, 'POST');
        throw DioException(
          requestOptions: request,
          type: DioExceptionType.receiveTimeout,
        );
      });
      await expectLater(
        client.post(
          '/comment',
          params: {'mixsongid': 123},
          data: {'content': 'fixture'},
          options: Options(extra: const {'silent': true}),
        ),
        throwsA(isA<RequestOutcomeUnknownException>()),
      );
      expect(calls, 1);
    });
  });

  group('会员权益刷新等待', () {
    late Directory directory;
    late PathProviderPlatform originalDocuments;
    late _MembershipMusic music;
    late AuthProvider provider;
    const firstUser = User(userId: 41, token: 'first-session');
    const nextUser = User(userId: 42, token: 'next-session');
    const firstMembership = ConceptVipSnapshot(
      entitlements: [ConceptVip(productType: 'svip', isVip: true)],
    );
    const nextMembership = ConceptVipSnapshot(
      entitlements: [ConceptVip(productType: 'tvip', isVip: true)],
    );

    setUp(() async {
      SharedPreferences.setMockInitialValues({});
      ApiClient.clearAuth();
      directory = await Directory.systemTemp.createTemp('watch-membership-');
      originalDocuments = PathProviderPlatform.instance;
      PathProviderPlatform.instance = _Documents(directory);
      music = _MembershipMusic();
      provider = AuthProvider(AuthService(), musicService: music);
      await provider.ready;
    });

    tearDown(() async {
      provider.dispose();
      await provider.persistenceSettled;
      PathProviderPlatform.instance = originalDocuments;
      ApiClient.clearAuth();
      await directory.delete(recursive: true);
    });

    test('同会话共享刷新 Future，后续调用等待首次请求完成', () async {
      await provider.loginWithQr(firstUser);
      final first = provider.refreshMembership();
      final second = provider.refreshMembership();
      expect(identical(first, second), isTrue);
      expect(music.requests, hasLength(1));
      var completed = false;
      unawaited(second.then((_) => completed = true));
      await Future<void>.value();
      expect(completed, isFalse);
      expect(provider.membershipLoading, isTrue);
      expect(provider.conceptVipSnapshot, isNull);

      music.requests.single.complete(firstMembership);
      await Future.wait([first, second]);
      expect(completed, isTrue);
      expect(provider.conceptVipSnapshot, same(firstMembership));
      expect(provider.membershipLoading, isFalse);
      expect(provider.membershipFailed, isFalse);
    });

    for (final firstCompletesEarly in [true, false]) {
      test('切换账号后旧会话${firstCompletesEarly ? '先' : '后'}返回不污染新会话', () async {
        await provider.loginWithQr(firstUser);
        final oldRefresh = provider.refreshMembership();
        final oldGeneration = provider.sessionGeneration;
        await provider.loginWithQr(nextUser);
        final newRefresh = provider.refreshMembership();
        expect(provider.sessionGeneration, isNot(oldGeneration));
        expect(identical(oldRefresh, newRefresh), isFalse);
        expect(music.requests, hasLength(2));

        if (firstCompletesEarly) {
          music.requests.first.complete(firstMembership);
          await oldRefresh;
          expect(provider.conceptVipSnapshot, isNull);
          expect(provider.membershipLoading, isTrue);
          expect(provider.refreshMembership(), same(newRefresh));
        }
        music.requests.last.complete(nextMembership);
        await newRefresh;
        if (!firstCompletesEarly) {
          music.requests.first.complete(firstMembership);
          await oldRefresh;
        }
        expect(provider.user, nextUser);
        expect(provider.conceptVipSnapshot, same(nextMembership));
        expect(provider.membershipLoading, isFalse);
        expect(provider.membershipFailed, isFalse);
      });
    }

    test('登出后旧会话请求失败也不恢复会员状态', () async {
      await provider.loginWithQr(firstUser);
      final refresh = provider.refreshMembership();
      provider.logout();
      music.requests.single.completeError(StateError('旧会话失效'));
      await refresh;
      expect(provider.isLoggedIn, isFalse);
      expect(provider.conceptVipSnapshot, isNull);
      expect(provider.membershipLoading, isFalse);
      expect(provider.membershipFailed, isFalse);
      await provider.refreshMembership();
      expect(music.requests, hasLength(1));
    });
  });

  group('概念版会员权益', () {
    test('合并同产品的到期信息，并区分已过期的超级 VIP', () {
      final active = ConceptVipSnapshot.fromResponse({
        'status': 1,
        'data': {
          'product_type': 'svip',
          'is_vip': '1',
          'vip_expire_time': '2099-12-31 20:15:00',
          'busi_vip': [
            {'product_type': 'svip', 'is_vip': 1, 'vip_end_time': ''},
            {'product_type': 'tvip', 'is_vip': 0},
          ],
        },
      });
      expect(active.entitlements.first.expirationText, '到期 2099-12-31 20:15');
      expect(active.entitlements.last.expirationText, isNull);

      final missingDate = ConceptVipSnapshot.fromResponse({
        'data': {
          'busi_vip': [
            {'product_type': 'svip', 'is_vip': 1},
            {'product_type': 'tvip', 'is_vip': 1},
          ],
        },
      });
      expect(missingDate.needsExpirationDetails, isTrue);
      final withDetail = missingDate.withExpirationDetails({
        'product_type': 'svip',
        'vip_end_time': '2099-03-01 12:30:00',
      });
      expect(
        withDetail.entitlements.first.expirationText,
        '到期 2099-03-01 12:30',
      );
      expect(withDetail.entitlements.last.expirationText, isNull);

      final expired = ConceptVipSnapshot.fromResponse({
        'status': 1,
        'vip_type': 6,
        'is_vip': 1,
        'data': {'busi_vip': [], 'vip_end_time': '2020-01-01 08:30:00'},
      });
      expect(expired.hasSuperVip, isFalse);
      expect(expired.superVip?.status, ConceptVipStatus.expired);
      expect(expired.superVip?.expirationText, '已过期 · 2020-01-01 08:30');
    });

    test('每个产品独立判断，未知产品保留代号', () {
      final snapshot = ConceptVipSnapshot.fromResponse({
        'status': 1,
        'vip_type': 0,
        'is_vip': 0,
        'data': {
          'busi_vip': [
            {
              'product_type': 'svip',
              'is_vip': 1,
              'vip_end_time': '2099-12-31 01:02:03',
            },
            {
              'product_type': 'tvip',
              'is_vip': 0,
              'vip_end_time': '2020-01-01 01:02:03',
            },
            {'product_type': 'qvip', 'is_vip': 0},
            {'product_type': 'dvip', 'is_vip': '1'},
          ],
        },
      });
      expect(snapshot.entitlements.map((e) => e.displayName), [
        '概念版 VIP',
        '畅听 VIP',
        null,
        null,
      ]);
      expect(snapshot.entitlements.map((e) => e.status), [
        ConceptVipStatus.active,
        ConceptVipStatus.expired,
        ConceptVipStatus.notSubscribed,
        ConceptVipStatus.active,
      ]);
      expect(snapshot.entitlements.map((e) => e.productType), [
        'svip',
        'tvip',
        'qvip',
        'dvip',
      ]);
      expect(snapshot.hasSuperVip, isFalse);
      final upstreamSuperVip = ConceptVipSnapshot.fromResponse({
        'status': 1,
        'vip_type': 6,
        'is_vip': 1,
        'data': {'busi_vip': []},
      });
      expect(upstreamSuperVip.hasSuperVip, isTrue);
    });

    test('格式错误或业务失败与成功返回空数组有区别', () {
      expect(
        () => ConceptVipSnapshot.fromResponse({'status': 1}),
        throwsFormatException,
      );
      expect(
        () =>
            ConceptVipSnapshot.fromResponse({'status': 0, 'error_code': 20010}),
        throwsFormatException,
      );
      expect(
        ConceptVipSnapshot.fromResponse({
          'status': 1,
          'data': {'busi_vip': []},
        }).entitlements,
        isEmpty,
      );
    });
  });
}
