import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:google_fonts/google_fonts.dart';

/// Corner radii for content surfaces and controls.
///
/// The scale is deliberately tight: large soft cards were replaced with
/// crisp 16pt surfaces separated by hairline borders. Pills stay available
/// through [NomadRadii.pill] for compact controls that read better fully round.
class NomadRadii {
  static const double dialog = 18.0;
  static const double sheet = 22.0;
  static const double menu = 14.0;
  static const double snackBar = 12.0;
  static const double card = 16.0;
  static const double control = 12.0;
  static const double chip = 9.0;
  static const double pill = 999.0;
}

class NomadColors {
  // Light theme
  static const lightBackground = Color(0xFFF6F6F7);
  static const lightSurface = Color(0xFFFFFFFF);
  static const lightSurfaceSecondary = Color(0xFFEFEFF1);
  static const lightBorder = Color(0xFFE5E5E9);
  static const lightBorderStrong = Color(0xFFD2D2D8);
  static const lightText = Color(0xFF101013);
  static const lightTextSecondary = Color(0xFF62626A);
  static const lightTextTertiary = Color(0xFF97979F);
  static const lightOverlay = Color(0xF2FFFFFF);
  static const lightAccent = Color(0xFF10B981);
  static const lightAccentWarm = Color(0xFFDB2777);

  // Dark theme
  static const darkBackground = Color(0xFF09090B);
  static const darkSurface = Color(0xFF141417);
  static const darkSurfaceSecondary = Color(0xFF1C1C21);
  static const darkBorder = Color(0xFF26262C);
  static const darkBorderStrong = Color(0xFF3A3A43);
  static const darkText = Color(0xFFF5F5F7);
  static const darkTextSecondary = Color(0xFFA1A1AA);
  static const darkTextTertiary = Color(0xFF70707A);
  static const darkOverlay = Color(0xCC000000);
  static const darkAccent = Color(0xFF34D399);
  static const darkAccentWarm = Color(0xFFF472B6);

  // Semantic colors (same in both themes)
  static const error = Color(0xFFE5484D);
  static const success = Color(0xFF30A46C);
  static const warning = Color(0xFFF5A524);
}

class NomadTheme {
  static ThemeData get light => _buildTheme(Brightness.light);
  static ThemeData get dark => _buildTheme(Brightness.dark);

  static ThemeData _buildTheme(Brightness brightness) {
    final isLight = brightness == Brightness.light;
    final colors = isLight
        ? const NomadColorsExtension(
            textPrimary: NomadColors.lightText,
            textSecondary: NomadColors.lightTextSecondary,
            textTertiary: NomadColors.lightTextTertiary,
            background: NomadColors.lightBackground,
            surface: NomadColors.lightSurface,
            surfaceSecondary: NomadColors.lightSurfaceSecondary,
            border: NomadColors.lightBorder,
            borderStrong: NomadColors.lightBorderStrong,
            overlay: NomadColors.lightOverlay,
            accent: NomadColors.lightAccent,
            accentWarm: NomadColors.lightAccentWarm,
          )
        : const NomadColorsExtension(
            textPrimary: NomadColors.darkText,
            textSecondary: NomadColors.darkTextSecondary,
            textTertiary: NomadColors.darkTextTertiary,
            background: NomadColors.darkBackground,
            surface: NomadColors.darkSurface,
            surfaceSecondary: NomadColors.darkSurfaceSecondary,
            border: NomadColors.darkBorder,
            borderStrong: NomadColors.darkBorderStrong,
            overlay: NomadColors.darkOverlay,
            accent: NomadColors.darkAccent,
            accentWarm: NomadColors.darkAccentWarm,
          );

    final textPrimary = colors.textPrimary;
    final textSecondary = colors.textSecondary;
    final background = colors.background;
    final surface = colors.surface;
    final border = colors.border;
    final accent = colors.accent;

    final baseTextTheme = GoogleFonts.instrumentSansTextTheme(
      isLight ? Typography.blackMountainView : Typography.whiteMountainView,
    );

    // Tighter tracking and a slightly smaller scale than the previous theme:
    // headings read as one confident line instead of a poster.
    final textTheme = baseTextTheme.copyWith(
      displayLarge: baseTextTheme.displayLarge?.copyWith(
        color: textPrimary,
        fontSize: 32,
        fontWeight: FontWeight.w600,
        letterSpacing: -0.8,
        height: 1.12,
      ),
      displayMedium: baseTextTheme.displayMedium?.copyWith(
        color: textPrimary,
        fontSize: 26,
        fontWeight: FontWeight.w600,
        letterSpacing: -0.6,
        height: 1.16,
      ),
      displaySmall: baseTextTheme.displaySmall?.copyWith(
        color: textPrimary,
        fontSize: 22,
        fontWeight: FontWeight.w600,
        letterSpacing: -0.4,
        height: 1.22,
      ),
      headlineLarge: baseTextTheme.headlineLarge?.copyWith(
        color: textPrimary,
        fontSize: 20,
        fontWeight: FontWeight.w600,
        letterSpacing: -0.3,
        height: 1.28,
      ),
      headlineMedium: baseTextTheme.headlineMedium?.copyWith(
        color: textPrimary,
        fontSize: 17,
        fontWeight: FontWeight.w600,
        letterSpacing: -0.2,
        height: 1.32,
      ),
      headlineSmall: baseTextTheme.headlineSmall?.copyWith(
        color: textPrimary,
        fontSize: 15.5,
        fontWeight: FontWeight.w600,
        letterSpacing: -0.1,
        height: 1.38,
      ),
      titleLarge: baseTextTheme.titleLarge?.copyWith(
        color: textPrimary,
        fontSize: 16,
        fontWeight: FontWeight.w600,
        letterSpacing: -0.1,
      ),
      titleMedium: baseTextTheme.titleMedium?.copyWith(
        color: textPrimary,
        fontSize: 14.5,
        fontWeight: FontWeight.w600,
      ),
      titleSmall: baseTextTheme.titleSmall?.copyWith(
        color: textPrimary,
        fontSize: 13,
        fontWeight: FontWeight.w600,
      ),
      bodyLarge: baseTextTheme.bodyLarge?.copyWith(
        color: textPrimary,
        fontSize: 16,
        fontWeight: FontWeight.w400,
        height: 1.5,
        letterSpacing: -0.1,
      ),
      bodyMedium: baseTextTheme.bodyMedium?.copyWith(
        color: textPrimary,
        fontSize: 14.5,
        fontWeight: FontWeight.w400,
        height: 1.55,
        letterSpacing: -0.1,
      ),
      bodySmall: baseTextTheme.bodySmall?.copyWith(
        color: textSecondary,
        fontSize: 12.5,
        fontWeight: FontWeight.w400,
        height: 1.45,
      ),
      labelLarge: baseTextTheme.labelLarge?.copyWith(
        color: textSecondary,
        fontSize: 12,
        fontWeight: FontWeight.w500,
        letterSpacing: 0.2,
      ),
      labelMedium: baseTextTheme.labelMedium?.copyWith(
        color: textSecondary,
        fontSize: 11,
        fontWeight: FontWeight.w500,
        letterSpacing: 0.4,
      ),
      labelSmall: baseTextTheme.labelSmall?.copyWith(
        color: textSecondary,
        fontSize: 10.5,
        fontWeight: FontWeight.w500,
        letterSpacing: 0.5,
      ),
    );

    final radiusCard = BorderRadius.circular(NomadRadii.card);
    final radiusControl = BorderRadius.circular(NomadRadii.control);

    return ThemeData(
      useMaterial3: true,
      brightness: brightness,
      scaffoldBackgroundColor: background,
      textTheme: textTheme,
      colorScheme: isLight
          ? ColorScheme.light(
              surface: background,
              primary: textPrimary,
              onPrimary: background,
              secondary: textSecondary,
              onSecondary: background,
              surfaceContainerHighest: surface,
              outline: border,
              outlineVariant: border,
              error: NomadColors.error,
              onSurface: textPrimary,
              onError: background,
            )
          : ColorScheme.dark(
              surface: background,
              primary: textPrimary,
              onPrimary: background,
              secondary: textSecondary,
              onSecondary: background,
              surfaceContainerHighest: surface,
              outline: border,
              outlineVariant: border,
              error: NomadColors.error,
              onSurface: textPrimary,
              onError: background,
            ),
      appBarTheme: AppBarTheme(
        backgroundColor: background,
        surfaceTintColor: Colors.transparent,
        elevation: 0,
        scrolledUnderElevation: 0,
        centerTitle: false,
        titleTextStyle: textTheme.headlineMedium,
        iconTheme: IconThemeData(color: textPrimary),
        systemOverlayStyle:
            (isLight ? SystemUiOverlayStyle.dark : SystemUiOverlayStyle.light)
                .copyWith(
          systemNavigationBarColor: Colors.transparent,
          systemNavigationBarDividerColor: Colors.transparent,
        ),
      ),
      cardTheme: CardThemeData(
        elevation: 0,
        color: surface,
        margin: EdgeInsets.zero,
        shape: RoundedRectangleBorder(
          borderRadius: radiusCard,
          side: BorderSide(color: border),
        ),
      ),
      dividerTheme: DividerThemeData(color: border, thickness: 1, space: 1),
      iconTheme: IconThemeData(color: textPrimary, size: 22),
      inputDecorationTheme: InputDecorationTheme(
        filled: true,
        fillColor: surface,
        border: OutlineInputBorder(
          borderRadius: radiusControl,
          borderSide: BorderSide(color: border),
        ),
        enabledBorder: OutlineInputBorder(
          borderRadius: radiusControl,
          borderSide: BorderSide(color: border),
        ),
        focusedBorder: OutlineInputBorder(
          borderRadius: radiusControl,
          borderSide: BorderSide(color: textPrimary, width: 1.5),
        ),
        errorBorder: OutlineInputBorder(
          borderRadius: radiusControl,
          borderSide: const BorderSide(color: NomadColors.error),
        ),
        contentPadding:
            const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
        hintStyle: GoogleFonts.instrumentSans(
          color: textSecondary,
          fontSize: 15,
          fontWeight: FontWeight.w400,
        ),
      ),
      navigationBarTheme: NavigationBarThemeData(
        backgroundColor: Colors.transparent,
        surfaceTintColor: Colors.transparent,
        elevation: 0,
        height: 64,
        indicatorColor: textPrimary.withValues(alpha: 0.06),
        indicatorShape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(NomadRadii.chip),
        ),
        labelBehavior: NavigationDestinationLabelBehavior.alwaysShow,
        iconTheme: WidgetStateProperty.resolveWith((states) {
          if (states.contains(WidgetState.selected)) {
            return IconThemeData(color: textPrimary, size: 22);
          }
          return IconThemeData(color: textSecondary, size: 22);
        }),
        labelTextStyle: WidgetStateProperty.resolveWith((states) {
          final selected = states.contains(WidgetState.selected);
          return GoogleFonts.instrumentSans(
            color: selected ? textPrimary : textSecondary,
            fontSize: 11,
            fontWeight: selected ? FontWeight.w600 : FontWeight.w400,
            letterSpacing: 0.1,
          );
        }),
      ),
      navigationRailTheme: NavigationRailThemeData(
        backgroundColor: Colors.transparent,
        indicatorColor: textPrimary.withValues(alpha: 0.06),
        selectedIconTheme: IconThemeData(color: textPrimary, size: 22),
        unselectedIconTheme: IconThemeData(color: textSecondary, size: 22),
        selectedLabelTextStyle: textTheme.labelLarge?.copyWith(
          color: textPrimary,
          fontWeight: FontWeight.w600,
        ),
        unselectedLabelTextStyle: textTheme.labelLarge,
      ),
      filledButtonTheme: FilledButtonThemeData(
        style: FilledButton.styleFrom(
          backgroundColor: textPrimary,
          foregroundColor: background,
          minimumSize: const Size(double.infinity, 48),
          padding: const EdgeInsets.symmetric(horizontal: 20),
          shape: RoundedRectangleBorder(borderRadius: radiusControl),
          textStyle: GoogleFonts.instrumentSans(
            fontSize: 15,
            fontWeight: FontWeight.w600,
            letterSpacing: -0.1,
          ),
          elevation: 0,
        ),
      ),
      outlinedButtonTheme: OutlinedButtonThemeData(
        style: OutlinedButton.styleFrom(
          foregroundColor: textPrimary,
          minimumSize: const Size(0, 44),
          padding: const EdgeInsets.symmetric(horizontal: 16),
          side: BorderSide(color: border),
          shape: RoundedRectangleBorder(borderRadius: radiusControl),
          textStyle: GoogleFonts.instrumentSans(
            fontSize: 14.5,
            fontWeight: FontWeight.w500,
          ),
        ),
      ),
      textButtonTheme: TextButtonThemeData(
        style: TextButton.styleFrom(
          foregroundColor: textPrimary,
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
          shape: RoundedRectangleBorder(borderRadius: radiusControl),
          textStyle: GoogleFonts.instrumentSans(
            fontSize: 14.5,
            fontWeight: FontWeight.w600,
          ),
        ),
      ),
      iconButtonTheme: IconButtonThemeData(
        style: IconButton.styleFrom(
          foregroundColor: textPrimary,
          minimumSize: const Size(40, 40),
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(NomadRadii.chip),
          ),
        ),
      ),
      chipTheme: ChipThemeData(
        backgroundColor: surface,
        selectedColor: accent.withValues(alpha: 0.16),
        side: BorderSide(color: border),
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(NomadRadii.control),
        ),
        labelStyle: textTheme.bodySmall?.copyWith(color: textPrimary),
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
      ),
      switchTheme: SwitchThemeData(
        thumbColor: WidgetStateProperty.resolveWith((states) =>
            states.contains(WidgetState.selected) ? background : surface),
        trackColor: WidgetStateProperty.resolveWith((states) =>
            states.contains(WidgetState.selected) ? textPrimary : colors.borderStrong),
        trackOutlineColor: WidgetStateProperty.resolveWith((states) =>
            states.contains(WidgetState.selected)
                ? textPrimary
                : colors.borderStrong),
      ),
      sliderTheme: SliderThemeData(
        activeTrackColor: textPrimary,
        inactiveTrackColor: border,
        thumbColor: textPrimary,
        overlayColor: textPrimary.withValues(alpha: 0.08),
      ),
      progressIndicatorTheme: ProgressIndicatorThemeData(
        color: textPrimary,
        linearTrackColor: border,
        circularTrackColor: border,
      ),
      radioTheme: RadioThemeData(
        fillColor: WidgetStateProperty.resolveWith((states) =>
            states.contains(WidgetState.selected) ? accent : textSecondary),
      ),
      checkboxTheme: CheckboxThemeData(
        side: BorderSide(color: border),
        fillColor: WidgetStateProperty.resolveWith((states) =>
            states.contains(WidgetState.selected) ? textPrimary : null),
      ),
      dialogTheme: DialogThemeData(
        backgroundColor: surface,
        surfaceTintColor: Colors.transparent,
        elevation: 0,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(NomadRadii.dialog),
          side: BorderSide(color: border),
        ),
        titleTextStyle: textTheme.headlineMedium,
        contentTextStyle: textTheme.bodyMedium?.copyWith(color: textSecondary),
      ),
      bottomSheetTheme: const BottomSheetThemeData(
        backgroundColor: Colors.transparent,
        surfaceTintColor: Colors.transparent,
        elevation: 0,
        shape: RoundedRectangleBorder(
          borderRadius:
              BorderRadius.vertical(top: Radius.circular(NomadRadii.sheet)),
        ),
      ),
      popupMenuTheme: PopupMenuThemeData(
        color: surface,
        surfaceTintColor: Colors.transparent,
        elevation: 8,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(NomadRadii.menu),
          side: BorderSide(color: border),
        ),
        textStyle: textTheme.bodyMedium,
      ),
      listTileTheme: const ListTileThemeData(
        contentPadding: EdgeInsets.symmetric(horizontal: 16, vertical: 10),
        minVerticalPadding: 10,
      ),
      tooltipTheme: TooltipThemeData(
        decoration: BoxDecoration(
          color: textPrimary.withValues(alpha: 0.92),
          borderRadius: BorderRadius.circular(8),
        ),
        textStyle: TextStyle(
          color: background,
          fontSize: 12,
          fontWeight: FontWeight.w500,
        ),
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
      ),
      snackBarTheme: SnackBarThemeData(
        behavior: SnackBarBehavior.floating,
        backgroundColor: surface,
        elevation: 6,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(NomadRadii.snackBar),
          side: BorderSide(color: border),
        ),
        contentTextStyle: textTheme.bodyMedium?.copyWith(color: textPrimary),
      ),
      textSelectionTheme: TextSelectionThemeData(
        cursorColor: textPrimary,
        selectionColor: accent.withValues(alpha: 0.24),
        selectionHandleColor: accent,
      ),
      extensions: [colors],
    );
  }
}

class NomadColorsExtension extends ThemeExtension<NomadColorsExtension> {
  final Color textPrimary;
  final Color textSecondary;
  final Color textTertiary;
  final Color background;
  final Color surface;
  final Color surfaceSecondary;
  final Color border;
  final Color borderStrong;
  final Color overlay;
  final Color accent;
  final Color accentWarm;

  const NomadColorsExtension({
    required this.textPrimary,
    required this.textSecondary,
    required this.textTertiary,
    required this.background,
    required this.surface,
    required this.surfaceSecondary,
    required this.border,
    required this.borderStrong,
    required this.overlay,
    required this.accent,
    required this.accentWarm,
  });

  @override
  ThemeExtension<NomadColorsExtension> copyWith({
    Color? textPrimary,
    Color? textSecondary,
    Color? textTertiary,
    Color? background,
    Color? surface,
    Color? surfaceSecondary,
    Color? border,
    Color? borderStrong,
    Color? overlay,
    Color? accent,
    Color? accentWarm,
  }) {
    return NomadColorsExtension(
      textPrimary: textPrimary ?? this.textPrimary,
      textSecondary: textSecondary ?? this.textSecondary,
      textTertiary: textTertiary ?? this.textTertiary,
      background: background ?? this.background,
      surface: surface ?? this.surface,
      surfaceSecondary: surfaceSecondary ?? this.surfaceSecondary,
      border: border ?? this.border,
      borderStrong: borderStrong ?? this.borderStrong,
      overlay: overlay ?? this.overlay,
      accent: accent ?? this.accent,
      accentWarm: accentWarm ?? this.accentWarm,
    );
  }

  @override
  ThemeExtension<NomadColorsExtension> lerp(
    covariant ThemeExtension<NomadColorsExtension>? other,
    double t,
  ) {
    if (other is! NomadColorsExtension) return this;
    return NomadColorsExtension(
      textPrimary: Color.lerp(textPrimary, other.textPrimary, t)!,
      textSecondary: Color.lerp(textSecondary, other.textSecondary, t)!,
      textTertiary: Color.lerp(textTertiary, other.textTertiary, t)!,
      background: Color.lerp(background, other.background, t)!,
      surface: Color.lerp(surface, other.surface, t)!,
      surfaceSecondary: Color.lerp(
        surfaceSecondary,
        other.surfaceSecondary,
        t,
      )!,
      border: Color.lerp(border, other.border, t)!,
      borderStrong: Color.lerp(borderStrong, other.borderStrong, t)!,
      overlay: Color.lerp(overlay, other.overlay, t)!,
      accent: Color.lerp(accent, other.accent, t)!,
      accentWarm: Color.lerp(accentWarm, other.accentWarm, t)!,
    );
  }
}
