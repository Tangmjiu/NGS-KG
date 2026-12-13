import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:path_provider/path_provider.dart';

import '../models/user.dart';
import '../services/api_client.dart';
import '../services/auth_service.dart';
import '../services/music_service.dart';
import '../models/concept_vip.dart';
import '../utils/logger.dart';
import 'liked_songs_provider.dart';

class AuthProvider extends ChangeNotifier {
  AuthProvider(this._authService, {this.likedSongs, this.musicService}) {
    _expirySubscription = ApiClient.expiredSessions.listen(_sessionExpired);
    ready = _loadSavedUser();
  }

  final AuthService _authService;
  final LikedSongsProvider? likedSongs;
  final MusicService? musicService;
  late final StreamSubscription<int> _expirySubscription;
  late final Future<void> ready;
  Future<void> _persistenceQueue = Future<void>.value();

  User? _user;
  bool _isLoading = false;
  bool _disposed = false;
  int _operation = 0;
  int? _generation;
  int? _expirationNotice;
  ConceptVipSnapshot? _membership;
  bool _membershipLoading = false;
  bool _membershipFailed = false;
  int? _membershipGeneration;
  Future<void>? _membershipRefresh;
  String? _errorMessage;

  User? get user => _user;
  bool get isLoggedIn => _user != null;
  bool get isLoading => _isLoading;
  String? get errorMessage => _errorMessage;
  int? get sessionGeneration => _generation;
  int? get expirationNotice => _expirationNotice;

  /// 当前账号的会员摘要；尚未加载时为 null。
  String? get membershipBadge {
    if (!isLoggedIn) return null;
    if (_membershipLoading) return '会员状态读取中';
    final snapshot = conceptVipSnapshot;
    if (snapshot == null) {
      return _membershipFailed ? '会员信息暂不可用' : '会员状态读取中';
    }
    final active = snapshot.entitlements
        .where((entitlement) => entitlement.status == ConceptVipStatus.active)
        .toList(growable: true);
    final labels = <String>[
      if (snapshot.hasSuperVip) '超级 VIP',
      for (final entitlement in active)
        entitlement.displayName ??
            '未知会员权益(${entitlement.productType ?? '类型缺失'})',
    ];
    if (labels.isNotEmpty) return labels.toSet().join(' · ');
    if (snapshot.superVip?.status == ConceptVipStatus.expired ||
        snapshot.entitlements.any(
          (entitlement) => entitlement.status == ConceptVipStatus.expired,
        )) {
      return '会员已过期';
    }
    if (snapshot.entitlements.any(
      (entitlement) => entitlement.status == ConceptVipStatus.unknown,
    )) {
      return '会员状态未知';
    }
    return '未开通';
  }

  ConceptVipSnapshot? get conceptVipSnapshot =>
      _membershipGeneration == _generation ? _membership : null;
  bool get membershipLoading => _membershipLoading;
  bool get membershipFailed => _membershipFailed;

  Future<void> refreshMembership() {
    final service = musicService;
    final user = _user;
    final generation = _generation;
    if (service == null || user == null || generation == null || _disposed) {
      return Future<void>.value();
    }
    final pending = _membershipRefresh;
    if (pending != null) return pending;
    _membershipLoading = true;
    _membershipFailed = false;
    // Publish the shared Future before notifying listeners, which may also refresh.
    final refresh = _membershipRefresh = Future<void>.microtask(() async {
      try {
        if (_disposed || generation != _generation || _user != user) return;
        final snapshot = await service.getConceptVip();
        if (_disposed || generation != _generation || _user != user) return;
        _membership = snapshot;
        _membershipGeneration = generation;
      } catch (_) {
        if (_disposed || generation != _generation || _user != user) return;
        _membershipFailed = true;
      } finally {
        if (!_disposed && generation == _generation && _user == user) {
          _membershipRefresh = null;
          _membershipLoading = false;
          notifyListeners();
        }
      }
    });
    notifyListeners();
    return refresh;
  }

  @visibleForTesting
  Future<void> get persistenceSettled => _persistenceQueue;

  Future<File> _userFile() async {
    final dir = await getApplicationDocumentsDirectory();
    return File('${dir.path}/user.json');
  }

  Future<void> _loadSavedUser() async {
    final operation = _operation;
    try {
      final file = await _userFile();
      if (!await file.exists()) return;
      final user = User.fromJson(
        jsonDecode(await file.readAsString()) as Map<String, dynamic>,
      );
      if (_disposed || operation != _operation || !_hasCredentials(user)) {
        return;
      }
      _applyUser(user);
      notifyListeners();
    } catch (e, s) {
      Log.e('auth_provider', '读取登录状态失败', e, s);
    }
  }

  Future<void> _persist(User? user) {
    // 每次排队写入调用时的快照。失效删除在旧写入之后、新登录写入之前。
    return _persistenceQueue = _persistenceQueue.then((_) async {
      try {
        final file = await _userFile();
        if (user != null) {
          await file.writeAsString(jsonEncode(user.toJson()), flush: true);
        } else if (await file.exists()) {
          await file.delete();
        }
      } catch (e, s) {
        Log.e('auth_provider', '保存登录状态失败', e, s);
      }
    });
  }

  static bool _hasCredentials(User user) =>
      user.token?.isNotEmpty == true && (user.userId ?? 0) > 0;

  void _applyUser(User user) {
    ApiClient.setAuth(user.token, user.userId.toString());
    _user = user;
    _generation = ApiClient.authGeneration;
    _expirationNotice = null;
    _membership = null;
    _membershipGeneration = null;
    _membershipRefresh = null;
    _membershipLoading = false;
    _membershipFailed = false;
    unawaited(refreshMembership());
  }

  Future<bool> _login(Future<User?> Function() authenticate) async {
    if (_isLoading) return false;
    final operation = ++_operation;
    _isLoading = true;
    _errorMessage = null;
    notifyListeners();
    try {
      final user = await authenticate();
      if (_disposed || operation != _operation) return false;
      if (user == null || !_hasCredentials(user)) {
        _errorMessage = '登录失败，请重试';
        return false;
      }
      _applyUser(user);
      await _persist(user);
      return !_disposed && operation == _operation && _user == user;
    } catch (e) {
      if (!_disposed && operation == _operation) _errorMessage = e.toString();
      return false;
    } finally {
      if (!_disposed && operation == _operation) {
        _isLoading = false;
        notifyListeners();
      }
    }
  }

  Future<bool> loginWithPassword(
    String username,
    String password, {
    String? captcha,
  }) => _login(
    () => _authService.loginWithPassword(username, password, captcha: captcha),
  );

  Future<bool> loginWithPhone(String mobile, String code) =>
      _login(() => _authService.loginWithPhone(mobile, code));

  Future<void> sendCaptcha(String phone) => _authService.sendCaptcha(phone);

  Future<Map<String, dynamic>> getQrKey() => _authService.getQrKey();

  Future<Map<String, dynamic>> getQrCreate(String key, {bool qrimg = false}) =>
      _authService.getQrCreate(key, qrimg: qrimg);

  Future<int> checkQrStatus(String key) async {
    final operation = _operation;
    final res = await _authService.checkQrStatus(key);
    final (status, user) = AuthService.parseQrResponse(res);
    if (!_disposed && operation == _operation && user != null) {
      await loginWithQr(user);
    }
    return status;
  }

  Future<void> loginWithQr(User user) async {
    if (!_hasCredentials(user)) throw const FormatException('登录凭证不完整');
    _operation++;
    _applyUser(user);
    _isLoading = false;
    _errorMessage = null;
    final persisted = _persist(user);
    notifyListeners();
    await persisted;
  }

  void _sessionExpired(int generation) {
    if (_disposed || _generation != generation) return;
    _operation++;
    _isLoading = false;
    _user = null;
    _generation = null;
    _membership = null;
    _membershipGeneration = null;
    _membershipRefresh = null;
    _membershipLoading = false;
    _membershipFailed = false;
    _errorMessage = null;
    _expirationNotice = generation;
    unawaited(_persist(null));
    likedSongs?.clear();
    notifyListeners();
  }

  bool consumeExpirationNotice(int generation) {
    if (_expirationNotice != generation || _user != null) return false;
    _expirationNotice = null;
    return true;
  }

  void logout() {
    _operation++;
    _user = null;
    _generation = null;
    _membership = null;
    _membershipGeneration = null;
    _membershipRefresh = null;
    _membershipLoading = false;
    _membershipFailed = false;
    _expirationNotice = null;
    _isLoading = false;
    _errorMessage = null;
    ApiClient.clearAuth();
    // 账号凭证与设备指纹彼此独立；登出只清账号和依赖账号的数据。
    unawaited(_persist(null));
    likedSongs?.clear();
    notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    unawaited(_expirySubscription.cancel());
    super.dispose();
  }
}
