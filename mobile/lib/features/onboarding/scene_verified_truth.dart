import 'package:material_ui/material_ui.dart';

import 'onboarding_tokens.dart';
import 'onboarding_widgets.dart';

/// The verse this scene renders, kept as data so copy review and tests read
/// the same strings.
abstract final class VerifiedTruth {
  static const reference = 'Matthew 11:28';
  static const translation = 'BSB';
  static const verse =
      'Come to Me, all you who are weary and burdened, and I will give you '
      'rest.';
  static const contextReference = 'Matthew 11:29';
  static const contextVerse =
      'Take My yoke upon you and learn from Me, for I am gentle and humble in '
      'heart, and you will find rest for your souls.';
}

/// Scene 2 — Verified Truth.
///
/// An ivory Scripture card rises over a faint context card. At 350ms the warm
/// bronze rule draws down the left edge, the "Verified · BSB" pill springs in,
/// and an ochre highlight sweeps behind the verse. The context verse expands
/// inline with `AnimatedSize` when the reader asks for it.
class SceneVerifiedTruth extends StatefulWidget {
  const SceneVerifiedTruth({
    required this.onContinue,
    this.initialExpanded = false,
    super.key,
  });

  final VoidCallback onContinue;
  final bool initialExpanded;

  @override
  State<SceneVerifiedTruth> createState() => _SceneVerifiedTruthState();
}

class _SceneVerifiedTruthState extends State<SceneVerifiedTruth>
    with SingleTickerProviderStateMixin {
  late final AnimationController _choreography = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 2200),
  );
  late bool _expanded = widget.initialExpanded;
  bool _started = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_started) return;
    _started = true;
    if (OnboardingMotion.reduced(context)) {
      _choreography.value = 1;
    } else {
      _choreography.forward(from: 0);
    }
  }

  @override
  void dispose() {
    _choreography.dispose();
    super.dispose();
  }

  /// Maps a wall-clock moment to the controller's 0..1 progress.
  static const _rise = Interval(0, 520 / 2200, curve: Curves.easeOutCubic);
  static const _bar = Interval(
    350 / 2200,
    900 / 2200,
    curve: Curves.easeOutCubic,
  );
  static const _pill = Interval(
    350 / 2200,
    820 / 2200,
    curve: Curves.easeOutBack,
  );
  static const _sweep = Interval(
    900 / 2200,
    1700 / 2200,
    curve: Curves.easeInOutCubic,
  );

  void _toggleContext() {
    setState(() => _expanded = !_expanded);
  }

  @override
  Widget build(BuildContext context) {
    final palette = OnboardingPalette.of(context);
    final reduce = OnboardingMotion.reduced(context);

    return OnboardingSceneFrame(
      palette: palette,
      children: [
        const SizedBox(height: OnboardingSpace.gap2),
        SceneEyebrow('Verified truth'),
        const SizedBox(height: 6),
        Semantics(
          header: true,
          child: Text(
            'Verified Scripture cards.',
            style: onboardingDisplay(context, color: palette.ink),
          ),
        ),
        const SizedBox(height: OnboardingSpace.gap2),
        Text(
          'Citations are checked against a labeled Bible, so encouragement '
          'never quietly becomes Scripture.',
          style: onboardingBody(context, color: palette.mutedInk),
        ),
        const SizedBox(height: OnboardingSpace.gap4),
        AnimatedBuilder(
          animation: _choreography,
          builder: (context, _) {
            final rise = _rise.transform(_choreography.value);
            return Opacity(
              opacity: reduce ? 1 : rise.clamp(0.0, 1.0),
              child: Transform.translate(
                offset: Offset(0, 18 * (1 - (reduce ? 1 : rise))),
                // The whole card lifts the panel, not just the link beneath
                // it: the card is the thing people instinctively tap.
                child: GestureDetector(
                  behavior: HitTestBehavior.opaque,
                  onTap: _toggleContext,
                  child: _buildCard(context, palette),
                ),
              ),
            );
          },
        ),
        const SizedBox(height: OnboardingSpace.gap2),
        Align(
          alignment: AlignmentDirectional.centerStart,
          child: TextButton(
            key: const Key('verified-context-toggle'),
            onPressed: _toggleContext,
            style: TextButton.styleFrom(
              foregroundColor: palette.oliveInk,
              padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 8),
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Flexible(
                  child: Text(
                    _expanded
                        ? 'Hide full context'
                        : 'Tap to read full context',
                    style: const TextStyle(
                      fontSize: 13.5,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
                const SizedBox(width: 6),
                Icon(
                  _expanded ? Icons.expand_less : Icons.arrow_forward,
                  size: 16,
                ),
              ],
            ),
          ),
        ),
        AnimatedSize(
          duration: OnboardingMotion.of(
            context,
            const Duration(milliseconds: 320),
          ),
          curve: Curves.easeOutCubic,
          alignment: AlignmentDirectional.topCenter,
          child: _expanded
              ? Padding(
                  padding: const EdgeInsets.only(top: OnboardingSpace.gap1),
                  child: _ContextPanel(palette: palette),
                )
              : const SizedBox(width: double.infinity),
        ),
        const SizedBox(height: OnboardingSpace.gap3),
        Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Icon(Icons.verified_outlined, size: 18, color: palette.bronzeInk),
            const SizedBox(width: 8),
            Expanded(
              child: Text(
                'If a reference cannot be verified, it is shown as unverified — '
                'not as Scripture.',
                style: onboardingBody(
                  context,
                  color: palette.mutedInk,
                  height: 1.45,
                ),
              ),
            ),
          ],
        ),
      ],
      cta: OnboardingPrimaryCta(
        label: 'Continue',
        onPressed: widget.onContinue,
      ),
    );
  }

  Widget _buildCard(BuildContext context, OnboardingPalette palette) {
    final bar = _bar;
    final pill = _pill;
    final sweep = _sweep;

    return Stack(
      children: [
        // Faint context card the Scripture card rises above: the ivory card is
        // inset into a linen sheet, so the sheet peeks out at the bottom and
        // right like a page beneath a page.
        Positioned.fill(
          child: DecoratedBox(
            decoration: BoxDecoration(
              color: palette.linen,
              borderRadius: BorderRadius.circular(
                OnboardingSpace.radiusCard + 2,
              ),
              border: Border.all(color: palette.hairline),
            ),
          ),
        ),
        Padding(
          padding: const EdgeInsets.only(right: 10, bottom: 12),
          child: EditorialCard(
            padding: const EdgeInsets.fromLTRB(22, 22, 22, 24),
            child: Stack(
              children: [
                Positioned(
                  left: 0,
                  top: 2,
                  bottom: 2,
                  child: AnimatedBuilder(
                    animation: _choreography,
                    builder: (context, _) {
                      final t = bar.transform(_choreography.value);
                      return LayoutBuilder(
                        builder: (context, constraints) => Align(
                          alignment: AlignmentDirectional.topCenter,
                          child: Container(
                            width: 3,
                            height: constraints.maxHeight * t.clamp(0.0, 1.0),
                            decoration: BoxDecoration(
                              color: palette.bronze,
                              borderRadius: BorderRadius.circular(2),
                            ),
                          ),
                        ),
                      );
                    },
                  ),
                ),
                Padding(
                  padding: const EdgeInsetsDirectional.only(start: 16),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Wrap(
                        spacing: 8,
                        runSpacing: 6,
                        alignment: WrapAlignment.spaceBetween,
                        crossAxisAlignment: WrapCrossAlignment.center,
                        children: [
                          Text(
                            '${VerifiedTruth.reference} · '
                            '${VerifiedTruth.translation}',
                            style: TextStyle(
                              fontSize: 12,
                              letterSpacing: 0.6,
                              fontWeight: FontWeight.w700,
                              color: palette.bronzeInk,
                            ),
                          ),
                          AnimatedBuilder(
                            animation: _choreography,
                            builder: (context, _) {
                              final t = pill.transform(_choreography.value);
                              return Transform.scale(
                                scale: 0.55 + 0.45 * t,
                                alignment: AlignmentDirectional.centerEnd,
                                child: Opacity(
                                  opacity: t.clamp(0.0, 1.0),
                                  child: const _VerifiedPill(),
                                ),
                              );
                            },
                          ),
                        ],
                      ),
                      const SizedBox(height: 12),
                      AnimatedBuilder(
                        animation: _choreography,
                        builder: (context, child) => _HighlightedVerse(
                          text: VerifiedTruth.verse,
                          fraction: sweep.transform(_choreography.value),
                          palette: palette,
                          animate: !OnboardingMotion.reduced(context),
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
        ),
      ],
    );
  }
}

/// Ochre wash that sweeps left-to-right behind the verse text.
class _HighlightedVerse extends StatelessWidget {
  const _HighlightedVerse({
    required this.text,
    required this.fraction,
    required this.palette,
    required this.animate,
  });

  final String text;
  final double fraction;
  final OnboardingPalette palette;
  final bool animate;

  @override
  Widget build(BuildContext context) {
    final style = TextStyle(
      fontFamily: 'serif',
      fontSize: 19,
      height: 1.5,
      color: palette.ink,
    );
    if (!animate) {
      return Text(text, style: style);
    }
    return Stack(
      children: [
        Positioned.fill(
          child: ClipRect(
            child: Align(
              alignment: AlignmentDirectional.centerStart,
              child: FractionallySizedBox(
                widthFactor: fraction.clamp(0.0, 1.0),
                heightFactor: 1,
                child: ColoredBox(color: palette.ochre.withValues(alpha: 0.15)),
              ),
            ),
          ),
        ),
        Text(text, style: style),
      ],
    );
  }
}

class _VerifiedPill extends StatelessWidget {
  const _VerifiedPill();

  @override
  Widget build(BuildContext context) {
    final palette = OnboardingPalette.of(context);
    return Semantics(
      label: 'Verified against the Berean Standard Bible',
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 4),
        decoration: BoxDecoration(
          color: palette.linen,
          borderRadius: BorderRadius.circular(OnboardingSpace.radiusPill),
          border: Border.all(color: palette.bronze.withValues(alpha: 0.45)),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(
              Icons.check_circle_outline,
              size: 13,
              color: palette.bronzeInk,
            ),
            const SizedBox(width: 4),
            Flexible(
              child: Text(
                'Verified · BSB',
                softWrap: true,
                style: TextStyle(
                  fontSize: 10.5,
                  fontWeight: FontWeight.w700,
                  letterSpacing: 0.2,
                  color: palette.bronzeInk,
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _ContextPanel extends StatelessWidget {
  const _ContextPanel({required this.palette});

  final OnboardingPalette palette;

  @override
  Widget build(BuildContext context) {
    return DecoratedBox(
      decoration: BoxDecoration(
        color: palette.linen,
        borderRadius: BorderRadius.circular(OnboardingSpace.radiusCard),
        border: Border.all(color: palette.hairline),
      ),
      child: Padding(
        padding: const EdgeInsets.all(OnboardingSpace.gap3),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Expanded(
                  child: Text(
                    '${VerifiedTruth.contextReference} · '
                    '${VerifiedTruth.translation}',
                    style: TextStyle(
                      fontSize: 11.5,
                      letterSpacing: 0.5,
                      fontWeight: FontWeight.w700,
                      color: palette.oliveInk,
                    ),
                  ),
                ),
                Icon(
                  Icons.menu_book_outlined,
                  size: 15,
                  color: palette.oliveInk,
                ),
              ],
            ),
            const SizedBox(height: 6),
            Text(
              VerifiedTruth.contextVerse,
              style: TextStyle(
                fontFamily: 'serif',
                fontSize: 15.5,
                height: 1.5,
                color: palette.ink,
              ),
            ),
          ],
        ),
      ),
    );
  }
}
