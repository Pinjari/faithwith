import 'package:material_ui/material_ui.dart';

const _markGreen = Color(0xFF2C7A5A);
const _markSoftGreen = Color(0xFF8FD3AE);

/// The app's own small identity mark: a white field with three soft-green
/// strokes that read as both a rising path and an open conversation. It is
/// drawn rather than assembled from an icon font so it stays legible at 20 px
/// and works on light and dark headers.
class CompanionMark extends StatelessWidget {
  const CompanionMark({this.size = 28, this.semanticLabel, super.key});

  final double size;

  /// Set only where the mark stands alone. Beside a visible name it is
  /// decorative and stays out of the semantics tree.
  final String? semanticLabel;

  @override
  Widget build(BuildContext context) {
    final mark = SizedBox.square(
      dimension: size,
      child: DecoratedBox(
        decoration: BoxDecoration(
          shape: BoxShape.circle,
          color: const Color(0xFFFFFEFA),
          border: Border.all(
            color: _markSoftGreen.withValues(alpha: 0.55),
            width: size * 0.045,
          ),
          boxShadow: [
            BoxShadow(
              color: _markSoftGreen.withValues(alpha: 0.24),
              blurRadius: size * 0.22,
              offset: Offset(0, size * 0.05),
            ),
          ],
        ),
        child: Stack(
          children: [
            _stroke(size, 0.36, 0.20, _markSoftGreen),
            _stroke(size, 0.50, 0.38, _markGreen),
            _stroke(size, 0.64, 0.24, _markSoftGreen),
          ],
        ),
      ),
    );
    final label = semanticLabel;
    if (label == null) return ExcludeSemantics(child: mark);
    return Semantics(image: true, label: label, child: mark);
  }

  /// One rising stroke, drawn as a rounded rectangle. This deliberately avoids
  /// [Canvas.drawLine]: on some Android GPUs the line primitives in this widget
  /// were stretched into vertical bars across the screen.
  Widget _stroke(double unit, double x, double height, Color color) {
    final width = unit * 0.105;
    return Positioned(
      left: unit * x - width / 2,
      top: unit * (0.58 - height / 2),
      width: width,
      height: unit * height,
      child: DecoratedBox(
        decoration: BoxDecoration(
          color: color,
          borderRadius: BorderRadius.circular(width / 2),
        ),
      ),
    );
  }
}

/// A waveform-like "talk" glyph for the one composer control. It reads as
/// speech rather than a phone handset, and the enclosing control keeps an
/// explicit "Start voice conversation" label for TalkBack.
class TalkWaveIcon extends StatelessWidget {
  const TalkWaveIcon({this.size = 24, this.color, super.key});

  final double size;
  final Color? color;

  @override
  Widget build(BuildContext context) {
    final tint = color ?? IconTheme.of(context).color;
    return SizedBox.square(
      dimension: size,
      child: CustomPaint(painter: _WavePainter(tint ?? Colors.white)),
    );
  }
}

class _WavePainter extends CustomPainter {
  const _WavePainter(this.color);

  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    final paint = Paint()
      ..color = color
      ..strokeWidth = size.width * 0.11
      ..strokeCap = StrokeCap.round;
    final mid = size.height / 2;
    final heights = [0.24, 0.56, 0.38, 0.72, 0.30];
    final gap = size.width / (heights.length + 1);
    for (var i = 0; i < heights.length; i++) {
      final x = gap * (i + 1);
      final half = size.height * heights[i] / 2;
      canvas.drawLine(Offset(x, mid - half), Offset(x, mid + half), paint);
    }
  }

  @override
  bool shouldRepaint(covariant _WavePainter oldDelegate) =>
      oldDelegate.color != color;
}
