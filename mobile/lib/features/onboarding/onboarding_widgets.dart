import 'package:material_ui/material_ui.dart';

import 'onboarding_tokens.dart';

/// Shared skeleton for a story scene: the content scrolls when space is tight
/// (small phones, large text) while the primary action stays pinned and
/// reachable above the safe area.
class OnboardingSceneFrame extends StatelessWidget {
  const OnboardingSceneFrame({
    required this.children,
    required this.cta,
    this.palette,
    super.key,
  });

  final List<Widget> children;
  final Widget cta;
  final OnboardingPalette? palette;

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Expanded(
          child: LayoutBuilder(
            builder: (context, constraints) => SingleChildScrollView(
              padding: const EdgeInsets.fromLTRB(
                OnboardingSpace.page,
                OnboardingSpace.gap2,
                OnboardingSpace.page,
                OnboardingSpace.gap2,
              ),
              // Vertically centre short scenes; taller scenes (large text,
              // compact phones) scroll from the top instead.
              child: ConstrainedBox(
                constraints: BoxConstraints(
                  minHeight: constraints.maxHeight - 16,
                ),
                child: Column(
                  mainAxisAlignment: MainAxisAlignment.center,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: children,
                ),
              ),
            ),
          ),
        ),
        Padding(
          padding: const EdgeInsets.fromLTRB(
            OnboardingSpace.page,
            OnboardingSpace.gap1,
            OnboardingSpace.page,
            OnboardingSpace.gap3,
          ),
          child: cta,
        ),
      ],
    );
  }
}

/// Deep olive pill-shaped action — the story's one obvious next step.
class OnboardingPrimaryCta extends StatelessWidget {
  const OnboardingPrimaryCta({
    required this.label,
    required this.onPressed,
    this.semanticLabel,
    super.key,
  });

  final String label;
  final VoidCallback? onPressed;
  final String? semanticLabel;

  @override
  Widget build(BuildContext context) {
    final palette = OnboardingPalette.of(context);
    return Semantics(
      container: true,
      excludeSemantics: true,
      button: true,
      enabled: onPressed != null,
      label: semanticLabel ?? label,
      onTap: onPressed,
      child: ConstrainedBox(
        constraints: const BoxConstraints(minHeight: 56),
        child: FilledButton(
          onPressed: onPressed,
          style: FilledButton.styleFrom(
            backgroundColor: palette.olive,
            foregroundColor: palette.onOlive,
            disabledBackgroundColor: palette.olive.withValues(alpha: 0.4),
            elevation: 0,
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(16),
            ),
          ),
          child: Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              Flexible(
                child: Text(
                  label,
                  textAlign: TextAlign.center,
                  style: const TextStyle(
                    fontSize: 16,
                    fontWeight: FontWeight.w600,
                    letterSpacing: 0.1,
                  ),
                ),
              ),
              const SizedBox(width: 8),
              const Icon(Icons.arrow_forward, size: 18),
            ],
          ),
        ),
      ),
    );
  }
}

/// Fade + 10px rise, driven by a parent entrance animation and an interval.
///
/// With reduced motion the parent is held at its end value, so content simply
/// appears where it belongs instead of sliding in.
class StaggeredReveal extends StatelessWidget {
  const StaggeredReveal({
    required this.animation,
    required this.begin,
    required this.end,
    required this.child,
    super.key,
  });

  final Animation<double> animation;
  final double begin;
  final double end;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final reduce = OnboardingMotion.reduced(context);
    final curve = CurvedAnimation(
      parent: animation,
      curve: Interval(begin, end, curve: Curves.easeOutCubic),
    );
    return AnimatedBuilder(
      animation: curve,
      builder: (context, child) {
        final t = reduce ? 1.0 : curve.value;
        return Opacity(
          opacity: t.clamp(0.0, 1.0),
          child: Transform.translate(
            offset: Offset(0, 10 * (1 - t)),
            child: child,
          ),
        );
      },
      child: child,
    );
  }
}

/// A quiet italic ascription used above editorial headlines.
class SceneEyebrow extends StatelessWidget {
  const SceneEyebrow(this.text, {super.key});

  final String text;

  @override
  Widget build(BuildContext context) {
    final palette = OnboardingPalette.of(context);
    return Text(
      text.toUpperCase(),
      style: TextStyle(
        fontSize: 11,
        letterSpacing: 1.6,
        fontWeight: FontWeight.w600,
        color: palette.mutedInk,
      ),
    );
  }
}

/// Card surface used for Scripture and choices.
class EditorialCard extends StatelessWidget {
  const EditorialCard({
    required this.child,
    this.padding = const EdgeInsets.all(OnboardingSpace.gap4),
    this.color,
    this.borderRadius = OnboardingSpace.radiusCard,
    this.border = true,
    super.key,
  });

  final Widget child;
  final EdgeInsetsGeometry padding;
  final Color? color;
  final double borderRadius;
  final bool border;

  @override
  Widget build(BuildContext context) {
    final palette = OnboardingPalette.of(context);
    return DecoratedBox(
      decoration: BoxDecoration(
        color: color ?? palette.ivory,
        borderRadius: BorderRadius.circular(borderRadius),
        border: border ? Border.all(color: palette.hairline) : null,
      ),
      child: Padding(padding: padding, child: child),
    );
  }
}
