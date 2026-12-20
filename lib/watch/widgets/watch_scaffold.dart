// Copyright (c) 2025-2026 mjiutang
// SPDX-License-Identifier: MIT
//
// 手表屏幕骨架 — TimeText、右滑返回、边缘滚动指示

import 'dart:async';

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/physics.dart' show SpringSimulation;

import '../utils/watch_layout.dart';
import 'watch_player_primitives.dart';

/// 手表屏幕骨架（Wear M3 风格）。
///
/// - 黑底 AMOLED
/// - 顶部 [WatchTimeText]（可关闭）
/// - [swipeBack] 开启后右滑返回（Wear 惯例），带跟手位移
/// - [scrollController] 传入后在右缘显示滚动位置指示
class WatchScaffold extends StatelessWidget {
  final Widget body;

  /// 是否显示顶部时间
  final bool showTime;

  /// 是否启用右滑返回手势
  final bool swipeBack;

  /// 关联的滚动控制器（显示边缘滚动位置指示）
  final ScrollController? scrollController;

  const WatchScaffold({
    super.key,
    required this.body,
    this.showTime = true,
    this.swipeBack = true,
    this.scrollController,
  });

  @override
  Widget build(BuildContext context) {
    final layout = WatchLayout.of(context);
    Widget content = showTime ? WatchPlayerInsets(child: body) : body;

    if (swipeBack) content = _SwipeBackWrapper(child: content);

    return Scaffold(
      backgroundColor: Colors.black,
      body: Stack(
        children: [
          Padding(
            padding: EdgeInsets.only(top: showTime && !layout.isRound ? 12 : 0),
            child: content,
          ),
          if (showTime)
            Positioned(
              top: layout.isRound ? 6 : 4,
              left: 0,
              right: 0,
              child: const WatchTimeText(),
            ),
          if (scrollController != null)
            _EdgeScrollIndicator(
              controller: scrollController!,
              isRound: layout.isRound,
            ),
        ],
      ),
    );
  }
}

/// 顶部时间（Wear M3 TimeText 的 Flutter 版），每分钟自更新。
class WatchTimeText extends StatefulWidget {
  const WatchTimeText({super.key});

  @override
  State<WatchTimeText> createState() => _WatchTimeTextState();
}

class _WatchTimeTextState extends State<WatchTimeText> {
  Timer? _timer;
  DateTime _now = DateTime.now();

  @override
  void initState() {
    super.initState();
    _scheduleTick();
  }

  void _scheduleTick() {
    // 对齐到下一分钟边界，减少漂移
    final now = DateTime.now();
    final delay = Duration(
      seconds: 60 - now.second,
      milliseconds: -now.millisecond,
    );
    _timer = Timer(delay, () {
      if (!mounted) return;
      setState(() => _now = DateTime.now());
      _scheduleTick();
    });
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final h = _now.hour.toString().padLeft(2, '0');
    final m = _now.minute.toString().padLeft(2, '0');
    return Center(
      child: Text(
        '$h:$m',
        style: TextStyle(
          fontSize: 12,
          fontWeight: FontWeight.w500,
          color: Theme.of(context).colorScheme.onSurface.withValues(alpha: 0.9),
          fontFeatures: const [FontFeature.tabularFigures()],
        ),
      ),
    );
  }
}

/// 右滑返回：跟手平移，超过阈值或快速甩动时返回上一页。
///
/// 仅在左缘 [edgeZoneRatio] 内的横滑才接管返回手势，
/// 内容区的横向拖动（如进度条拖拽）不受干扰。
class _SwipeBackWrapper extends StatefulWidget {
  final Widget child;
  const _SwipeBackWrapper({required this.child});

  @override
  State<_SwipeBackWrapper> createState() => _SwipeBackWrapperState();
}

/// 只在屏幕左缘参与手势竞争的水平拖拽识别器。
///
/// [GestureDetector] 默认的 [HorizontalDragGestureRecognizer] 会抢占
/// 所有横滑事件，导致内容区的横滑（播放器拖拽进度等）失效。
/// 此识别器在 [addPointer] 阶段检查触点位置，不在左缘时不加入手势竞争。
class _EdgeHorizontalDragRecognizer extends HorizontalDragGestureRecognizer {
  _EdgeHorizontalDragRecognizer({required this.edgeWidth});

  /// 左缘命中区域宽度（全局坐标）
  final double edgeWidth;

  @override
  void addPointer(PointerDownEvent event) {
    if (event.position.dx <= edgeWidth) {
      super.addPointer(event);
    }
    // 不在左缘时不调用 super → 不加入手势竞争，事件留给内容区
  }
}

class _SwipeBackWrapperState extends State<_SwipeBackWrapper>
    with TickerProviderStateMixin {
  double _drag = 0;
  AnimationController? _resetController;
  bool _edge = false;

  @override
  void dispose() {
    _resetController?.dispose();
    super.dispose();
  }

  void _animateBack() {
    _resetController?.dispose();
    _resetController = null;
    if (_drag == 0 || MediaQuery.disableAnimationsOf(context)) {
      setState(() => _drag = 0);
      return;
    }
    final controller = _resetController = AnimationController.unbounded(
      vsync: this,
    );
    controller.addListener(() {
      if (mounted) {
        setState(() => _drag = controller.value.clamp(0.0, double.infinity));
      }
    });
    controller.animateWith(SpringSimulation(watchPlayerSpring, _drag, 0, 0));
  }

  @override
  Widget build(BuildContext context) {
    final width = MediaQuery.of(context).size.width;
    return RawGestureDetector(
      // translucent：即使子组件未命中（如 Padding 边距区），探测器也能收到事件。
      // deferToChild 会导致左缘 padding 区触摸丢失 → 返回手势在窄条外完全失灵。
      behavior: HitTestBehavior.translucent,
      gestures: <Type, GestureRecognizerFactory>{
        _EdgeHorizontalDragRecognizer:
            GestureRecognizerFactoryWithHandlers<_EdgeHorizontalDragRecognizer>(
          // 边缘区放宽到 32%：圆屏左侧弧度压缩了实际可触宽度，
          // 18% 在圆屏上仅约 11px 有效条带，用户根本摸不到。
          () => _EdgeHorizontalDragRecognizer(edgeWidth: width * .32),
          (_EdgeHorizontalDragRecognizer instance) {
            instance
              ..onDown = (d) {
                _edge = true;
                _resetController?.stop();
              }
              ..onUpdate = (details) {
                if (!_edge) return;
                // 只响应向右（返回方向）的拖动
                final next = _drag + details.delta.dx;
                if (next > 0) setState(() => _drag = next);
              }
              ..onEnd = (details) {
                if (!_edge) return;
                final velocity = details.primaryVelocity ?? 0;
                // 手表屏小，阈值降低：拖 25% 屏宽 或 速度 > 350 即返回
                if (_drag > width * 0.25 || velocity > 350) {
                  Navigator.of(context).maybePop();
                } else {
                  _animateBack();
                }
              }
              ..onCancel = () {
                if (_edge) _animateBack();
              };
          },
        ),
      },
      child: Transform.translate(
        offset: Offset(_drag, 0),
        child: Opacity(
          opacity: (1 - _drag / width * 0.4).clamp(0.6, 1.0),
          child: widget.child,
        ),
      ),
    );
  }
}

/// 右缘滚动位置指示（Wear M3 PositionIndicator 简化版）。
class _EdgeScrollIndicator extends StatelessWidget {
  final ScrollController controller;
  final bool isRound;

  const _EdgeScrollIndicator({required this.controller, this.isRound = true});

  @override
  Widget build(BuildContext context) {
    return Positioned(
      right: isRound ? 3 : 2,
      top: 0,
      bottom: 0,
      child: AnimatedBuilder(
        animation: controller,
        builder: (context, _) {
          if (!controller.hasClients ||
              !controller.position.hasContentDimensions) {
            return const SizedBox.shrink();
          }
          final max = controller.position.maxScrollExtent;
          if (max <= 0) return const SizedBox.shrink();
          final fraction = (controller.offset / max).clamp(0.0, 1.0);
          return LayoutBuilder(
            builder: (context, constraints) {
              const thumbHeight = 28.0;
              final travel = constraints.maxHeight - thumbHeight;
              return Align(
                alignment: Alignment.topCenter,
                child: Padding(
                  padding: EdgeInsets.only(top: travel * fraction),
                  child: Container(
                    width: 3,
                    height: thumbHeight,
                    decoration: BoxDecoration(
                      color: Theme.of(
                        context,
                      ).colorScheme.onSurface.withValues(alpha: 0.35),
                      borderRadius: BorderRadius.circular(1.5),
                    ),
                  ),
                ),
              );
            },
          );
        },
      ),
    );
  }
}
