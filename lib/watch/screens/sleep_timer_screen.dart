// Copyright (c) 2025-2026 mjiutang
// SPDX-License-Identifier: MIT

import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../providers/mixins.dart';
import '../../providers/player_provider.dart';
import '../widgets/round_list_tile.dart';
import 'login_screen.dart' show WatchFlowPage;

/// 定时停止：倒计时档位 + 播完这首 + 播完播放列表（酷狗式）
class WatchSleepTimerScreen extends StatelessWidget {
  const WatchSleepTimerScreen({super.key});

  static const _presets = [10, 20, 30, 60, 90, 120];

  @override
  Widget build(BuildContext context) {
    final player = context.watch<PlayerProvider>();
    final mode = player.sleepMode;
    final total = player.sleepTimerTotal;
    return WatchFlowPage(
      title: '睡眠定时',
      children: [
        for (final minutes in _presets)
          RoundListTile(
            title: '$minutes 分钟',
            leading: const Icon(Icons.timer_outlined),
            selected: mode == SleepTimerMode.timed &&
                total == Duration(minutes: minutes),
            trailing: mode == SleepTimerMode.timed &&
                    total == Duration(minutes: minutes)
                ? const Icon(Icons.check_rounded)
                : null,
            onTap: () {
              player.setSleepTimer(Duration(minutes: minutes));
              Navigator.of(context).pop();
            },
          ),
        RoundListTile(
          title: '播完这首',
          subtitle: '当前歌曲结束后停止',
          leading: const Icon(Icons.music_note_rounded),
          selected: mode == SleepTimerMode.afterSong,
          trailing: mode == SleepTimerMode.afterSong
              ? const Icon(Icons.check_rounded)
              : null,
          onTap: () {
            player.setSleepAfterSong();
            Navigator.of(context).pop();
          },
        ),
        RoundListTile(
          title: '播完播放列表',
          subtitle: '列表播到最后停止',
          leading: const Icon(Icons.queue_music_rounded),
          selected: mode == SleepTimerMode.afterPlaylist,
          trailing: mode == SleepTimerMode.afterPlaylist
              ? const Icon(Icons.check_rounded)
              : null,
          onTap: () {
            player.setSleepAfterPlaylist();
            Navigator.of(context).pop();
          },
        ),
        if (mode != SleepTimerMode.off)
          RoundListTile(
            title: '取消定时',
            leading: const Icon(Icons.close_rounded),
            onTap: () {
              player.cancelSleepTimer();
              Navigator.of(context).pop();
            },
          ),
      ],
    );
  }
}
