/// 概念版会员权益：每个产品类型分别记录，不从未知类型推断会员名称。
enum ConceptVipStatus { active, expired, notSubscribed, unknown }

class ConceptVip {
  const ConceptVip({
    required this.productType,
    required this.isVip,
    this.beginTime,
    this.endTime,
    this.vipLimitQuota,
  });

  final String? productType;
  final bool? isVip;
  final DateTime? beginTime;
  final DateTime? endTime;
  final Map<String, dynamic>? vipLimitQuota;

  String? get displayName => switch (productType) {
    'svip' => '概念版 VIP',
    'tvip' => '畅听 VIP',
    _ => null,
  };

  ConceptVipStatus get status {
    final now = DateTime.now();
    final end = endTime;
    if (end != null && end.isBefore(now)) {
      return ConceptVipStatus.expired;
    }
    if (isVip == null) return ConceptVipStatus.unknown;
    if (isVip == true) {
      final begin = beginTime;
      if (begin != null && begin.isAfter(now)) {
        return ConceptVipStatus.notSubscribed;
      }
      return ConceptVipStatus.active;
    }
    return ConceptVipStatus.notSubscribed;
  }

  String get statusText => switch (status) {
    ConceptVipStatus.active => '已开通',
    ConceptVipStatus.expired => '已过期',
    ConceptVipStatus.notSubscribed => '未开通',
    ConceptVipStatus.unknown => '状态未知',
  };

  factory ConceptVip.fromJson(Map<String, dynamic> json) => ConceptVip(
    productType: json['product_type']?.toString(),
    isVip: parseVipStatus(json['is_vip']),
    beginTime: _parseTime(json['vip_begin_time']),
    endTime: _parseTime(json['vip_end_time']),
    vipLimitQuota: json['vip_limit_quota'] is Map
        ? Map<String, dynamic>.from(json['vip_limit_quota'] as Map)
        : null,
  );

  static bool? parseVipStatus(Object? value) => switch (value) {
    1 || '1' || true => true,
    0 || '0' || false => false,
    _ => null,
  };

  static DateTime? _parseTime(Object? value) {
    if (value is! String || value.trim().isEmpty) return null;
    // 上游时间字段没有时区，按本地时间解析。
    return DateTime.tryParse(value.trim().replaceFirst(' ', 'T'));
  }
}

class ConceptVipSnapshot {
  const ConceptVipSnapshot({
    required this.entitlements,
    this.hasSuperVip = false,
  });

  final List<ConceptVip> entitlements;
  final bool hasSuperVip;

  factory ConceptVipSnapshot.fromResponse(Map<String, dynamic> response) {
    final errorCode = response['error_code'] ?? response['errcode'];
    if (errorCode != null && errorCode.toString() != '0') {
      throw const FormatException('会员接口返回失败');
    }
    final status = response['status']?.toString();
    if (status != null && status != '1' && status != '200') {
      throw const FormatException('会员接口返回失败');
    }
    final data = response['data'];
    if (data is! Map || data['busi_vip'] is! List) {
      throw const FormatException('会员权益数据格式无效');
    }
    final entries = data['busi_vip'] as List;
    if (entries.any((entry) => entry is! Map<String, dynamic>)) {
      throw const FormatException('会员权益条目格式无效');
    }
    final outerType = response['vip_type'] ?? data['vip_type'];
    final outerStatus = response['is_vip'] ?? data['is_vip'];
    return ConceptVipSnapshot(
      entitlements: List.unmodifiable(
        entries.cast<Map<String, dynamic>>().map(ConceptVip.fromJson),
      ),
      hasSuperVip:
          (outerType == 6 || outerType == '6') &&
          ConceptVip.parseVipStatus(outerStatus) == true,
    );
  }
}
