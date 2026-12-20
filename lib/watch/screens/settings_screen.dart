// Copyright (c) 2025-2026 mjiutang
// SPDX-License-Identifier: MIT

import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../constants/quality.dart';
import '../../providers/audio_settings_provider.dart';
import '../../providers/auth_provider.dart';
import '../../services/audio_cache_service.dart';
import '../../services/download_manager_service.dart';
import '../widgets/round_list_tile.dart';
import 'audio_output_screen.dart';
import 'gesture_settings_screen.dart';
import 'log_export_screen.dart';
import 'login_screen.dart';
import 'theme_settings_screen.dart';
import 'update_settings_screen.dart';
import '../services/watch_update_service.dart';
import '../theme/watch_theme_provider.dart';

class WatchSettingsScreen extends StatefulWidget {
  const WatchSettingsScreen({super.key});
  @override
  State<WatchSettingsScreen> createState() => _WatchSettingsScreenState();
}

class _WatchSettingsScreenState extends State<WatchSettingsScreen> {
  String _cache = '正在读取…';
  String _storage = '正在读取…';
  bool _clearing = false;
  int _revision = 0;

  @override
  void initState() {
    super.initState();
    _readCache();
    _readStorage();
  }

  Future<void> _readCache() async {
    final revision = ++_revision;
    try {
      final value = await AudioCacheService.instance.getCacheSizeFormatted();
      if (mounted && revision == _revision) setState(() => _cache = value);
    } catch (_) {
      if (mounted && revision == _revision) setState(() => _cache = '大小未知');
    }
  }

  Future<void> _readStorage() async {
    try {
      final downloads = context.read<DownloadManagerService>();
      final bytes = await downloads.storageBytes();
      if (mounted) setState(() => _storage = formatBytes(bytes));
    } catch (_) {
      if (mounted) setState(() => _storage = '大小未知');
    }
  }

  Future<void> _clear() async {
    if (_clearing) return;
    final ok = await _confirm(context, '清除音频缓存？', '将删除手表上缓存的音频。');
    if (!mounted || !ok || ModalRoute.of(context)?.isCurrent != true) return;
    setState(() => _clearing = true);
    try {
      await AudioCacheService.instance.clearCache();
      if (mounted) {
        await _readCache();
        await _readStorage();
      }
    } catch (_) {
      if (mounted) setState(() => _cache = '清除失败，请重试');
    } finally {
      if (mounted) setState(() => _clearing = false);
    }
  }

  void _open(Widget screen) {
    if (ModalRoute.of(context)?.isCurrent != true) return;
    Navigator.push<void>(
      context,
      MaterialPageRoute<void>(builder: (_) => screen),
    );
  }

  @override
  Widget build(BuildContext context) {
    final auth = context.watch<AuthProvider>();
    final user = auth.user;
    final audio = context.watch<AudioSettingsProvider>();
    final avatar = user?.avatarUrl;
    return WatchFlowPage(
      title: '设置',
      children: [
        if (auth.isLoggedIn && user != null) ...[
          RoundListTile(
            title: user.nickname?.isNotEmpty == true ? user.nickname! : '酷狗账号',
            subtitle: auth.membershipBadge ?? '已登录',
            leading: avatar == null || avatar.isEmpty
                ? const Icon(Icons.account_circle_outlined)
                : ClipOval(
                    child: CachedNetworkImage(
                      imageUrl: avatar,
                      width: 28,
                      height: 28,
                      fit: BoxFit.cover,
                      errorWidget: (_, __, ___) =>
                          const Icon(Icons.person_outline_rounded),
                    ),
                  ),
          ),
          RoundListTile(
            title: '退出登录',
            leading: const Icon(Icons.logout_rounded),
            onTap: () => confirmWatchLogout(context),
          ),
        ] else
          RoundListTile(
            title: '登录账号',
            leading: const Icon(Icons.account_circle_outlined),
            onTap: () => _open(const WatchLoginScreen()),
          ),
        RoundListTile(
          title: 'Wi-Fi 音质',
          subtitle: Quality.label(audio.wifiQuality),
          leading: const Icon(Icons.graphic_eq_rounded),
          onTap: () => _open(const WatchWifiQualityScreen()),
        ),
        RoundListTile(
          title: '蜂窝网络音质',
          subtitle: Quality.label(audio.cellularQuality),
          leading: const Icon(Icons.network_cell_rounded),
          onTap: () => _open(const WatchCellularQualityScreen()),
        ),
        RoundListTile(
          title: '边听边下',
          subtitle: audio.listenWhileDownload ? '播放时自动下载' : '已关闭',
          leading: const Icon(Icons.download_for_offline_outlined),
          trailing: Switch(
            value: audio.listenWhileDownload,
            onChanged: (value) => audio.setListenWhileDownload(value),
          ),
          onTap: () => audio.setListenWhileDownload(!audio.listenWhileDownload),
        ),
        if (audio.listenWhileDownload)
          RoundListTile(
            title: '边听边下音质',
            subtitle: Quality.label(audio.listenWhileDownloadQuality),
            leading: const Icon(Icons.graphic_eq_rounded),
            onTap: () => _open(const WatchListenWhileDownloadQualityScreen()),
          ),
        RoundListTile(
          title: '音频输出',
          leading: const Icon(Icons.headphones_rounded),
          onTap: () => _open(const WatchAudioOutputScreen()),
        ),
        RoundListTile(
          title: '主题',
          subtitle: context.select(
            (WatchThemeProvider t) => t.useMonet
                ? (t.monetSupported ? '莫奈取色' : '莫奈取色（系统不支持）')
                : (t.accentKey == 'custom'
                      ? '自定义色'
                      : (WatchThemeProvider.presetLabels[t.accentKey] ?? '天蓝')),
          ),
          leading: const Icon(Icons.palette_outlined),
          onTap: () => _open(const WatchThemeSettingsScreen()),
        ),
        RoundListTile(
          title: '更新',
          subtitle: context.select(
            (WatchUpdateService update) => update.latest != null
                ? '发现 ${update.latest!.tagName}'
                : update.channelSummary,
          ),
          leading: const Icon(Icons.system_update_rounded),
          onTap: () => _open(const WatchUpdateSettingsScreen()),
        ),
        RoundListTile(
          title: '手势与输入',
          subtitle: '圆屏 / 表冠设置',
          leading: const Icon(Icons.touch_app_rounded),
          onTap: () => _open(const WatchGestureSettingsScreen()),
        ),
        RoundListTile(
          title: '存储空间',
          subtitle: '已下载 $_storage',
          leading: const Icon(Icons.storage_rounded),
          onTap: () => _open(const WatchStorageScreen()),
        ),
        RoundListTile(
          title: '清除音频缓存',
          subtitle: _clearing ? '正在清除…' : _cache,
          leading: const Icon(Icons.cleaning_services_outlined),
          onTap: _clearing ? null : _clear,
        ),
        RoundListTile(
          title: '导出日志',
          leading: const Icon(Icons.description_outlined),
          onTap: () => _open(const WatchLogExportScreen()),
        ),
      ],
    );
  }
}

Future<bool> _confirm(BuildContext context, String title, String reason) async {
  if (ModalRoute.of(context)?.isCurrent != true) return false;
  return await showDialog<bool>(
        context: context,
        useSafeArea: false,
        animationStyle: AnimationStyle.noAnimation,
        builder: (ctx) => WatchFlowPage(
          title: title,
          center: true,
          children: [
            Text(reason, textAlign: TextAlign.center),
            const SizedBox(height: 8),
            Wrap(
              alignment: WrapAlignment.center,
              spacing: 8,
              children: [
                IconButton.filledTonal(
                  tooltip: '取消',
                  style: IconButton.styleFrom(
                    minimumSize: const Size.square(48),
                  ),
                  icon: const Icon(Icons.close_rounded),
                  onPressed: () => Navigator.pop(ctx, false),
                ),
                IconButton.filled(
                  tooltip: '确认',
                  style: IconButton.styleFrom(
                    minimumSize: const Size.square(48),
                  ),
                  icon: const Icon(Icons.check_rounded),
                  onPressed: () => Navigator.pop(ctx, true),
                ),
              ],
            ),
          ],
        ),
      ) ??
      false;
}

Future<void> confirmWatchLogout(BuildContext context) async {
  final ok = await _confirm(context, '退出登录？', '收藏歌曲前需重新登录。');
  if (ok && context.mounted && ModalRoute.of(context)?.isCurrent == true) {
    context.read<AuthProvider>().logout();
  }
}

class WatchWifiQualityScreen extends StatelessWidget {
  const WatchWifiQualityScreen({super.key});

  @override
  Widget build(BuildContext context) => _QualitySettingsPage(
    title: 'Wi-Fi 音质',
    current: (settings) => settings.wifiQuality,
    save: (settings, quality) => settings.setWifiQuality(quality),
  );
}

class WatchCellularQualityScreen extends StatelessWidget {
  const WatchCellularQualityScreen({super.key});

  @override
  Widget build(BuildContext context) => _QualitySettingsPage(
    title: '蜂窝网络音质',
    current: (settings) => settings.cellularQuality,
    save: (settings, quality) => settings.setCellularQuality(quality),
  );
}

class WatchListenWhileDownloadQualityScreen extends StatelessWidget {
  const WatchListenWhileDownloadQualityScreen({super.key});

  @override
  Widget build(BuildContext context) => _QualitySettingsPage(
    title: '边听边下音质',
    current: (settings) => settings.listenWhileDownloadQuality,
    save: (settings, quality) =>
        settings.setListenWhileDownloadQuality(quality),
  );
}

class _QualitySettingsPage extends StatefulWidget {
  const _QualitySettingsPage({
    required this.title,
    required this.current,
    required this.save,
  });

  final String title;
  final String Function(AudioSettingsProvider) current;
  final Future<void> Function(AudioSettingsProvider, String) save;

  @override
  State<_QualitySettingsPage> createState() => _QualitySettingsPageState();
}

class _QualitySettingsPageState extends State<_QualitySettingsPage> {
  String? _saving;
  String? _failedLevel;

  Future<void> _select(AudioSettingsProvider settings, String level) async {
    if (_saving != null || ModalRoute.of(context)?.isCurrent != true) return;
    setState(() {
      _saving = level;
      _failedLevel = null;
    });
    try {
      await widget.save(settings, level);
    } catch (_) {
      if (mounted) {
        setState(() {
          _saving = null;
          _failedLevel = level;
        });
      }
      return;
    }
    if (!mounted) return;
    setState(() => _saving = null);
    if (ModalRoute.of(context)?.isCurrent == true) Navigator.pop(context);
  }

  @override
  Widget build(BuildContext context) {
    final settings = context.watch<AudioSettingsProvider>();
    final selected = widget.current(settings);
    return WatchFlowPage(
      title: widget.title,
      children: [
        for (final level in Quality.levels)
          RoundListTile(
            title: Quality.label(level),
            subtitle: _failedLevel == level ? '保存失败，点此重试' : null,
            selected: level == selected,
            trailing: _saving == level
                ? const SizedBox.square(
                    dimension: 16,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  )
                : level == selected
                ? const Icon(Icons.check_rounded)
                : null,
            onTap: _saving == null ? () => _select(settings, level) : null,
          ),
      ],
    );
  }
}

/// 人类可读的字节数
String formatBytes(int bytes) {
  if (bytes < 1024) return '$bytes B';
  if (bytes < 1024 * 1024) return '${(bytes / 1024).toStringAsFixed(1)} KB';
  if (bytes < 1024 * 1024 * 1024) {
    return '${(bytes / 1024 / 1024).toStringAsFixed(1)} MB';
  }
  return '${(bytes / 1024 / 1024 / 1024).toStringAsFixed(2)} GB';
}

/// 存储空间占用明细：已下载歌曲 + 播放缓存
class WatchStorageScreen extends StatefulWidget {
  const WatchStorageScreen({super.key});

  @override
  State<WatchStorageScreen> createState() => _WatchStorageScreenState();
}

class _WatchStorageScreenState extends State<WatchStorageScreen> {
  int _downloaded = 0;
  int _cache = 0;
  bool _loading = true;

  @override
  void initState() {
    super.initState();
    _read();
  }

  Future<void> _read() async {
    setState(() => _loading = true);
    final downloads = context.read<DownloadManagerService>();
    final results = await Future.wait([
      downloads.storageBytes(),
      AudioCacheService.instance.getCacheSize(),
    ]);
    if (!mounted) return;
    setState(() {
      _downloaded = results[0];
      _cache = results[1];
      _loading = false;
    });
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final total = _downloaded + _cache;
    return WatchFlowPage(
      title: '存储空间',
      children: [
        Center(
          child: Text(
            _loading ? '正在统计…' : formatBytes(total),
            style: theme.textTheme.headlineSmall?.copyWith(
              color: theme.colorScheme.primary,
              fontWeight: FontWeight.w700,
            ),
          ),
        ),
        Center(
          child: Text(
            '合计占用',
            style: theme.textTheme.labelSmall?.copyWith(
              color: theme.colorScheme.onSurfaceVariant,
            ),
          ),
        ),
        const SizedBox(height: 4),
        RoundListTile(
          title: '已下载歌曲',
          subtitle: _loading ? '统计中…' : formatBytes(_downloaded),
          leading: const Icon(Icons.library_music_outlined),
        ),
        RoundListTile(
          title: '播放缓存',
          subtitle: _loading ? '统计中…' : formatBytes(_cache),
          leading: const Icon(Icons.cached_outlined),
        ),
        const SizedBox(height: 4),
        Center(
          child: Text(
            '可在「清除音频缓存」中释放缓存。',
            textAlign: TextAlign.center,
            style: theme.textTheme.labelSmall?.copyWith(
              color: theme.colorScheme.onSurfaceVariant,
            ),
          ),
        ),
        const SizedBox(height: 8),
        Center(
          child: IconButton.filledTonal(
            tooltip: '刷新',
            icon: const Icon(Icons.refresh_rounded),
            onPressed: _loading ? null : _read,
          ),
        ),
      ],
    );
  }
}
