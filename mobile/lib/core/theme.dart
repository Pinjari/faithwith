import 'package:material_ui/material_ui.dart';

/// Shared design tokens for the whole app: one brand seed, one spacing scale,
/// one radius scale and one typography ramp, applied identically to the light
/// and the dark theme so screens never need to fork their styling.
///
/// Colour rules the screens follow:
/// - brand green (`primary`) is reserved for identity and the speaking call,
/// - containers (`primaryContainer`, `secondaryContainer`) tint grouped
///   content, never bare text,
/// - `error` is reserved for crisis guidance and destructive controls.
abstract final class CompanionTheme {
  /// Brand pine green. The light theme keeps the warm paper surface the
  /// original app shipped with; the dark theme is a calm, slightly warm
  /// deep-green grey instead of pure black.
  static const Color seed = Color(0xFF32654F);
  static const Color _lightSurface = Color(0xFFFAF7F0);
  static const Color _darkSurface = Color(0xFF0F1512);

  /// Scripture accent: warm golden-amber evoking illuminated manuscripts
  /// and traditional leather Bible bookmark ribbons.
  static const Color scriptureGoldLight = Color(0xFFB5832E);
  static const Color scriptureGoldDark = Color(0xFFDBAC56);

  /// Returns the appropriate scripture accent for the active brightness.
  static Color scriptureAccent(BuildContext context) =>
      Theme.of(context).brightness == Brightness.dark
      ? scriptureGoldDark
      : scriptureGoldLight;

  /// Radius scale. Small: chips, badges. Medium: bubbles, cards, inputs.
  /// Large: panels, sheets, dialogs.
  static const double radiusSm = 10;
  static const double radiusMd = 16;
  static const double radiusLg = 22;
  static const double radiusXl = 26;

  /// Spacing scale used across screens so vertical rhythm stays consistent.
  static const double space1 = 4;
  static const double space2 = 8;
  static const double space3 = 12;
  static const double space4 = 16;
  static const double space5 = 20;
  static const double space6 = 24;

  /// Calm durations for small transitions (notices, colour crossfades).
  static const Duration transition = Duration(milliseconds: 220);

  static ThemeData light() =>
      _theme(ColorScheme.fromSeed(seedColor: seed, surface: _lightSurface));

  static ThemeData dark() => _theme(
    ColorScheme.fromSeed(
      seedColor: seed,
      brightness: Brightness.dark,
      surface: _darkSurface,
    ),
  );

  static ThemeData _theme(ColorScheme colors) {
    // Serif for display sizes only: it reads as calm and editorial where the
    // app speaks in its own voice (headers, the daily verse, the call state).
    // Everything interactive stays on the default sans.
    final textTheme = _serifDisplay(ThemeData(colorScheme: colors).textTheme);

    final radiusMdShape = RoundedRectangleBorder(
      borderRadius: BorderRadius.circular(radiusMd),
    );

    return ThemeData(
      useMaterial3: true,
      colorScheme: colors,
      scaffoldBackgroundColor: colors.surface,
      splashFactory: InkRipple.splashFactory,
      textTheme: textTheme,
      appBarTheme: AppBarTheme(
        backgroundColor: colors.surface,
        foregroundColor: colors.onSurface,
        surfaceTintColor: Colors.transparent,
        scrolledUnderElevation: 0,
        elevation: 0,
        centerTitle: false,
        titleTextStyle: textTheme.titleLarge?.copyWith(
          fontWeight: FontWeight.w600,
          color: colors.onSurface,
        ),
      ),
      cardTheme: CardThemeData(
        elevation: 0,
        color: colors.surfaceContainerLow,
        surfaceTintColor: Colors.transparent,
        shape: radiusMdShape,
        margin: EdgeInsets.zero,
      ),
      listTileTheme: ListTileThemeData(
        shape: radiusMdShape,
        selectedColor: colors.primary,
      ),
      dialogTheme: DialogThemeData(
        backgroundColor: colors.surfaceContainerHigh,
        surfaceTintColor: Colors.transparent,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(radiusXl),
        ),
        titleTextStyle: textTheme.titleLarge?.copyWith(
          fontWeight: FontWeight.w600,
          color: colors.onSurface,
        ),
      ),
      snackBarTheme: SnackBarThemeData(
        behavior: SnackBarBehavior.floating,
        backgroundColor: colors.inverseSurface,
        contentTextStyle: textTheme.bodyMedium?.copyWith(
          color: colors.onInverseSurface,
        ),
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(radiusMd),
        ),
      ),
      inputDecorationTheme: InputDecorationTheme(
        filled: true,
        fillColor: colors.surfaceContainerLow,
        border: OutlineInputBorder(
          borderRadius: BorderRadius.circular(radiusMd),
          borderSide: BorderSide(color: colors.outlineVariant),
        ),
        enabledBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(radiusMd),
          borderSide: BorderSide(color: colors.outlineVariant),
        ),
        focusedBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(radiusMd),
          borderSide: BorderSide(color: colors.primary, width: 1.6),
        ),
      ),
      filledButtonTheme: FilledButtonThemeData(
        style: FilledButton.styleFrom(
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(radiusLg),
          ),
          textStyle: textTheme.labelLarge?.copyWith(
            fontWeight: FontWeight.w600,
          ),
        ),
      ),
      outlinedButtonTheme: OutlinedButtonThemeData(
        style: OutlinedButton.styleFrom(
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(radiusLg),
          ),
          side: BorderSide(color: colors.outlineVariant),
          textStyle: textTheme.labelLarge?.copyWith(
            fontWeight: FontWeight.w600,
          ),
        ),
      ),
      textButtonTheme: TextButtonThemeData(
        style: TextButton.styleFrom(
          textStyle: textTheme.labelLarge?.copyWith(
            fontWeight: FontWeight.w600,
          ),
        ),
      ),
      segmentedButtonTheme: SegmentedButtonThemeData(
        style: ButtonStyle(
          shape: WidgetStatePropertyAll(
            RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(radiusLg),
            ),
          ),
        ),
      ),
      chipTheme: ChipThemeData(
        shape: StadiumBorder(side: BorderSide(color: colors.outlineVariant)),
        labelStyle: textTheme.labelLarge,
      ),
      navigationBarTheme: NavigationBarThemeData(
        backgroundColor: colors.surfaceContainer,
        surfaceTintColor: Colors.transparent,
        indicatorColor: colors.primaryContainer,
        height: 68,
        labelBehavior: NavigationDestinationLabelBehavior.alwaysShow,
      ),
      dividerTheme: DividerThemeData(
        color: colors.outlineVariant,
        thickness: 1,
        space: 1,
      ),
      progressIndicatorTheme: ProgressIndicatorThemeData(
        color: colors.primary,
        linearTrackColor: colors.surfaceContainerHighest,
      ),
      pageTransitionsTheme: const PageTransitionsTheme(
        builders: {
          TargetPlatform.android: _SoftPageTransitionsBuilder(),
          TargetPlatform.iOS: _SoftPageTransitionsBuilder(),
          TargetPlatform.macOS: _SoftPageTransitionsBuilder(),
        },
      ),
    );
  }

  /// Display sizes read in the brand serif with slightly tightened tracking;
  /// titles stay sans but calmer weight.
  static TextTheme _serifDisplay(TextTheme base) => base.copyWith(
    displayMedium: base.displayMedium?.copyWith(
      fontFamily: 'serif',
      letterSpacing: -0.5,
    ),
    displaySmall: base.displaySmall?.copyWith(
      fontFamily: 'serif',
      letterSpacing: -0.3,
    ),
    headlineMedium: base.headlineMedium?.copyWith(
      fontFamily: 'serif',
      fontWeight: FontWeight.w600,
      letterSpacing: -0.4,
    ),
    headlineSmall: base.headlineSmall?.copyWith(
      fontFamily: 'serif',
      fontWeight: FontWeight.w600,
      letterSpacing: -0.2,
    ),
    titleLarge: base.titleLarge?.copyWith(
      fontWeight: FontWeight.w600,
      letterSpacing: -0.2,
    ),
    titleMedium: base.titleMedium?.copyWith(
      fontWeight: FontWeight.w600,
      letterSpacing: 0.1,
    ),
    bodyLarge: base.bodyLarge?.copyWith(height: 1.52, letterSpacing: 0.15),
    bodyMedium: base.bodyMedium?.copyWith(height: 1.45, letterSpacing: 0.1),
  );

  /// The serif used for verses, headings and the call-state label.
  static const String serifFamily = 'serif';
}

class _SoftPageTransitionsBuilder extends PageTransitionsBuilder {
  const _SoftPageTransitionsBuilder();

  @override
  Widget buildTransitions<T>(
    PageRoute<T> route,
    BuildContext context,
    Animation<double> animation,
    Animation<double> secondaryAnimation,
    Widget child,
  ) {
    if (MediaQuery.disableAnimationsOf(context)) return child;
    final curved = CurvedAnimation(
      parent: animation,
      curve: Curves.easeOutCubic,
      reverseCurve: Curves.easeInCubic,
    );
    return FadeTransition(
      opacity: curved,
      child: SlideTransition(
        position: Tween<Offset>(
          begin: const Offset(0, 0.04),
          end: Offset.zero,
        ).animate(curved),
        child: ScaleTransition(
          scale: Tween<double>(begin: 0.985, end: 1.0).animate(curved),
          child: child,
        ),
      ),
    );
  }
}
