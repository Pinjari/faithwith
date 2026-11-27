import 'package:material_ui/material_ui.dart';

/// Editorial design tokens for the first-run story.
///
/// The onboarding deliberately keeps its warm, print-like palette instead of
/// borrowing the chat theme: parchment, ivory cards, linen strips, deep olive
/// sage for the voice of the app, and warm bronze for anything verified.
/// A calm night variant maps the same roles onto deep olive-grey surfaces so
/// the story never flashes a bright page at someone using dark mode.
@immutable
class OnboardingPalette {
  const OnboardingPalette({
    required this.parchment,
    required this.ivory,
    required this.linen,
    required this.olive,
    required this.oliveInk,
    required this.bronze,
    required this.bronzeInk,
    required this.ochre,
    required this.ink,
    required this.mutedInk,
    required this.hairline,
    required this.onOlive,
  });

  /// Warm Parchment (#FAF8F4) — the page everything sits on.
  final Color parchment;

  /// Crisp Ivory (#FFFFFF) — cards that carry Scripture or a choice.
  final Color ivory;

  /// Soft Linen (#F3EFE6) — quiet strips, privacy notes, background cards.
  final Color linen;

  /// Deep Olive Sage (#3E5C4E) — the app's speaking colour.
  final Color olive;

  /// Olive that stays readable as text on [parchment]/[ivory].
  final Color oliveInk;

  /// Warm Bronze (#8B6F4E) — the verified / trusted accent.
  final Color bronze;

  /// Bronze that stays readable as text on [parchment]/[ivory].
  final Color bronzeInk;

  /// Ochre Gold (#C69C6D) — the translucent highlight sweep.
  final Color ochre;

  final Color ink;
  final Color mutedInk;
  final Color hairline;

  /// Text and icons that sit on an [olive] fill.
  final Color onOlive;

  static const light = OnboardingPalette(
    parchment: Color(0xFFFAF7F0),
    ivory: Color(0xFFFFFFFF),
    linen: Color(0xFFEFF4EE),
    olive: Color(0xFF32654F),
    oliveInk: Color(0xFF285341),
    bronze: Color(0xFF8B6F4E),
    bronzeInk: Color(0xFF775C3E),
    ochre: Color(0xFF5D967B),
    ink: Color(0xFF1B201C),
    mutedInk: Color(0xFF59605A),
    hairline: Color(0xFFDDE3DC),
    onOlive: Color(0xFFFAF7F0),
  );

  static const dark = OnboardingPalette(
    parchment: Color(0xFF0F1512),
    ivory: Color(0xFF17201B),
    linen: Color(0xFF141C18),
    olive: Color(0xFF32654F),
    oliveInk: Color(0xFFA9C9B6),
    bronze: Color(0xFFDBAC56),
    bronzeInk: Color(0xFFE4C07A),
    ochre: Color(0xFF70AC8F),
    ink: Color(0xFFF3EFE6),
    mutedInk: Color(0xFFB7BEB9),
    hairline: Color(0xFF2B3831),
    onOlive: Color(0xFFFAF7F0),
  );

  static OnboardingPalette of(BuildContext context) =>
      Theme.of(context).brightness == Brightness.dark ? dark : light;
}

/// Motion policy for the story. Every decorative animation checks
/// [reduced] first; the content itself never waits on an animation.
abstract final class OnboardingMotion {
  static bool reduced(BuildContext context) =>
      MediaQuery.disableAnimationsOf(context);

  /// [duration], or [Duration.zero] when the platform asks for reduced motion.
  static Duration of(BuildContext context, Duration duration) =>
      reduced(context) ? Duration.zero : duration;

  static const chrome = Duration(milliseconds: 220);
  static const scene = Duration(milliseconds: 420);
  static const fadeIn = Duration(milliseconds: 300);
  static const fadeOut = Duration(milliseconds: 300);
  static const enter = Duration(milliseconds: 650);
  static const stagger = Duration(milliseconds: 70);
  static const breathe = Duration(milliseconds: 4500);
}

/// Layout constants shared by the scenes: 24px page margins, generous rhythm.
abstract final class OnboardingSpace {
  static const double page = 24;
  static const double gap1 = 8;
  static const double gap2 = 12;
  static const double gap3 = 16;
  static const double gap4 = 24;
  static const double gap5 = 32;
  static const double radiusCard = 20;
  static const double radiusPill = 999;
}

/// The story's serif display voice; body copy stays on the system sans.
TextStyle? onboardingDisplay(
  BuildContext context, {
  double size = 30,
  Color? color,
  double height = 1.18,
}) => Theme.of(context).textTheme.headlineSmall?.copyWith(
  fontFamily: 'serif',
  fontSize: size,
  height: height,
  fontWeight: FontWeight.w600,
  letterSpacing: -0.3,
  color: color,
);

TextStyle? onboardingBody(
  BuildContext context, {
  Color? color,
  double height = 1.5,
}) =>
    Theme.of(context).textTheme.bodyMedium
        ?.copyWith(height: height, color: color);
