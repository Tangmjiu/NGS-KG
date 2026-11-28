class User {
  final int? userId;
  final String? nickname;
  final String? avatarUrl;
  final String? token;
  final int? vipType;
  final int? isVip;

  const User({
    this.userId,
    this.nickname,
    this.avatarUrl,
    this.token,
    this.vipType,
    this.isVip,
  });

  bool get isVipActive => isVip == 1;

  String get vipLevelDisplay {
    if (!isVipActive) return '普通用户';
    switch (vipType) {
      case 1:
        return '付费音乐包';
      case 6:
        return '超级 VIP';
      default:
        return 'VIP';
    }
  }

  factory User.fromJson(Map<String, dynamic> json) {
    return User(
      userId: _asInt(json['userId']) ?? _asInt(json['userid']),
      nickname: json['nickname'] as String?,
      avatarUrl:
          json['avatarUrl'] as String? ??
          json['pic'] as String? ??
          json['avatar'] as String?,
      token: json['token'] as String?,
      vipType: _asInt(json['vip_type']),
      isVip: _asInt(json['is_vip']),
    );
  }

  static int? _asInt(Object? value) => switch (value) {
    final int number => number,
    final String text => int.tryParse(text),
    _ => null,
  };

  Map<String, dynamic> toJson() => {
    if (userId != null) 'userId': userId,
    if (nickname != null) 'nickname': nickname,
    if (avatarUrl != null) 'avatarUrl': avatarUrl,
    if (token != null) 'token': token,
    if (vipType != null) 'vip_type': vipType,
    if (isVip != null) 'is_vip': isVip,
  };
}
