// Copyright (c) 2025-2026 mjiutang
// SPDX-License-Identifier: MIT

import 'package:flutter/material.dart';

import '../../services/log_export_service.dart';
import '../utils/watch_motion.dart';
import 'login_screen.dart';

class WatchLogExportScreen extends StatefulWidget {
  const WatchLogExportScreen({super.key});
  @override
  State<WatchLogExportScreen> createState() => _WatchLogExportScreenState();
}

class _WatchLogExportScreenState extends State<WatchLogExportScreen> {
  bool _exporting = false;
  bool _failed = false;
  String? _path;

  Future<void> _export() async {
    if (_exporting) return;
    setState(() {
      _exporting = true;
      _failed = false;
    });
    try {
      final path = await LogExportService.instance.export();
      if (!mounted) return;
      setState(() => _path = path);
      if (ModalRoute.of(context)?.isCurrent == true) WatchMotion.confirm();
    } catch (_) {
      if (mounted) setState(() => _failed = true);
    } finally {
      if (mounted) setState(() => _exporting = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final path = _path;
    if (path != null) {
      return WatchFlowPage(
        key: const ValueKey('success'),
        title: '导出成功',
        center: true,
        symbol: Icon(
          Icons.check_rounded,
          size: 42,
          color: Theme.of(context).colorScheme.primary,
        ),
        children: [
          FilledButton.tonal(
            onPressed: () {
              if (ModalRoute.of(context)?.isCurrent != true) return;
              Navigator.push<void>(
                context,
                MaterialPageRoute<void>(
                  builder: (_) => _LogLocation(path: path),
                ),
              );
            },
            child: const Text('查看保存位置'),
          ),
        ],
      );
    }
    return WatchFlowPage(
      title: '导出日志',
      center: true,
      children: [
        Semantics(
          liveRegion: _failed,
          child: Text(
            _failed ? '没能保存日志，请重试。' : '日志保存在手表上。分享前请检查其中的个人信息。',
            textAlign: TextAlign.center,
          ),
        ),
        const SizedBox(height: 8),
        FilledButton(
          onPressed: _exporting ? null : _export,
          child: Text(
            _exporting
                ? '正在导出…'
                : _failed
                ? '重新导出'
                : '导出完整日志',
          ),
        ),
      ],
    );
  }
}

class _LogLocation extends StatelessWidget {
  const _LogLocation({required this.path});
  final String path;

  @override
  Widget build(BuildContext context) {
    return WatchFlowPage(
      title: '保存位置',
      symbol: Icon(
        Icons.folder_outlined,
        color: Theme.of(context).colorScheme.primary,
      ),
      children: [
        SelectableText(path),
        const SizedBox(height: 8),
        Text('用甲壳虫取回', style: Theme.of(context).textTheme.titleSmall),
        const Text('在手表上打开无线调试。手机和手表连接同一网络后，用甲壳虫助手配对手表。'),
        const Text('在甲壳虫的文件管理里打开上面的目录，导出日志文件。'),
        Text('用电脑取回', style: Theme.of(context).textTheme.titleSmall),
        SelectableText('adb pull "$path"'),
      ],
    );
  }
}
