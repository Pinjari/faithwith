import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';

import 'onboarding_tokens.dart';
import 'onboarding_widgets.dart';

/// Scene 1 — Welcome.
///
/// One quiet visual focal point (soft white-green glow and a fine-line olive
/// branch), expressive serif heading, concise welcome copy, Continue CTA, and
/// a secondary Skip intro action.
class ScenePause extends StatefulWidget {
  const ScenePause({
    required this.onBegin,
    required this.onSkip,
    super.key,
  });

  final VoidCallback onBegin;
  final VoidCallback onSkip;

  @override
  State<ScenePause> createState() => _ScenePauseState();
}

class _ScenePauseState extends State<ScenePause> with TickerProviderStateMixin {
  late final AnimationController _entrance = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 900),
  );
  late final AnimationController _breath = AnimationController(
    vsync: this,
    duration: OnboardingMotion.breathe,
  );
  bool _reduceMotion = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final reduce = OnboardingMotion.reduced(context);
    if (reduce == _reduceMotion && (_entrance.isAnimating || _breath.isAnimating)) {
      return;
    }
    _reduceMotion = reduce;
    _breath.stop();
    if (reduce) {
      _entrance.value = 1;
      _breath.value = 0.5;
    } else {
      _entrance.forward(from: 0);
      _breath.repeat(reverse: true);
    }
  }

  @override
  void dispose() {
    _entrance.dispose();
    _breath.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final palette = OnboardingPalette.of(context);
    final compact = MediaQuery.textScalerOf(context).scale(14) > 19;
    final visualSize = compact ? 168.0 : 228.0;
    return OnboardingSceneFrame(
      palette: palette,
      children: [
        const SizedBox(height: OnboardingSpace.gap1),
        Center(
          child: SizedBox(
            width: visualSize + 16,
            height: visualSize,
            child: Stack(
              alignment: Alignment.center,
              children: [
                AnimatedBuilder(
                  animation: _breath,
                  builder: (context, _) => CustomPaint(
                    size: Size.square(visualSize),
                    painter: _RingsPainter(
                      pulse: _breath.value,
                      palette: palette,
                      animate: !_reduceMotion,
                    ),
                  ),
                ),
                FadeTransition(
                  opacity: CurvedAnimation(
                    parent: _entrance,
                    curve: const Interval(0, 0.55, curve: Curves.easeOut),
                  ),
                  child: CustomPaint(
                    size: Size(visualSize * 0.54, visualSize * 0.68),
                    painter: _OliveBranchPainter(palette: palette),
                  ),
                ),
              ],
            ),
          ),
        ),
        const SizedBox(height: OnboardingSpace.gap4),
        StaggeredReveal(
          animation: _entrance,
          begin: 0.12,
          end: 0.68,
          child: Semantics(
            header: true,
            child: Text(
              'Take a breath. You’re welcome here.',
              style: onboardingDisplay(context, color: palette.ink),
            ),
          ),
        ),
        const SizedBox(height: OnboardingSpace.gap2),
        StaggeredReveal(
          animation: _entrance,
          begin: 0.28,
          end: 0.84,
          child: Text(
            'A place to ask honest questions, reflect on Scripture, and find '
            'words for prayer.',
            style: onboardingBody(context, color: palette.mutedInk),
          ),
        ),
      ],
      cta: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          StaggeredReveal(
            animation: _entrance,
            begin: 0.42,
            end: 1,
            child: OnboardingPrimaryCta(
              key: const Key('onboarding-primary-cta'),
              label: 'Continue',
              semanticLabel: 'Continue introduction',
              onPressed: widget.onBegin,
            ),
          ),
          const SizedBox(height: 6),
          Center(
            child: TextButton(
              key: const Key('onboarding-welcome-skip'),
              onPressed: widget.onSkip,
              style: TextButton.styleFrom(
                foregroundColor: palette.mutedInk,
                minimumSize: const Size(88, 48),
              ),
              child: const Text('Skip intro'),
            ),
          ),
        ],
      ),
    );
  }
}

class _RingsPainter extends CustomPainter {
  const _RingsPainter({
    required this.pulse,
    required this.palette,
    required this.animate,
  });

  final double pulse;
  final OnboardingPalette palette;
  final bool animate;

  @override
  void paint(Canvas canvas, Size size) {
    final center = size.center(Offset.zero);
    final base = size.shortestSide / 2;
    final scale = animate ? 0.94 + 0.12 * pulse : 1.0;

    canvas.drawCircle(
      center,
      base * 0.95 * scale,
      Paint()
        ..shader = RadialGradient(
          colors: [
            palette.ivory.withValues(alpha: 0.72),
            palette.ochre.withValues(alpha: 0.16),
            palette.ochre.withValues(alpha: 0),
          ],
          stops: const [0.0, 0.55, 1.0],
        ).createShader(Rect.fromCircle(center: center, radius: base)),
    );

    final rings = <(double, Color, double)>[
      (0.58, palette.oliveInk, 0.16),
      (0.76, palette.ochre, 0.20),
      (0.95, palette.oliveInk, 0.10),
    ];
    for (var i = 0; i < rings.length; i++) {
      final phase = animate ? (pulse + i * 0.16) % 1.0 : 0.5;
      final radius = base * rings[i].$1 * (animate ? 0.94 + 0.12 * phase : 1.0);
      canvas.drawCircle(
        center,
        radius,
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = i == 1 ? 1.4 : 1
          ..color = rings[i].$2.withValues(alpha: rings[i].$3),
      );
    }
  }

  @override
  bool shouldRepaint(_RingsPainter old) =>
      old.pulse != pulse || old.animate != animate || old.palette != palette;
}

class _OliveBranchPainter extends CustomPainter {
  const _OliveBranchPainter({required this.palette});

  final OnboardingPalette palette;

  @override
  void paint(Canvas canvas, Size size) {
    final w = size.width;
    final h = size.height;
    final stem = Path()
      ..moveTo(w * 0.50, h * 0.98)
      ..cubicTo(w * 0.33, h * 0.76, w * 0.67, h * 0.48, w * 0.50, h * 0.12)
      ..cubicTo(w * 0.485, h * 0.08, w * 0.475, h * 0.05, w * 0.465, h * 0.02);

    final stemPaint = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.3
      ..strokeCap = StrokeCap.round
      ..color = palette.oliveInk.withValues(alpha: 0.65);
    canvas.drawPath(stem, stemPaint);

    final metric = stem.computeMetrics().isEmpty
        ? null
        : stem.computeMetrics().first;
    if (metric == null) return;

    final leafFill = Paint()
      ..style = PaintingStyle.fill
      ..color = palette.oliveInk.withValues(alpha: 0.11);
    final leafStroke = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1
      ..color = palette.oliveInk.withValues(alpha: 0.55);
    final veinPaint = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 0.8
      ..color = palette.oliveInk.withValues(alpha: 0.38);
    const leaves = 9;
    for (var i = 0; i < leaves; i++) {
      final t = 0.10 + i * 0.100;
      final tangent = metric.getTangentForOffset(metric.length * t);
      if (tangent == null) continue;
      final side = i.isEven ? -1.0 : 1.0;
      final taper = 1 - (i / leaves) * 0.4;
      canvas.save();
      canvas.translate(tangent.position.dx, tangent.position.dy);
      canvas.rotate(tangent.angle + side * math.pi / 2.6);
      canvas.scale(taper);
      final leaf = Rect.fromCenter(
        center: Offset(0, -h * 0.095),
        width: w * 0.085,
        height: h * 0.145,
      );
      canvas.drawOval(leaf, leafFill);
      canvas.drawOval(leaf, leafStroke);
      canvas.drawLine(Offset(0, -h * 0.030), Offset(0, -h * 0.160), veinPaint);
      canvas.restore();
    }
  }

  @override
  bool shouldRepaint(_OliveBranchPainter old) => old.palette != palette;
}

/// Exposed for tests: the literal breathing range the rings use.
const onboardingBreathRange = (min: 0.94, max: 1.06);

double onboardingBreathScale(double pulse) =>
    onboardingBreathRange.min +
    (onboardingBreathRange.max - onboardingBreathRange.min) * pulse;
