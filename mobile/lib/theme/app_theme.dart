import 'package:flutter/cupertino.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Unified 4pt spacing tokens for FitRelay Design System.
abstract final class AppSpacing {
  static const double xxs = 4;
  static const double xs = 8;
  static const double sm = 12;
  static const double md = 16;
  static const double lg = 20;
  static const double xl = 24;
  static const double xxl = 32;
}

/// Unified corner radius tokens.
abstract final class AppRadius {
  static const double sm = 8;
  static const double md = 12;
  static const double lg = 16;
  static const double xl = 24;
  static const double pill = 999;
}

/// Unified motion duration and curve tokens.
abstract final class AppMotion {
  static const Duration instant = Duration(milliseconds: 100);
  static const Duration short = Duration(milliseconds: 200);
  static const Duration medium = Duration(milliseconds: 300);
  static const Duration long = Duration(milliseconds: 400);

  static const Curve standard = Curves.easeOutCubic;
  static const Curve emphasized = Curves.easeInOutCubicEmphasized;
  static const Curve decelerate = Curves.easeOutQuart;
}

/// Semantic haptic feedback vocabulary.
abstract final class AppHaptics {
  static void selection() => HapticFeedback.selectionClick();
  static void setComplete() => HapticFeedback.mediumImpact();
  static void warning() => HapticFeedback.vibrate();

  static Future<void> restDone() async {
    await HapticFeedback.heavyImpact();
    await Future<void>.delayed(const Duration(milliseconds: 130));
    await HapticFeedback.heavyImpact();
  }

  static Future<void> personalRecord() async {
    await HapticFeedback.mediumImpact();
    await Future<void>.delayed(const Duration(milliseconds: 100));
    await HapticFeedback.lightImpact();
  }
}

/// Backward-compatible light palette constants (prefer `context.colors` in widgets).
abstract final class AppColors {
  static const background = Color(0xFFFAF8F4);
  static const backgroundRaised = Color(0xFFF3EFE8);
  static const panel = Color(0xFFFFFFFF);
  static const panelSoft = Color(0xFFF3EFE8);
  static const ink = Color(0xFF1F1C18);
  static const text = Color(0xFF1F1C18);
  static const obsidian = Color(0xFF121110);
  static const obsidianSurface = Color(0xFF1C1A18);
  static const obsidianLine = Color(0xFF2F2B27);
  static const line = Color(0xFFECE6DC);
  static const lineStrong = Color(0xFFD6CEC0);
  static const muted = Color(0xFF5E574E);

  // Purposeful athletic color semantics
  static const accent = Color(0xFFE8542C);
  static const accentSoft = Color(0xFFFDEDE6);
  static const accentBorder = Color(0xFFFCD5C8);
  static const sage = Color(0xFF1F9D63);
  static const sageSoft = Color(0xFFE7F6EE);
  static const sageBorder = Color(0xFFBDE8D3);
  static const indigo = Color(0xFF5B6EF5);
  static const indigoSoft = Color(0xFFEEF0FF);
  static const indigoBorder = Color(0xFFD2D8FF);
  static const danger = Color(0xFFDC2626);
  static const dangerSoft = Color(0xFFFEF2F2);
  static const dangerBorder = Color(0xFFFECACA);
  static const amber = Color(0xFFD97706);
  static const amberSoft = Color(0xFFFEF5E7);

  // Compatibility aliases
  static const lime = accent;
  static const limeDeep = accent;
  static const limeSurface = accentSoft;
  static const coral = danger;
  static const sky = sage;
  static const violet = indigo;
  static const orange = amber;

  /// Returns [obsidian] or [Colors.white], whichever yields higher WCAG contrast
  /// against [background].
  static Color contrastingOn(Color background) {
    final bgLum = background.computeLuminance();
    final darkLum = obsidian.computeLuminance();
    final darkRatio =
        ((bgLum > darkLum ? bgLum : darkLum) + 0.05) /
        ((bgLum > darkLum ? darkLum : bgLum) + 0.05);
    final lightRatio = 1.05 / (bgLum + 0.05);
    return darkRatio >= lightRatio ? obsidian : Colors.white;
  }
}

abstract final class AppShadows {
  static const List<BoxShadow> card = [];
  static const List<BoxShadow> soft = [];
  static const List<BoxShadow> darkCard = [];
  static const List<BoxShadow> darkSoft = [];
  static const List<BoxShadow> floatingBar = [
    BoxShadow(
      color: Color(0x59000000),
      blurRadius: 28,
      spreadRadius: -6,
      offset: Offset(0, 10),
    ),
  ];
}

abstract final class AppTextStyles {
  static const tabular = [FontFeature.tabularFigures()];

  /// Measure with the current theme and accessibility scale before wrapping a label.
  static double singleLineWidth(
    BuildContext context,
    String text,
    TextStyle style,
  ) {
    var effectiveStyle = DefaultTextStyle.of(context).style.merge(style);
    if (MediaQuery.boldTextOf(context)) {
      effectiveStyle = effectiveStyle.merge(
        const TextStyle(fontWeight: FontWeight.bold),
      );
    }
    return TextPainter.computeWidth(
      text: TextSpan(text: text, style: effectiveStyle),
      maxLines: 1,
      textDirection: Directionality.of(context),
      textScaler: MediaQuery.textScalerOf(context),
    );
  }

  /// Packs short metadata phrases separated by ` · ` onto as few lines as
  /// possible without breaking inside a phrase or leaving orphan characters.
  static String groupedLines(
    BuildContext context,
    List<String> groups,
    TextStyle style,
    double maxWidth,
  ) {
    final items = groups
        .map((part) => part.trim())
        .where((part) => part.isNotEmpty)
        .toList();
    if (items.isEmpty) return '';
    final inline = items.join(' · ');
    if (!maxWidth.isFinite ||
        singleLineWidth(context, inline, style) <= maxWidth - 2.0) {
      return inline;
    }
    final lines = <String>[];
    var currentLine = items.first;
    for (var i = 1; i < items.length; i++) {
      final candidate = '$currentLine · ${items[i]}';
      if (singleLineWidth(context, candidate, style) <= maxWidth - 2.0) {
        currentLine = candidate;
      } else {
        lines.add(currentLine);
        currentLine = items[i];
      }
    }
    lines.add(currentLine);
    return lines.join('\n');
  }
}

@immutable
class AppPalette extends ThemeExtension<AppPalette> {
  const AppPalette({
    required this.background,
    required this.focusBackground,
    required this.backgroundRaised,
    required this.panel,
    required this.panelSoft,
    required this.cardBorder,
    required this.text,
    required this.textSecondary,
    required this.muted,
    required this.line,
    required this.lineStrong,
    required this.accent,
    required this.accentSoft,
    required this.accentBorder,
    required this.sage,
    required this.sageSoft,
    required this.sageBorder,
    required this.indigo,
    required this.indigoSoft,
    required this.indigoBorder,
    required this.danger,
    required this.dangerSoft,
    required this.dangerBorder,
    required this.amber,
    required this.amberSoft,
    required this.bodySilhouette,
    required this.cardShadows,
    required this.softShadows,
    required this.isDark,
  });

  final Color background;
  final Color focusBackground;
  final Color backgroundRaised;
  final Color panel;
  final Color panelSoft;
  final Color cardBorder;
  final Color text;
  final Color textSecondary;
  final Color muted;
  final Color line;
  final Color lineStrong;
  final Color accent;
  final Color accentSoft;
  final Color accentBorder;
  final Color sage;
  final Color sageSoft;
  final Color sageBorder;
  final Color indigo;
  final Color indigoSoft;
  final Color indigoBorder;
  final Color danger;
  final Color dangerSoft;
  final Color dangerBorder;
  final Color amber;
  final Color amberSoft;
  final Color bodySilhouette;
  final List<BoxShadow> cardShadows;
  final List<BoxShadow> softShadows;
  final bool isDark;

  Color get onText => isDark ? background : Colors.white;
  /// High-contrast foreground for solid orange [accent] surfaces (>= 4.5:1 AA).
  Color get onAccent => AppColors.obsidian;
  Color get barShadowColor =>
      isDark ? const Color(0x66000000) : const Color(0x140F172A);

  static const light = AppPalette(
    background: Color(0xFFFAF8F4),
    focusBackground: Color(0xFFFAF8F4),
    backgroundRaised: Color(0xFFF3EFE8),
    panel: Color(0xFFFFFFFF),
    panelSoft: Color(0xFFF3EFE8),
    cardBorder: Color(0xFFECE6DC),
    text: Color(0xFF1F1C18),
    textSecondary: Color(0xFF5E574E),
    muted: Color(0xFF7A7166),
    line: Color(0xFFECE6DC),
    lineStrong: Color(0xFFD6CEC0),
    accent: Color(0xFFE8542C),
    accentSoft: Color(0xFFFDEDE6),
    accentBorder: Color(0xFFFCD5C8),
    sage: Color(0xFF1F9D63),
    sageSoft: Color(0xFFE7F6EE),
    sageBorder: Color(0xFFBDE8D3),
    indigo: Color(0xFF5B6EF5),
    indigoSoft: Color(0xFFEEF0FF),
    indigoBorder: Color(0xFFD2D8FF),
    danger: Color(0xFFDC2626),
    dangerSoft: Color(0xFFFEF2F2),
    dangerBorder: Color(0xFFFECACA),
    amber: Color(0xFFD97706),
    amberSoft: Color(0xFFFEF5E7),
    bodySilhouette: Color(0xFFDDE1E7),
    cardShadows: [],
    softShadows: [],
    isDark: false,
  );

  /// Instrument OLED dark-first palette (Teenage Engineering / Nothing inspired).
  static const dark = AppPalette(
    background: Color(0xFF000000),
    focusBackground: Color(0xFF000000),
    backgroundRaised: Color(0xFF1C1C1C),
    panel: Color(0xFF0A0A0A),
    panelSoft: Color(0xFF141414),
    cardBorder: Color(0xFF1E1E1E),
    text: Color(0xFFEDEDED),
    textSecondary: Color(0xFFB5B5B5),
    muted: Color(0xFF7A7A7A),
    line: Color(0xFF1E1E1E),
    lineStrong: Color(0xFF333333),
    accent: Color(0xFFFF4F12),
    accentSoft: Color(0xFF2B1208),
    accentBorder: Color(0xFF5C220D),
    sage: Color(0xFF3DD68C),
    sageSoft: Color(0xFF0D2418),
    sageBorder: Color(0xFF1B4530),
    indigo: Color(0xFF7C8CFF),
    indigoSoft: Color(0xFF14182E),
    indigoBorder: Color(0xFF2B3460),
    danger: Color(0xFFF87171),
    dangerSoft: Color(0xFF2A1215),
    dangerBorder: Color(0xFF5C2129),
    amber: Color(0xFFFBBF24),
    amberSoft: Color(0xFF261C0D),
    bodySilhouette: Color(0xFF1C1C1C),
    cardShadows: [],
    softShadows: [],
    isDark: true,
  );

  @override
  AppPalette copyWith({
    Color? background,
    Color? focusBackground,
    Color? backgroundRaised,
    Color? panel,
    Color? panelSoft,
    Color? cardBorder,
    Color? text,
    Color? textSecondary,
    Color? muted,
    Color? line,
    Color? lineStrong,
    Color? accent,
    Color? accentSoft,
    Color? accentBorder,
    Color? sage,
    Color? sageSoft,
    Color? sageBorder,
    Color? indigo,
    Color? indigoSoft,
    Color? indigoBorder,
    Color? danger,
    Color? dangerSoft,
    Color? dangerBorder,
    Color? amber,
    Color? amberSoft,
    Color? bodySilhouette,
    List<BoxShadow>? cardShadows,
    List<BoxShadow>? softShadows,
    bool? isDark,
  }) => AppPalette(
    background: background ?? this.background,
    focusBackground: focusBackground ?? this.focusBackground,
    backgroundRaised: backgroundRaised ?? this.backgroundRaised,
    panel: panel ?? this.panel,
    panelSoft: panelSoft ?? this.panelSoft,
    cardBorder: cardBorder ?? this.cardBorder,
    text: text ?? this.text,
    textSecondary: textSecondary ?? this.textSecondary,
    muted: muted ?? this.muted,
    line: line ?? this.line,
    lineStrong: lineStrong ?? this.lineStrong,
    accent: accent ?? this.accent,
    accentSoft: accentSoft ?? this.accentSoft,
    accentBorder: accentBorder ?? this.accentBorder,
    sage: sage ?? this.sage,
    sageSoft: sageSoft ?? this.sageSoft,
    sageBorder: sageBorder ?? this.sageBorder,
    indigo: indigo ?? this.indigo,
    indigoSoft: indigoSoft ?? this.indigoSoft,
    indigoBorder: indigoBorder ?? this.indigoBorder,
    danger: danger ?? this.danger,
    dangerSoft: dangerSoft ?? this.dangerSoft,
    dangerBorder: dangerBorder ?? this.dangerBorder,
    amber: amber ?? this.amber,
    amberSoft: amberSoft ?? this.amberSoft,
    bodySilhouette: bodySilhouette ?? this.bodySilhouette,
    cardShadows: cardShadows ?? this.cardShadows,
    softShadows: softShadows ?? this.softShadows,
    isDark: isDark ?? this.isDark,
  );

  @override
  AppPalette lerp(ThemeExtension<AppPalette>? other, double t) {
    if (other is! AppPalette) return this;
    return AppPalette(
      background: Color.lerp(background, other.background, t)!,
      focusBackground: Color.lerp(focusBackground, other.focusBackground, t)!,
      backgroundRaised:
          Color.lerp(backgroundRaised, other.backgroundRaised, t)!,
      panel: Color.lerp(panel, other.panel, t)!,
      panelSoft: Color.lerp(panelSoft, other.panelSoft, t)!,
      cardBorder: Color.lerp(cardBorder, other.cardBorder, t)!,
      text: Color.lerp(text, other.text, t)!,
      textSecondary: Color.lerp(textSecondary, other.textSecondary, t)!,
      muted: Color.lerp(muted, other.muted, t)!,
      line: Color.lerp(line, other.line, t)!,
      lineStrong: Color.lerp(lineStrong, other.lineStrong, t)!,
      accent: Color.lerp(accent, other.accent, t)!,
      accentSoft: Color.lerp(accentSoft, other.accentSoft, t)!,
      accentBorder: Color.lerp(accentBorder, other.accentBorder, t)!,
      sage: Color.lerp(sage, other.sage, t)!,
      sageSoft: Color.lerp(sageSoft, other.sageSoft, t)!,
      sageBorder: Color.lerp(sageBorder, other.sageBorder, t)!,
      indigo: Color.lerp(indigo, other.indigo, t)!,
      indigoSoft: Color.lerp(indigoSoft, other.indigoSoft, t)!,
      indigoBorder: Color.lerp(indigoBorder, other.indigoBorder, t)!,
      danger: Color.lerp(danger, other.danger, t)!,
      dangerSoft: Color.lerp(dangerSoft, other.dangerSoft, t)!,
      dangerBorder: Color.lerp(dangerBorder, other.dangerBorder, t)!,
      amber: Color.lerp(amber, other.amber, t)!,
      amberSoft: Color.lerp(amberSoft, other.amberSoft, t)!,
      bodySilhouette: Color.lerp(bodySilhouette, other.bodySilhouette, t)!,
      cardShadows: t < 0.5 ? cardShadows : other.cardShadows,
      softShadows: t < 0.5 ? softShadows : other.softShadows,
      isDark: t < 0.5 ? isDark : other.isDark,
    );
  }
}

extension AppPaletteContext on BuildContext {
  AppPalette get colors {
    final theme = Theme.of(this);
    return theme.extension<AppPalette>() ??
        (theme.brightness == Brightness.dark
            ? AppPalette.dark
            : AppPalette.light);
  }
}

abstract final class AppThemeController {
  static const _prefsKey = 'app_theme_mode_v1';
  static final ValueNotifier<ThemeMode> mode = ValueNotifier<ThemeMode>(
    ThemeMode.dark,
  );

  static Future<void> load() async {
    final prefs = await SharedPreferences.getInstance();
    final raw = prefs.getString(_prefsKey);
    mode.value = switch (raw) {
      'light' => ThemeMode.light,
      'system' => ThemeMode.system,
      'dark' => ThemeMode.dark,
      _ => ThemeMode.dark,
    };
  }

  static Future<void> setMode(ThemeMode next) async {
    mode.value = next;
    final prefs = await SharedPreferences.getInstance();
    final value = switch (next) {
      ThemeMode.light => 'light',
      ThemeMode.dark => 'dark',
      ThemeMode.system => 'system',
    };
    await prefs.setString(_prefsKey, value);
  }
}

abstract final class AppTheme {
  static ThemeData get light => _buildTheme(AppPalette.light, Brightness.light);
  static ThemeData get dark => _buildTheme(AppPalette.dark, Brightness.dark);

  static ThemeData _buildTheme(AppPalette p, Brightness brightness) =>
      ThemeData(
        brightness: brightness,
        scaffoldBackgroundColor: p.background,
        colorScheme: ColorScheme(
          brightness: brightness,
          primary: p.text,
          onPrimary: p.onText,
          secondary: p.accent,
          onSecondary: p.onAccent,
          surface: p.panel,
          onSurface: p.text,
          surfaceContainerHighest: p.panelSoft,
          outline: p.line,
          error: p.danger,
          onError: Colors.white,
        ),
        splashFactory: InkRipple.splashFactory,
        dividerColor: p.line,
        extensions: [p],
        textTheme: TextTheme(
          displaySmall: TextStyle(
            color: p.text,
            fontSize: 30,
            height: 1.2,
            fontWeight: FontWeight.w800,
            letterSpacing: -0.5,
          ),
          titleLarge: TextStyle(
            color: p.text,
            fontSize: 22,
            height: 1.25,
            fontWeight: FontWeight.w800,
            letterSpacing: -0.4,
          ),
          titleMedium: TextStyle(
            color: p.text,
            fontSize: 17,
            height: 1.35,
            fontWeight: FontWeight.w700,
            letterSpacing: -0.2,
          ),
          bodyLarge: TextStyle(color: p.text, fontSize: 15, height: 1.5),
          bodyMedium: TextStyle(
            color: p.textSecondary,
            fontSize: 14,
            height: 1.5,
          ),
          bodySmall: TextStyle(color: p.muted, fontSize: 12, height: 1.4),
          labelLarge: const TextStyle(
            fontSize: 16,
            fontWeight: FontWeight.w700,
            letterSpacing: -0.1,
          ),
        ),
        appBarTheme: AppBarTheme(
          backgroundColor: p.background,
          foregroundColor: p.text,
          surfaceTintColor: Colors.transparent,
          elevation: 0,
          centerTitle: false,
          scrolledUnderElevation: 0,
          systemOverlayStyle: p.isDark
              ? SystemUiOverlayStyle.light
              : SystemUiOverlayStyle.dark,
          titleTextStyle: TextStyle(
            color: p.text,
            fontSize: 18,
            fontWeight: FontWeight.w700,
            letterSpacing: -0.3,
          ),
        ),
        inputDecorationTheme: InputDecorationTheme(
          filled: true,
          fillColor: p.panelSoft,
          hintStyle: TextStyle(color: p.muted, fontSize: 14),
          contentPadding: const EdgeInsets.symmetric(
            horizontal: 16,
            vertical: 14,
          ),
          border: OutlineInputBorder(
            borderRadius: BorderRadius.circular(AppRadius.md),
            borderSide: BorderSide(color: p.line),
          ),
          enabledBorder: OutlineInputBorder(
            borderRadius: BorderRadius.circular(AppRadius.md),
            borderSide: BorderSide(color: p.line),
          ),
          focusedBorder: OutlineInputBorder(
            borderRadius: BorderRadius.circular(AppRadius.md),
            borderSide: BorderSide(color: p.accent, width: 1.8),
          ),
          errorBorder: OutlineInputBorder(
            borderRadius: BorderRadius.circular(AppRadius.md),
            borderSide: BorderSide(color: p.danger),
          ),
          focusedErrorBorder: OutlineInputBorder(
            borderRadius: BorderRadius.circular(AppRadius.md),
            borderSide: BorderSide(color: p.danger, width: 1.8),
          ),
        ),
        chipTheme: ChipThemeData(
          backgroundColor: p.panelSoft,
          selectedColor: p.text,
          disabledColor: p.panelSoft.withValues(alpha: 0.4),
          side: BorderSide(color: p.line),
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(AppRadius.pill),
          ),
          labelStyle: TextStyle(
            color: WidgetStateColor.resolveWith(
              (states) => states.contains(WidgetState.selected)
                  ? p.onText
                  : p.textSecondary,
            ),
            fontWeight: FontWeight.w600,
            fontSize: 13.5,
          ),
          secondaryLabelStyle: TextStyle(
            color: p.onText,
            fontWeight: FontWeight.w600,
            fontSize: 13.5,
          ),
          checkmarkColor: p.onText,
          iconTheme: IconThemeData(size: 16, color: p.muted),
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
        ),
        bottomSheetTheme: BottomSheetThemeData(
          backgroundColor: p.panel,
          modalBackgroundColor: p.panel,
          surfaceTintColor: Colors.transparent,
          shape: const RoundedRectangleBorder(
            borderRadius: BorderRadius.vertical(
              top: Radius.circular(AppRadius.xl),
            ),
          ),
          showDragHandle: true,
          dragHandleColor: p.lineStrong,
        ),
        dialogTheme: DialogThemeData(
          backgroundColor: p.panel,
          surfaceTintColor: Colors.transparent,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(AppRadius.lg),
          ),
          titleTextStyle: TextStyle(
            color: p.text,
            fontSize: 18,
            fontWeight: FontWeight.w700,
          ),
          contentTextStyle: TextStyle(
            color: p.textSecondary,
            fontSize: 14,
            height: 1.5,
          ),
        ),
        filledButtonTheme: FilledButtonThemeData(
          style: FilledButton.styleFrom(
            backgroundColor: p.accent,
            foregroundColor: p.onAccent,
            disabledBackgroundColor: p.accent.withValues(alpha: 0.38),
            disabledForegroundColor: p.text.withValues(alpha: 0.55),
            elevation: 0,
            minimumSize: const Size.fromHeight(54),
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(AppRadius.md),
            ),
            textStyle: const TextStyle(
              fontWeight: FontWeight.w700,
              fontSize: 16,
            ),
          ),
        ),
        outlinedButtonTheme: OutlinedButtonThemeData(
          style: OutlinedButton.styleFrom(
            foregroundColor: p.text,
            backgroundColor: p.panel,
            minimumSize: const Size(48, 48),
            side: BorderSide(color: p.line),
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(AppRadius.md),
            ),
            textStyle: const TextStyle(
              fontWeight: FontWeight.w600,
              fontSize: 14,
            ),
          ),
        ),
        textButtonTheme: TextButtonThemeData(
          style: TextButton.styleFrom(
            foregroundColor: p.text,
            minimumSize: const Size(48, 48),
            textStyle: const TextStyle(
              fontWeight: FontWeight.w600,
              fontSize: 14,
            ),
          ),
        ),
        iconButtonTheme: IconButtonThemeData(
          style: IconButton.styleFrom(
            foregroundColor: p.text,
            minimumSize: const Size(48, 48),
          ),
        ),
        snackBarTheme: SnackBarThemeData(
          backgroundColor: p.isDark ? const Color(0xFF2B2723) : p.text,
          contentTextStyle: const TextStyle(color: Colors.white, fontSize: 14),
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(AppRadius.md),
          ),
          behavior: SnackBarBehavior.floating,
        ),
        progressIndicatorTheme: ProgressIndicatorThemeData(
          color: p.accent,
          linearTrackColor: p.backgroundRaised,
        ),
        pageTransitionsTheme: PageTransitionsTheme(
          builders: {
            TargetPlatform.android: PredictiveBackPageTransitionsBuilder(),
            TargetPlatform.iOS: CupertinoPageTransitionsBuilder(),
          },
        ),
        useMaterial3: true,
      );
}
