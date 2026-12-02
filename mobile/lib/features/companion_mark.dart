import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';

const faithWithIconAsset = 'assets/brand/faith_with_icon.webp';
const _markBorder = Color(0xFFD4B46A);

/// The Faith With app emblem rendered from the bundled brand icon asset so
/// onboarding, sign-in, Home, Settings, and Profile share the same golden dove
/// and open Scripture mark as the Android and iOS launcher icons.
class CompanionMark extends StatelessWidget {
  const CompanionMark({
    this.size = 28,
    this.rounded = false,
    this.semanticLabel,
    super.key,
  });

  final double size;

  /// Uses app-icon squircle corners when true and a circle when false.
  final bool rounded;

  /// Set only where the mark stands alone. Beside a visible name it is
  /// decorative and stays out of the semantics tree.
  final String? semanticLabel;

  @override
  Widget build(BuildContext context) {
    final shapeRadius = rounded ? size * 0.24 : size / 2;
    final mark = SizedBox.square(
      dimension: size,
      child: DecoratedBox(
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(shapeRadius),
          border: Border.all(
            color: _markBorder.withValues(alpha: 0.45),
            width: math.max(1, size * 0.025),
          ),
          boxShadow: [
            BoxShadow(
              color: _markBorder.withValues(alpha: 0.22),
              blurRadius: size * 0.20,
              offset: Offset(0, size * 0.05),
            ),
          ],
        ),
        child: ClipRRect(
          borderRadius: BorderRadius.circular(shapeRadius),
          child: Image.asset(
            faithWithIconAsset,
            width: size,
            height: size,
            fit: BoxFit.cover,
            filterQuality: FilterQuality.medium,
            excludeFromSemantics: true,
          ),
        ),
      ),
    );
    final label = semanticLabel;
    if (label == null) return ExcludeSemantics(child: mark);
    return Semantics(image: true, label: label, child: mark);
  }
}

/// A waveform-like "talk" glyph for the one composer control. It reads as
/// speech rather than a phone handset, and the enclosing control keeps an
/// explicit "Start voice conversation" label for TalkBack.
class TalkWaveIcon extends StatefulWidget {
  const TalkWaveIcon({
    this.size = 24,
    this.color,
    this.animate = false,
    super.key,
  });

  final double size;
  final Color? color;
  final bool animate;

  @override
  State<TalkWaveIcon> createState() => _TalkWaveIconState();
}

class _TalkWaveIconState extends State<TalkWaveIcon>
    with SingleTickerProviderStateMixin {
  late final AnimationController _controller = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 1800),
  );

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _sync();
  }

  @override
  void didUpdateWidget(TalkWaveIcon oldWidget) {
    super.didUpdateWidget(oldWidget);
    _sync();
  }

  void _sync() {
    final active = widget.animate && !MediaQuery.disableAnimationsOf(context);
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
    final tint = widget.color ?? IconTheme.of(context).color ?? Colors.white;
    final active = widget.animate && !MediaQuery.disableAnimationsOf(context);
    if (!active) {
      return SizedBox.square(
        dimension: widget.size,
        child: CustomPaint(painter: _WavePainter(tint, phase: 0, animate: false)),
      );
    }
    return AnimatedBuilder(
      animation: _controller,
      builder: (context, _) => SizedBox.square(
        dimension: widget.size,
        child: CustomPaint(
          painter: _WavePainter(
            tint,
            phase: _controller.value * 2 * math.pi,
            animate: true,
          ),
        ),
      ),
    );
  }
}

class _WavePainter extends CustomPainter {
  const _WavePainter(
    this.color, {
    required this.phase,
    required this.animate,
  });

  final Color color;
  final double phase;
  final bool animate;

  @override
  void paint(Canvas canvas, Size size) {
    final paint = Paint()
      ..color = color
      ..strokeWidth = size.width * 0.11
      ..strokeCap = StrokeCap.round;
    final mid = size.height / 2;
    const heights = [0.24, 0.56, 0.38, 0.72, 0.30];
    final gap = size.width / (heights.length + 1);
    for (var i = 0; i < heights.length; i++) {
      final ripple = animate ? 0.14 * math.sin(phase + i * 0.85) : 0.0;
      final level = (heights[i] + ripple).clamp(0.18, 0.88);
      final x = gap * (i + 1);
      final half = size.height * level / 2;
      canvas.drawLine(Offset(x, mid - half), Offset(x, mid + half), paint);
    }
  }

  @override
  bool shouldRepaint(covariant _WavePainter oldDelegate) =>
      oldDelegate.color != color ||
      oldDelegate.phase != phase ||
      oldDelegate.animate != animate;
}

/// Calm animated splash/loading screen displaying the app icon with a gentle
/// breathing pulse while authentication or initial state loads.
class CompanionSplashScreen extends StatefulWidget {
  const CompanionSplashScreen({super.key});

  @override
  State<CompanionSplashScreen> createState() => _CompanionSplashScreenState();
}

class _CompanionSplashScreenState extends State<CompanionSplashScreen>
    with SingleTickerProviderStateMixin {
  late final AnimationController _controller = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 1800),
  );

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (MediaQuery.disableAnimationsOf(context)) {
      _controller.stop();
      _controller.value = 0.0;
    } else if (!_controller.isAnimating) {
      _controller.repeat(reverse: true);
    }
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final reduceMotion = MediaQuery.disableAnimationsOf(context);
    return Scaffold(
      key: const Key('companion-splash-screen'),
      body: Center(
        child: AnimatedBuilder(
          animation: _controller,
          builder: (context, child) {
            final t = reduceMotion
                ? 0.0
                : Curves.easeInOutSine.transform(_controller.value);
            final scale = 0.96 + (0.06 * t);
            final glowAlpha = 0.14 + (0.20 * t);
            return Transform.scale(
              scale: scale,
              child: Container(
                padding: const EdgeInsets.all(14),
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  boxShadow: [
                    BoxShadow(
                      color: _markBorder.withValues(alpha: glowAlpha),
                      blurRadius: 28 + (14 * t),
                      spreadRadius: 2 + (4 * t),
                    ),
                  ],
                ),
                child: child,
              ),
            );
          },
          child: const CompanionMark(
            size: 88,
            rounded: true,
            semanticLabel: 'Faith With',
          ),
        ),
      ),
    );
  }
}
