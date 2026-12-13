// Copyright (c) 2025-2026 mjiutang
// SPDX-License-Identifier: MIT

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../providers/player_provider.dart';
import '../utils/watch_layout.dart';
import '../widgets/watch_player_primitives.dart';
import '../widgets/watch_scaffold.dart';
import 'login_screen.dart' show WatchFlowPage;

String _formatSleepTimer(Duration remaining) {
  // Round up so 60 minutes starts at 60:00 and 00:00 means expired.
  final seconds = (remaining.inMilliseconds + 999) ~/ 1000;
  return '${(seconds ~/ 60).toString().padLeft(2, '0')}:${(seconds % 60).toString().padLeft(2, '0')}';
}

class WatchSleepTimerScreen extends StatelessWidget {
  const WatchSleepTimerScreen({super.key});

  @override
  Widget build(BuildContext context) {
    final active = context.select(
      (PlayerProvider player) => player.sleepTimerDuration != null,
    );
    if (active) return const _SleepCountdown();
    return WatchFlowPage(
      title: '睡眠定时',
      children: [
        Wrap(
          alignment: WrapAlignment.center,
          spacing: 6,
          runSpacing: 4,
          children: [
            for (final minutes in [15, 30, 60])
              FilledButton.tonal(
                style: FilledButton.styleFrom(
                  padding: const EdgeInsets.symmetric(horizontal: 8),
                ),
                onPressed: () => context.read<PlayerProvider>().setSleepTimer(
                  Duration(minutes: minutes),
                ),
                child: Text('$minutes 分钟'),
              ),
          ],
        ),
      ],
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
    final progress = (remaining.inMilliseconds / total.inMilliseconds).clamp(
      0.0,
      1.0,
    );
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
                      '到点暂停播放',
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
