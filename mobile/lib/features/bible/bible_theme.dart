import 'package:material_ui/material_ui.dart';

import '../../core/bible/bible_models.dart';
import '../../core/theme.dart';

class BibleReadingPalette {
  const BibleReadingPalette({
    required this.background,
    required this.text,
    required this.mutedText,
    required this.headingAccent,
    required this.redLetter,
    required this.selectionBackground,
    required this.selectionUnderline,
    required this.targetFlash,
    required this.isDark,
  });

  final Color background;
  final Color text;
  final Color mutedText;
  final Color headingAccent;
  final Color redLetter;
  final Color selectionBackground;
  final Color selectionUnderline;
  final Color targetFlash;
  final bool isDark;

  static BibleReadingPalette resolve(
    BuildContext context,
    BibleReadingTheme setting,
  ) {
    final theme = Theme.of(context);
    final systemDark = theme.brightness == Brightness.dark;
    final effective = switch (setting) {
      BibleReadingTheme.system =>
        systemDark ? BibleReadingTheme.dark : BibleReadingTheme.light,
      _ => setting,
    };

    switch (effective) {
      case BibleReadingTheme.sepia:
        return const BibleReadingPalette(
          background: Color(0xFFF4ECD8),
          text: Color(0xFF3B2F22),
          mutedText: Color(0xFF6E5D4B),
          headingAccent: Color(0xFF8C621E),
          redLetter: Color(0xFF9E2A2B),
          selectionBackground: Color(0x288C621E),
          selectionUnderline: Color(0xFF8C621E),
          targetFlash: Color(0x44B5832E),
          isDark: false,
        );
      case BibleReadingTheme.dark:
        return BibleReadingPalette(
          background: const Color(0xFF0F1512),
          text: const Color(0xFFECEAE3),
          mutedText: const Color(0xFFA5B0A9),
          headingAccent: CompanionTheme.scriptureGoldDark,
          redLetter: const Color(0xFFE58A8A),
          selectionBackground: CompanionTheme.scriptureGoldDark.withValues(
            alpha: 0.22,
          ),
          selectionUnderline: CompanionTheme.scriptureGoldDark,
          targetFlash: CompanionTheme.scriptureGoldDark.withValues(alpha: 0.35),
          isDark: true,
        );
      case BibleReadingTheme.light:
      case BibleReadingTheme.system:
        return BibleReadingPalette(
          background: const Color(0xFFFAF7F0),
          text: const Color(0xFF1E2420),
          mutedText: const Color(0xFF5D6660),
          headingAccent: CompanionTheme.scriptureGoldLight,
          redLetter: const Color(0xFF9E2A2B),
          selectionBackground: CompanionTheme.scriptureGoldLight.withValues(
            alpha: 0.16,
          ),
          selectionUnderline: CompanionTheme.scriptureGoldLight,
          targetFlash: CompanionTheme.scriptureGoldLight.withValues(alpha: 0.30),
          isDark: false,
        );
    }
  }

  /// Soft, AA-contrast-safe highlight background tint for each color.
  Color highlightTint(BibleHighlightColor color) {
    if (isDark) {
      return switch (color) {
        BibleHighlightColor.yellow => const Color(0x3DB5942E),
        BibleHighlightColor.green => const Color(0x3D3E8E63),
        BibleHighlightColor.blue => const Color(0x3D4178B8),
        BibleHighlightColor.pink => const Color(0x3DB85679),
        BibleHighlightColor.purple => const Color(0x3D7E5BB5),
      };
    }
    return switch (color) {
      BibleHighlightColor.yellow => const Color(0x4DF7D969),
      BibleHighlightColor.green => const Color(0x458CD9A8),
      BibleHighlightColor.blue => const Color(0x458CC4F2),
      BibleHighlightColor.pink => const Color(0x45F2A2BF),
      BibleHighlightColor.purple => const Color(0x45C5A3F2),
    };
  }

  static Color swatchColor(BibleHighlightColor color) => switch (color) {
    BibleHighlightColor.yellow => const Color(0xFFE5BE3B),
    BibleHighlightColor.green => const Color(0xFF4CA873),
    BibleHighlightColor.blue => const Color(0xFF4D8ED6),
    BibleHighlightColor.pink => const Color(0xFFD96B93),
    BibleHighlightColor.purple => const Color(0xFF926AD6),
  };
}

String formatStorageMb(int bytes) {
  if (bytes <= 0) return '0 MB';
  final mb = bytes / (1024 * 1024);
  if (mb < 0.1) return '< 0.1 MB';
  return '${mb.toStringAsFixed(1)} MB';
}
