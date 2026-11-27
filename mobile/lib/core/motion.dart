import 'dart:io' show Platform;
import 'dart:math' as math;

import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

/// Enables gentle continuous ambient floating motion in real app sessions.
///
/// Defaults off in `flutter test` so `WidgetTester.pumpAndSettle` does not spin
/// indefinitely unless a test explicitly overrides this provider.
final ambientMotionProvider = Provider<bool>(
  (ref) => kIsWeb || Platform.environment['FLUTTER_TEST'] != 'true',
  dependencies: const [],
);

/// Standard fade + subtle slide + scale transition builder for [AnimatedSwitcher].
Widget softSwitcherTransition(
  Widget child,
  Animation<double> animation, {
  Offset beginOffset = const Offset(0, 0.06),
  double beginScale = 0.96,
}) {
  final curved = CurvedAnimation(
    parent: animation,
    curve: Curves.easeOutCubic,
    reverseCurve: Curves.easeInCubic,
  );
  final opacity = animation.status == AnimationStatus.reverse
      ? curved
      : Tween<double>(begin: 0.08, end: 1.0).animate(curved);
  return FadeTransition(
    opacity: opacity,
    child: SlideTransition(
      position: Tween<Offset>(begin: beginOffset, end: Offset.zero).animate(curved),
      child: ScaleTransition(
        scale: Tween<double>(begin: beginScale, end: 1.0).animate(curved),
        child: child,
      ),
    ),
  );
}

/// Continuously applies a weightless hovering drift when [enabled] and OS
/// motion is allowed.
class FloatingDrift extends StatefulWidget {
  const FloatingDrift({
    required this.child,
    this.enabled = true,
    this.amplitude = 2.6,
    this.horizontalAmplitude = 1.0,
    this.phase = 0.0,
    this.period = const Duration(milliseconds: 3000),
    super.key,
  });

  final Widget child;
  final bool enabled;
  final double amplitude;
  final double horizontalAmplitude;
  final double phase;
  final Duration period;

  @override
  State<FloatingDrift> createState() => _FloatingDriftState();
}

class _FloatingDriftState extends State<FloatingDrift>
    with SingleTickerProviderStateMixin {
  late final AnimationController _controller = AnimationController(
    vsync: this,
    duration: widget.period,
  );

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _syncAnimation();
  }

  @override
  void didUpdateWidget(FloatingDrift oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.period != widget.period) {
      _controller.duration = widget.period;
    }
    _syncAnimation();
  }

  void _syncAnimation() {
    final active = widget.enabled && !MediaQuery.disableAnimationsOf(context);
    if (active) {
      if (!_controller.isAnimating) _controller.repeat();
    } else if (_controller.isAnimating || _controller.value != 0) {
      _controller
        ..stop()
        ..value = 0;
    }
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final active = widget.enabled && !MediaQuery.disableAnimationsOf(context);
    if (!active) return widget.child;
    return AnimatedBuilder(
      animation: _controller,
      builder: (context, child) {
        final angle = (_controller.value + widget.phase) * 2 * math.pi;
        final dy = math.sin(angle) * widget.amplitude;
        final dx = math.cos(angle * 0.7) * widget.horizontalAmplitude;
        final scale = 1.0 + 0.014 * math.sin(angle);
        return Transform.translate(
          offset: Offset(dx, dy),
          child: Transform.scale(scale: scale, child: child),
        );
      },
      child: widget.child,
    );
  }
}

/// Adds responsive spring press-scale feedback using a passive [Listener] so it
/// never steals gestures from underlying buttons or scrollables.
class PressScale extends StatefulWidget {
  const PressScale({
    required this.child,
    this.enabled = true,
    this.pressedScale = 0.94,
    super.key,
  });

  final Widget child;
  final bool enabled;
  final double pressedScale;

  @override
  State<PressScale> createState() => _PressScaleState();
}

class _PressScaleState extends State<PressScale> {
  bool _pressed = false;

  void _setPressed(bool next) {
    if (_pressed == next) return;
    setState(() => _pressed = next);
  }

  @override
  Widget build(BuildContext context) {
    final reduceMotion = MediaQuery.disableAnimationsOf(context);
    final active = widget.enabled && !reduceMotion;
    return Listener(
      behavior: HitTestBehavior.translucent,
      onPointerDown: active ? (_) => _setPressed(true) : null,
      onPointerUp: active ? (_) => _setPressed(false) : null,
      onPointerCancel: active ? (_) => _setPressed(false) : null,
      child: AnimatedScale(
        scale: active && _pressed ? widget.pressedScale : 1.0,
        duration: reduceMotion
            ? Duration.zero
            : Duration(milliseconds: _pressed ? 90 : 180),
        curve: _pressed ? Curves.easeOutCubic : Curves.easeOutBack,
        child: widget.child,
      ),
    );
  }
}

/// Smoothly fades, slides, and scales UI sections into view while preserving
/// immediate layout and hit-testing on frame 0.
class RevealTransition extends StatelessWidget {
  const RevealTransition({
    required this.visible,
    required this.child,
    this.alignment = Alignment.center,
    this.beginOffset = const Offset(0, 0.28),
    this.duration = const Duration(milliseconds: 200),
    super.key,
  });

  final bool visible;
  final Widget child;
  final AlignmentGeometry alignment;
  final Offset beginOffset;
  final Duration duration;

  @override
  Widget build(BuildContext context) {
    if (!visible) return const SizedBox.shrink();
    final reduceMotion = MediaQuery.disableAnimationsOf(context);
    if (reduceMotion) return child;
    return TweenAnimationBuilder<double>(
      key: ValueKey('reveal-${child.key ?? child.runtimeType}'),
      tween: Tween<double>(begin: 0, end: 1),
      duration: duration,
      curve: Curves.easeOutCubic,
      builder: (context, t, node) => Opacity(
        opacity: (0.15 + 0.85 * t).clamp(0.0, 1.0),
        child: Transform.translate(
          offset: Offset(
            beginOffset.dx * 24 * (1 - t),
            beginOffset.dy * 24 * (1 - t),
          ),
          child: Transform.scale(
            alignment: alignment,
            scale: 0.96 + 0.04 * t,
            child: node,
          ),
        ),
      ),
      child: child,
    );
  }
}
