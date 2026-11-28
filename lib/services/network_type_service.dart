// Copyright (c) 2025-2026 mjiutang
// SPDX-License-Identifier: MIT

import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import '../utils/logger.dart';

enum ActiveNetworkType { wifi, cellular, offline, other, unknown }

class NetworkTypeService {
  const NetworkTypeService();

  static const _channel = MethodChannel('com.mjiutang.ngskg/active_network');

  @visibleForTesting
  static ActiveNetworkType parsePlatformValue(String? value) =>
      ActiveNetworkType.values.asNameMap()[value] ?? ActiveNetworkType.unknown;

  Future<ActiveNetworkType> getActiveNetworkType() async {
    if (kIsWeb || defaultTargetPlatform != TargetPlatform.android) {
      return ActiveNetworkType.unknown;
    }
    try {
      final result = await _channel
          .invokeMethod<String>('getActiveNetworkType')
          .timeout(const Duration(milliseconds: 350));
      return parsePlatformValue(result);
    } on MissingPluginException {
      Log.w('network_type', 'active network channel unavailable');
    } on PlatformException {
      Log.w('network_type', 'active network query failed');
    } on TimeoutException {
      Log.w('network_type', 'active network query timed out');
    }
    return ActiveNetworkType.unknown;
  }
}
