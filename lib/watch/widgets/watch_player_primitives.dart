// Copyright (c) 2025-2026 mjiutang
// SPDX-License-Identifier: MIT

import 'package:flutter/material.dart';
import 'package:flutter/physics.dart';

import '../utils/watch_layout.dart';

/// Wear motion uses a dimensionless damping ratio. Flutter converts it to c.
final watchPlayerSpring = SpringDescription.withDampingRatio(
  mass: 1, stiffness: 380, ratio: 0.8,
);

class WatchPlayerInsets extends StatelessWidget {
  const WatchPlayerInsets({super.key, required this.child});
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final layout = WatchLayout.of(context);
    // 不用 SafeArea — ColorOS Watch 的 MediaQuery.padding 不可预测，
    // 可能叠加异常系统 inset 挤爆内容。显式控制全部边距。
    //
    // 圆屏几何：内接正方形水平边距 = diameter × 0.146。
    // 顶部额外预留时间文本（~22px），故 top 取 diameter × 0.12；
    // 底部弧度较缓，取 diameter × 0.09。
    if (!layout.isRound) {
      return Padding(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
        child: child,
      );
    }
    final d = layout.diameter;
    return Padding(
      padding: EdgeInsets.fromLTRB(
        (d * 0.135).clamp(16.0, 44.0), // 水平：接近内接正方形
        (d * 0.12).clamp(22.0, 36.0), // 顶部：时间文本 + 上弧
        (d * 0.135).clamp(16.0, 44.0),
        (d * 0.12).clamp(22.0, 36.0), // 底部：与顶部一致满足 0.12 圆屏安全边距
      ),
      child: child,
    );
  }
}

/// One-shot physical reveal; key by track or panel, never by playback position.
class WatchSpringReveal extends StatefulWidget {
  const WatchSpringReveal({super.key, required this.child});
  final Widget child;

  @override
  State<WatchSpringReveal> createState() => _WatchSpringRevealState();
}

class _WatchSpringRevealState extends State<WatchSpringReveal>
    with SingleTickerProviderStateMixin {
  late final _motion = AnimationController.unbounded(vsync: this);
  bool _started = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (MediaQuery.disableAnimationsOf(context)) {
      _motion.value = 1;
      _started = true;
    } else if (!_started) {
      _started = true;
      _motion.animateWith(SpringSimulation(watchPlayerSpring, 0, 1, 0));
    }
  }

  @override
  void dispose() {
    _motion.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => AnimatedBuilder(
    animation: _motion,
    child: widget.child,
    builder: (_, child) => Transform.translate(
      offset: Offset(0, (1 - _motion.value) * 5),
      child: Opacity(opacity: _motion.value.clamp(0.0, 1.0), child: child),
    ),
  );
}
