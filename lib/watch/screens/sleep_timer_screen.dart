// Copyright (c) 2025-2026 mjiutang
// SPDX-License-Identifier: MIT

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../providers/mixins.dart';
import '../../providers/player_provider.dart';
import '../utils/watch_layout.dart';
import '../widgets/round_list_tile.dart';
import '../widgets/watch_player_primitives.dart';
import '../widgets/watch_scaffold.dart';
import 'login_screen.dart' show WatchFlowPage;

String _formatSleepTimer(Duration remaining) {
  // 向上取整，保证 60 分钟从 60:00 开始显示，归零时显示 00:00。
  final seconds = (remaining.inMilliseconds + 999) ~/ 1000;
  return '${(seconds ~/ 60).toString().padLeft(2, '0')}:${(seconds % 60).toString().padLeft(2, '0')}';
}

/// 睡眠定时：未开启显示选档与播完模式；运行中显示倒计时环或播完状态页。
class WatchSleepTimerScreen extends StatefulWidget {
  const WatchSleepTimerScreen({super.key});

  static const _presets = [10, 20, 30, 60, 90, 120];

  @override
  State<WatchSleepTimerScreen> createState() => _WatchSleepTimerScreenState();
}

class _WatchSleepTimerScreenState extends State<WatchSleepTimerScreen> {
  int? _pendingMinutes;

  @override
  Widget build(BuildContext context) {
    final player = context.watch<PlayerProvider>();
    final mode = player.sleepMode;
    if (mode == SleepTimerMode.timed) {
      return const _SleepCountdown();
    }
    if (mode == SleepTimerMode.afterSong ||
        mode == SleepTimerMode.afterPlaylist) {
      return _SleepModeActive(mode: mode);
    }

    final selectedMinutes = _pendingMinutes;
    return WatchFlowPage(
      title: '睡眠定时',
      children: [
        if (selectedMinutes != null) ...[
          Center(
            child: Text(
              '已选 $selectedMinutes 分钟',
              style: Theme.of(context).textTheme.bodySmall?.copyWith(
                color: Theme.of(context).colorScheme.primary,
              ),
            ),
          ),
          const SizedBox(height: 6),
          FilledButton(
            onPressed: () {
              setState(() => _pendingMinutes = null);
              player.setSleepTimer(Duration(minutes: selectedMinutes));
            },
            child: const Text('开始'),
          ),
          const SizedBox(height: 6),
        ],
        Wrap(
          alignment: WrapAlignment.center,
          spacing: 6,
          runSpacing: 6,
          children: [
            for (final minutes in WatchSleepTimerScreen._presets)
              selectedMinutes == minutes
                  ? FilledButton(
                      style: FilledButton.styleFrom(
                        minimumSize: const Size(54, 44),
                        padding: const EdgeInsets.symmetric(horizontal: 8),
                      ),
                      onPressed: () =>
                          setState(() => _pendingMinutes = null),
                      child: Text('$minutes 分钟'),
                    )
                  : FilledButton.tonal(
                      style: FilledButton.styleFrom(
                        minimumSize: const Size(54, 44),
                        padding: const EdgeInsets.symmetric(horizontal: 8),
                      ),
                      onPressed: () =>
                          setState(() => _pendingMinutes = minutes),
                      child: Text('$minutes 分钟'),
                    ),
          ],
        ),
        const SizedBox(height: 8),
        RoundListTile(
          title: '播完这首',
          subtitle: '这首播完就停',
          leading: const Icon(Icons.music_note_rounded),
          onTap: () {
            setState(() => _pendingMinutes = null);
            player.setSleepAfterSong();
          },
        ),
        RoundListTile(
          title: '播完列表',
          subtitle: '列表播完就停',
          leading: const Icon(Icons.queue_music_rounded),
          onTap: () {
            setState(() => _pendingMinutes = null);
            player.setSleepAfterPlaylist();
          },
        ),
      ],
    );
  }
}

class _SleepModeActive extends StatelessWidget {
  const _SleepModeActive({required this.mode});

  final SleepTimerMode mode;

  @override
  Widget build(BuildContext context) {
    final player = context.read<PlayerProvider>();
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final afterSong = mode == SleepTimerMode.afterSong;
    return WatchScaffold(
      showTime: false,
      body: Stack(
        fit: StackFit.expand,
        children: [
          const Positioned(
            top: 6,
            left: 0,
            right: 0,
            child: IgnorePointer(child: WatchTimeText()),
          ),
          WatchPlayerInsets(
            child: Center(
              child: SingleChildScrollView(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(
                      afterSong
                          ? Icons.music_note_rounded
                          : Icons.queue_music_rounded,
                      size: 28,
                      color: colors.primary,
                    ),
                    const SizedBox(height: 6),
                    Text(
                      afterSong ? '播完这首' : '播完列表',
                      style: theme.textTheme.headlineMedium,
                      textAlign: TextAlign.center,
                    ),
                    const SizedBox(height: 4),
                    Text(
                      afterSong ? '这首结束后暂停' : '列表结束后暂停',
                      style: theme.textTheme.bodySmall?.copyWith(
                        color: colors.onSurfaceVariant,
                      ),
                      textAlign: TextAlign.center,
                    ),
                    const SizedBox(height: 10),
                    FilledButton.tonal(
                      onPressed: player.cancelSleepTimer,
                      child: const Text('取消定时'),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _SleepCountdown extends StatefulWidget {
  const _SleepCountdown();

  @override
  State<_SleepCountdown> createState() => _SleepCountdownState();
}

class _SleepCountdownState extends State<_SleepCountdown> {
  late final Timer _tick;

  @override
  void initState() {
    super.initState();
    _tick = Timer.periodic(const Duration(seconds: 1), (_) {
      if (ModalRoute.of(context)?.isCurrent == true) setState(() {});
    });
  }

  @override
  void dispose() {
    _tick.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final player = context.read<PlayerProvider>();
    final remaining = player.sleepTimerRemaining ?? Duration.zero;
    final total = player.sleepTimerDuration ?? const Duration(seconds: 1);
    final progress = total.inMilliseconds <= 0
        ? 0.0
        : (remaining.inMilliseconds / total.inMilliseconds).clamp(0.0, 1.0);
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final layout = WatchLayout.of(context);
    return WatchScaffold(
      showTime: false,
      body: Stack(
        fit: StackFit.expand,
        children: [
          if (layout.isRound)
            Center(
              child: SizedBox.square(
                dimension: layout.diameter - 10,
                child: CircularProgressIndicator(
                  value: progress,
                  strokeWidth: 2,
                  strokeCap: StrokeCap.round,
                  backgroundColor: colors.surfaceContainerHigh,
                  semanticsLabel: '剩余时间进度',
                ),
              ),
            ),
          const Positioned(
            top: 6,
            left: 0,
            right: 0,
            child: IgnorePointer(child: WatchTimeText()),
          ),
          WatchPlayerInsets(
            child: Center(
              child: SingleChildScrollView(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text('睡眠定时', style: theme.textTheme.headlineMedium),
                    const SizedBox(height: 4),
                    Text(
                      _formatSleepTimer(remaining),
                      style: theme.textTheme.displayLarge?.copyWith(
                        fontSize: 34,
                        color: colors.primary,
                        fontFeatures: const [FontFeature.tabularFigures()],
                      ),
                    ),
                    Text(
                      '到点暂停',
                      style: theme.textTheme.bodySmall?.copyWith(
                        color: colors.onSurfaceVariant,
                      ),
                    ),
                    const SizedBox(height: 4),
                    FilledButton.tonal(
                      onPressed: player.cancelSleepTimer,
                      child: const Text('取消定时'),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}
