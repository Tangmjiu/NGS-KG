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
    if (end != null && !end.isAfter(now)) {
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

  String? get expirationText {
    final date = endTime?.toLocal();
    if (date == null) return null;
    String pad(int value) => value.toString().padLeft(2, '0');
    final day = '${date.year}-${pad(date.month)}-${pad(date.day)}';
    final time = '${pad(date.hour)}:${pad(date.minute)}';
    return status == ConceptVipStatus.expired
        ? '已过期 · $day $time'
        : '到期 $day $time';
  }

  factory ConceptVip.fromJson(Map<String, dynamic> json) => ConceptVip(
    productType: json['product_type']?.toString(),
    isVip: parseVipStatus(json['is_vip']),
    beginTime: _parseTime(json['vip_begin_time']),
    endTime:
        _parseTime(json['vip_end_time']) ??
        _parseTime(json['vip_expire_time']) ??
        _parseTime(json['end_time']) ??
        _parseTime(json['paid_vip_expire_time']),
    vipLimitQuota: json['vip_limit_quota'] is Map
        ? Map<String, dynamic>.from(json['vip_limit_quota'] as Map)
        : null,
  );

  static bool? parseVipStatus(Object? value) => switch (value) {
    1 || '1' || true => true,
    0 || '0' || false => false,
    _ => null,
  };

  ConceptVip withDatesFrom(ConceptVip detail) => ConceptVip(
    productType: productType,
    isVip: isVip ?? detail.isVip,
    beginTime: beginTime ?? detail.beginTime,
    endTime: endTime ?? detail.endTime,
    vipLimitQuota: vipLimitQuota ?? detail.vipLimitQuota,
  );

  static DateTime? _parseTime(Object? value) {
    final text = value?.toString().trim() ?? '';
    if (RegExp(r'^\d{10}(\d{3})?$').hasMatch(text)) {
      final timestamp = int.parse(text);
      return DateTime.fromMillisecondsSinceEpoch(
        text.length == 10 ? timestamp * 1000 : timestamp,
      );
    }
    if (text.length < 10 || text.startsWith('0000-')) return null;
    return DateTime.tryParse(text);
  }
}

class ConceptVipSnapshot {
  const ConceptVipSnapshot({required this.entitlements, this.superVip});

  final List<ConceptVip> entitlements;
  final ConceptVip? superVip;
  bool get hasSuperVip => superVip?.status == ConceptVipStatus.active;
  bool get needsExpirationDetails =>
      (hasSuperVip && superVip?.endTime == null) ||
      entitlements.any((vip) => vip.isVip == true && vip.endTime == null);

  ConceptVipSnapshot withExpirationDetails(Map<String, dynamic> json) {
    final detail = ConceptVip.fromJson(json);
    if (detail.endTime == null) return this;
    final isSuperVip = json['vip_type']?.toString() == '6';
    return ConceptVipSnapshot(
      superVip: isSuperVip ? superVip?.withDatesFrom(detail) : superVip,
      entitlements: isSuperVip || detail.productType == null
          ? entitlements
          : List.unmodifiable([
              for (final vip in entitlements)
                vip.productType == detail.productType
                    ? vip.withDatesFrom(detail)
                    : vip,
            ]),
    );
  }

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
    final outer = <String, dynamic>{
      ...response,
      ...data.cast<String, dynamic>(),
    };
    final outerVip = ConceptVip.fromJson(outer);
    final outerType = outer['vip_type']?.toString();
    final entitlements = entries.cast<Map<String, dynamic>>().map((entry) {
      final entitlement = ConceptVip.fromJson(entry);
      if (outerType != '6' &&
          outerVip.productType != null &&
          outerVip.productType == entitlement.productType) {
        return entitlement.withDatesFrom(outerVip);
      }
      return entitlement;
    }).toList();
    if (outerType != '6' &&
        outerVip.productType != null &&
        !entitlements.any((item) => item.productType == outerVip.productType)) {
      entitlements.add(outerVip);
    }
    return ConceptVipSnapshot(
      entitlements: List.unmodifiable(entitlements),
      superVip: outerType == '6' ? outerVip : null,
    );
  }
}
