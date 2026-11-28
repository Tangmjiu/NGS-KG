// Copyright (c) 2025-2026 mjiutang
// SPDX-License-Identifier: MIT

import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;

import 'package:flutter/services.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import '../utils/logger.dart';

class LogExportService {
  LogExportService._();
  static final LogExportService instance = LogExportService._();
  static const _channel = MethodChannel('com.mjiutang.ngskg/log_export');
  static const _tailBytes = 96 * 1024;

  /// Saves a bounded diagnostic report.
  Future<String> export() async {
    final now = DateTime.now();
    final report = StringBuffer()
      ..writeln('NGS-KG+ Watch 日志')
      ..writeln('导出时间 ${now.toIso8601String()}');
    try {
      final info = await PackageInfo.fromPlatform();
      report.writeln('${info.packageName} ${info.version}+${info.buildNumber}');
    } catch (_) {
      report.writeln('应用版本不可用');
    }
    try {
      final device = await _channel.invokeMapMethod<String, dynamic>(
        'getDeviceInfo',
      );
      if (device != null) {
        report.writeln(
          '${device['manufacturer'] ?? ''} ${device['model'] ?? ''}',
        );
        report.writeln(
          'Android ${device['androidVersion'] ?? '?'} (SDK ${device['sdkInt'] ?? '?'})',
        );
      }
    } catch (_) {
      report.writeln('设备信息不可用');
    }
    report.writeln('\n[本进程 logcat]');
    try {
      final logcat = await _channel.invokeMethod<String>('dumpLogcat');
      if (logcat != null) {
        report.writeln(redactLogText(_lastLogLines(logcat, 500)));
      }
    } catch (_) {
      report.writeln('系统日志不可用');
    }
    report.writeln('\n[应用内存日志]');
    for (final entry in Log.entries.reversed.take(500).toList().reversed) {
      report.writeln(redactLogText(entry.formatted));
    }
    report.writeln('\n[历史日志]');
    await Log.flush();
    final files = await Log.logFiles();
    for (final file
        in files
            .where(
              (f) => RegExp(r'^app_\d{8}\.log$').hasMatch(p.basename(f.path)),
            )
            .take(3)) {
      report.writeln(p.basename(file.path));
      try {
        final length = await file.length();
        final start = math.max(0, length - _tailBytes);
        final text = await file
            .openRead(start, length)
            .transform(const Utf8Decoder(allowMalformed: true))
            .join();
        final firstLineEnd = text.indexOf('\n');
        if (start == 0) {
          report.writeln(redactLogText(text));
        } else if (firstLineEnd >= 0) {
          report.writeln(redactLogText(text.substring(firstLineEnd + 1)));
        }
      } catch (_) {
        report.writeln('该文件无法读取');
      }
    }
    final stamp = now.toIso8601String().replaceAll(RegExp(r'[^0-9]'), '');
    final name = 'ngskg_watch_log_$stamp.txt';
    final text = report.toString();
    if (Platform.isAndroid) {
      final path = await _channel.invokeMethod<String>('saveReport', {
        'name': name,
        'text': text,
      });
      if (path == null || path.isEmpty) {
        throw const FileSystemException('Storage unavailable');
      }
      return path;
    }
    final dir = await getApplicationDocumentsDirectory();
    final exportDir = await Directory(p.join(dir.path, 'log_exports')).create();
    final out = File(p.join(exportDir.path, name));
    await out.writeAsString(text, flush: true);
    return out.path;
  }
}

final _sensitiveLogLine = RegExp(
  r'\b(?:authorization|set-cookie|cookie|[\w-]*token|pass(?:word|wd)|captcha|accesskey|api[_-]?key|verifycode|user[_-]?id|kugouid|dfid|guid|mid|mobile|phone|nickname|kugou_api_\w+)\b["\x27]?\s*[:=]'
  r'|\bBearer\s+|\bBasic\s+[A-Za-z0-9+/=]+|(?:raw|response body)\s*:\s*[\[{]',
  caseSensitive: false,
);
final _logUrl = RegExp(
  r'https?://[^\s\x22\x27<>]+|(?:^|\s)/[\w/-]+\?[^\s\x22\x27<>]+',
  caseSensitive: false,
);
final _deviceDirectory = RegExp(
  r'/(?:storage/emulated|sdcard|data/user(?:_de)?|data/data|mnt|root|home)/[^\s\x22\x27<>]+',
);

String _lastLogLines(String text, int count) {
  final lines = text.split('\n');
  return lines.length <= count
      ? text
      : lines.sublist(lines.length - count).join('\n');
}

String redactLogText(String text) => text
    .split('\n')
    .map((line) {
      if (_sensitiveLogLine.hasMatch(line)) return '[已隐藏敏感字段所在行]';
      return line
          .replaceAll(_logUrl, '[网址]')
          .replaceAll(_deviceDirectory, '[本机路径]');
    })
    .join('\n');
