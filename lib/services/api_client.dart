import 'dart:async';

import 'package:cookie_jar/cookie_jar.dart';
import 'package:dio/dio.dart';
import 'package:dio_cookie_manager/dio_cookie_manager.dart';

import '../models/device_info.dart';
import '../utils/constants.dart';
import '../utils/logger.dart';
import 'api_config.dart';
import 'api_exception.dart';
import 'cache_interceptor.dart';
import 'device_service.dart';

const _requestGeneration = '_ngsAuthGeneration';
const _appliedCredentials = '_ngsAppliedCredentials';

class _AuthInterceptor extends Interceptor {
  static const _anonymousPaths = {'/captcha/sent', '/register/dev', '/login'};

  @override
  void onRequest(
    RequestOptions options,
    RequestInterceptorHandler handler,
  ) async {
    final path = Uri.parse(options.path);
    if (options.extra['noAuth'] == true ||
        path.hasScheme ||
        path.hasAuthority) {
      return handler.next(options);
    }
    final anonymous =
        _anonymousPaths.contains(path.path) || path.path.startsWith('/login/');

    final generation = options.extra.putIfAbsent(
      _requestGeneration,
      () => ApiClient.authGeneration,
    );
    final jar = ApiClient._cookieJars.putIfAbsent(
      ApiClient.authGeneration,
      CookieJar.new,
    );
    options.extra[_SessionCookieInterceptor._jarKey] = jar;
    final token = anonymous ? null : ApiClient._authToken;
    final userId = anonymous ? null : ApiClient.userId;
    DeviceInfo? device;
    try {
      device = await DeviceService.instance.getDeviceInfo();
    } catch (_) {
      // 设备信息暂不可用时，仍可携带本会话的认证头。
    }
    final cookies = options.queryParameters['cookie'];
    final explicitCookieToken = cookies is String
        ? RegExp(r'(?:^|;\s*)token=([^;]+)').firstMatch(cookies)?.group(1)
        : null;
    if (!anonymous &&
        (generation != ApiClient.authGeneration ||
            (explicitCookieToken != null && token != explicitCookieToken))) {
      return handler.reject(
        DioException(
          requestOptions: options,
          type: DioExceptionType.cancel,
          message: '请求所属会话已切换',
        ),
      );
    }

    final parts = <String>[
      if (token != null && token.isNotEmpty) 'token=$token',
      if (userId != null && userId.isNotEmpty) 'userid=$userId',
      if (device != null && device.isValid) ...[
        'dfid=${device.dfid}',
        if (device.mid.isNotEmpty) 'KUGOU_API_MID=${device.mid}',
        if (device.guid.isNotEmpty) 'KUGOU_API_GUID=${device.guid}',
        if (device.serverDev.isNotEmpty) 'KUGOU_API_DEV=${device.serverDev}',
        if (device.mac.isNotEmpty) 'KUGOU_API_MAC=${device.mac}',
      ],
    ];
    if (parts.isNotEmpty) options.headers['Authorization'] = parts.join(';');
    options.extra[_appliedCredentials] =
        token != null &&
        token.isNotEmpty &&
        userId != null &&
        userId.isNotEmpty;
    handler.next(options);
  }

  @override
  void onResponse(Response response, ResponseInterceptorHandler handler) {
    if (_maybeExpire(response)) {
      return handler.reject(_needLogin(response));
    }
    handler.next(response);
  }

  @override
  void onError(DioException error, ErrorInterceptorHandler handler) {
    final response = error.response;
    if (response != null && _maybeExpire(response)) {
      return handler.next(_needLogin(response));
    }
    handler.next(error);
  }

  static bool _maybeExpire(Response response) {
    final extra = response.requestOptions.extra;
    final generation = extra[_requestGeneration];
    return extra[_appliedCredentials] == true &&
        generation is int &&
        generation == ApiClient.authGeneration &&
        ApiClient.isAuthFailure(response.statusCode, response.data) &&
        ApiClient._expire(generation);
  }

  static DioException _needLogin(Response response) => DioException(
    requestOptions: response.requestOptions,
    response: response,
    type: DioExceptionType.badResponse,
    error: const NeedLoginException(),
    message: '登录已过期，请重新登录',
  );
}

class _RetryInterceptor extends Interceptor {
  _RetryInterceptor(this._dio);
  final Dio _dio;

  @override
  void onError(DioException error, ErrorInterceptorHandler handler) async {
    final options = error.requestOptions;
    final method = options.method.toUpperCase();
    final retries = options.extra['_retryCount'] as int? ?? 0;
    if ((method != 'GET' && method != 'HEAD') ||
        options.extra['noRetry'] == true ||
        retries >= 2 ||
        !ApiClient._isNetworkError(error)) {
      return handler.next(error);
    }
    await Future<void>.delayed(Duration(seconds: retries + 1));
    try {
      final response = await _dio.fetch<dynamic>(
        options.copyWith(extra: {...options.extra, '_retryCount': retries + 1}),
      );
      handler.resolve(response);
    } on DioException catch (retryError) {
      handler.next(retryError);
    }
  }
}

class _SessionCookieInterceptor extends Interceptor {
  static const _jarKey = '_ngsSessionCookieJar';

  @override
  void onRequest(RequestOptions options, RequestInterceptorHandler handler) {
    final existing = options.extra[_jarKey];
    final jar = existing is CookieJar
        ? existing
        : ApiClient._cookieJars.putIfAbsent(
            ApiClient.authGeneration,
            CookieJar.new,
          );
    options.extra[_jarKey] = jar;
    unawaited(
      CookieManager(
        jar,
        ignoreInvalidCookies: true,
      ).onRequest(options, handler),
    );
  }

  @override
  void onResponse(Response response, ResponseInterceptorHandler handler) {
    final jar = response.requestOptions.extra[_jarKey] as CookieJar?;
    if (jar == null) return handler.next(response);
    unawaited(
      CookieManager(
        jar,
        ignoreInvalidCookies: true,
      ).onResponse(response, handler),
    );
  }

  @override
  void onError(DioException error, ErrorInterceptorHandler handler) {
    final jar = error.requestOptions.extra[_jarKey] as CookieJar?;
    if (jar == null || error.error is NeedLoginException) {
      return handler.next(error);
    }
    unawaited(
      CookieManager(jar, ignoreInvalidCookies: true).onError(error, handler),
    );
  }
}

class _ApiErrorLogger extends Interceptor {
  @override
  void onError(DioException error, ErrorInterceptorHandler handler) {
    if (error.requestOptions.extra['silent'] != true &&
        error.type != DioExceptionType.cancel &&
        error.error is! NeedLoginException) {
      // 日志不记录可能含有凭证的查询参数、响应体或原始异常。
      final path = error.requestOptions.uri.path;
      Log.w(
        'ApiClient',
        '${error.requestOptions.method} $path 请求失败 '
            '(${error.response?.statusCode ?? error.type.name})',
      );
    }
    handler.next(error);
  }
}

class _DynamicBaseUrlInterceptor extends Interceptor {
  @override
  void onRequest(
    RequestOptions options,
    RequestInterceptorHandler handler,
  ) async {
    if (options.baseUrl.isNotEmpty && options.extra['_baseUrlSet'] != true) {
      try {
        options.baseUrl = await ApiConfig.instance.getBaseUrl();
        options.extra['_baseUrlSet'] = true;
      } catch (_) {}
    }
    handler.next(options);
  }
}

class ApiClient {
  static ApiClient? _instance;
  late final Dio _dio;
  static final Map<int, CookieJar> _cookieJars = <int, CookieJar>{};

  static String? _authToken;
  static String? _authUserId;
  static String? _dfid;
  static int _authGeneration = 0;
  static final _expiredSessions = StreamController<int>.broadcast(sync: true);

  static int get authGeneration => _authGeneration;
  static Stream<int> get expiredSessions => _expiredSessions.stream;

  static void setAuth(String? token, String? userId) {
    final previousGeneration = _authGeneration;
    _authGeneration++;
    _authToken = token;
    _authUserId = userId;
    // Response callbacks retain a reference to the old jar. A new login gets
    // its own generation-scoped cookie store and cannot read those cookies.
    _cookieJars.remove(previousGeneration);
  }

  static void clearAuth() => setAuth(null, null);

  static bool _expire(int generation) {
    if (generation != _authGeneration || _authToken == null) return false;
    clearAuth();
    _expiredSessions.add(generation);
    return true;
  }

  static void setDfid(String? dfid) => _dfid = dfid;
  static String? get dfid => _dfid;
  static String? get userId => _authUserId;

  static final _authErrorMessage = RegExp(
    r'^(?:请(?:先)?登录|未登录|尚未登录|需要登录(?:认证)?|登录(?:状态)?(?:已)?(?:失效|过期)|(?:认证|授权|令牌|token|session)(?:已)?(?:失效|过期|无效)|(?:invalid|expired) (?:access )?(?:token|session)|(?:access )?(?:token|session) (?:is )?(?:invalid|expired)|(?:login|authentication|authorization) (?:has )?(?:expired|invalid)|user (?:is )?not (?:logged|authenticated)|not logged in|unauthorized|authentication required)(?:[，,。.!！:：\s]*(?:请(?:重新)?登录|please (?:log|sign) in(?: again)?))?[。.!！]?$',
    caseSensitive: false,
  );

  // 仅使用响应外层的明确认证证据。20010 本身也表示上游参数无效。
  static bool isAuthFailure(int? httpStatus, Object? body) {
    if (httpStatus == 401) return true;
    if (body is! Map) return false;
    final errors = [
      body['error_code'],
      body['errcode'],
      body['code'],
      body['status'],
    ].map((value) => value?.toString().trim().toLowerCase()).toSet();
    if (errors.any(const {'20028', '20006', '31136'}.contains)) return false;
    final messages = [
      body['error'],
      body['message'],
      body['msg'],
      body['errmsg'],
    ].whereType<String>().map((message) => message.trim());
    final explicitAuthMessage = messages.any(
      (message) => _authErrorMessage.hasMatch(message),
    );
    if (errors.contains('20010') && !explicitAuthMessage) return false;
    if (errors.contains('1') || errors.contains('200')) return false;
    if (errors.any(
      const {
        '401',
        'unauthorized',
        'token_expired',
        'invalid_token',
        'session_expired',
        'invalid_session',
      }.contains,
    )) {
      return true;
    }
    return explicitAuthMessage;
  }

  ApiClient._() {
    _dio = Dio(
      BaseOptions(
        baseUrl: ApiConfig.cloudflareUrl,
        connectTimeout: AppConstants.connectTimeout,
        receiveTimeout: AppConstants.receiveTimeout,
        headers: {'User-Agent': AppConstants.userAgent},
      ),
    );
    _dio.interceptors.addAll([
      _AuthInterceptor(),
      _DynamicBaseUrlInterceptor(),
      _RetryInterceptor(_dio),
      _SessionCookieInterceptor(),
      CacheInterceptor(),
      _ApiErrorLogger(),
    ]);
  }

  void reinitialize() => _instance = ApiClient._();

  static ApiClient get instance => _instance ??= ApiClient._();

  Dio get dio => _dio;

  Future<Response> get(
    String path, {
    Map<String, dynamic>? params,
    Options? options,
  }) {
    return _request(
      () => _dio.get(
        path,
        queryParameters: params,
        options: _sessionOptions(options),
      ),
    );
  }

  Future<Response> getCached(
    String path, {
    Map<String, dynamic>? params,
    Duration ttl = const Duration(hours: 2),
    bool withAuth = true,
  }) => get(
    path,
    params: params,
    options: Options(extra: {'cache_ttl': ttl, if (!withAuth) 'noAuth': true}),
  );

  Future<Response> post(
    String path, {
    dynamic data,
    Map<String, dynamic>? params,
    Options? options,
  }) {
    return _request(
      () => _dio.post(
        path,
        data: data,
        queryParameters: params,
        options: _sessionOptions(options),
      ),
    );
  }

  static Options _sessionOptions(Options? options) =>
      (options ?? Options()).copyWith(
        extra: {...?options?.extra, _requestGeneration: authGeneration},
      );

  static Future<Response> _request(Future<Response> Function() send) async {
    try {
      return await send();
    } on DioException catch (e) {
      if (e.error case final NeedLoginException authError) throw authError;
      if (_isNetworkError(e)) {
        if (e.requestOptions.method.toUpperCase() == 'POST' &&
            e.error is! NeedLoginException &&
            e.response?.statusCode != 401) {
          throw const RequestOutcomeUnknownException();
        }
        throw NetworkErrorException.fromDio(e);
      }
      if (e.requestOptions.method.toUpperCase() == 'POST' &&
          (e.response?.statusCode ?? 0) >= 500 &&
          e.error is! NeedLoginException) {
        throw const RequestOutcomeUnknownException();
      }
      rethrow;
    }
  }

  static bool _isNetworkError(DioException error) =>
      error.type == DioExceptionType.connectionTimeout ||
      error.type == DioExceptionType.sendTimeout ||
      error.type == DioExceptionType.receiveTimeout ||
      error.type == DioExceptionType.connectionError;

  /// 兼容通过查询参数传递 Cookie 的接口。
  Future<String> getCookieString() async {
    final generation = authGeneration;
    final jar = _cookieJars.putIfAbsent(generation, CookieJar.new);
    final uri = Uri.parse(await ApiConfig.instance.getBaseUrl());
    final cookies = await jar.loadForRequest(uri);
    final parts = <String>[
      for (final cookie in cookies)
        if (cookie.name.isNotEmpty &&
            cookie.value.isNotEmpty &&
            cookie.name != 'token' &&
            cookie.name != 'userid')
          '${cookie.name}=${cookie.value}',
      if (_authToken != null && _authToken!.isNotEmpty) 'token=$_authToken',
      'userid=${_authUserId?.isNotEmpty == true ? _authUserId : 0}',
    ];
    try {
      final device = await DeviceService.instance.getDeviceInfo();
      if (device != null && device.isValid) {
        parts.add('dfid=${device.dfid}');
        if (device.mid.isNotEmpty) parts.add('KUGOU_API_MID=${device.mid}');
        if (device.guid.isNotEmpty) parts.add('KUGOU_API_GUID=${device.guid}');
      }
    } catch (_) {}
    if (generation != authGeneration) throw StateError('会话已切换');
    return parts.join(';');
  }

  static Future<Map<String, dynamic>> testConnection(String baseUrl) async {
    final dio = Dio(
      BaseOptions(
        baseUrl: baseUrl,
        connectTimeout: const Duration(seconds: 8),
        receiveTimeout: const Duration(seconds: 8),
      ),
    );
    try {
      final response = await dio.get('/register/dev');
      final data = response.data;
      if (data is Map) {
        final inner = data['data'] as Map<String, dynamic>? ?? data;
        final dfid = inner['dfid'] as String?;
        if (dfid != null && dfid.isNotEmpty) return {'ok': true, 'dfid': dfid};
        return {'ok': true, 'data': data};
      }
      return {'ok': false, 'error': 'invalid_response'};
    } catch (e) {
      return {'ok': false, 'error': e.toString()};
    }
  }
}
