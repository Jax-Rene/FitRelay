import 'package:flutter/cupertino.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Backward-compatible light palette constants (prefer `context.colors` in widgets).
abstract final class AppColors {
  static const background = Color(0xFFF3F4F6);
  static const backgroundRaised = Color(0xFFECEEF2);
  static const panel = Color(0xFFFFFFFF);
  static const panelSoft = Color(0xFFF6F7F9);
  static const ink = Color(0xFF111827);
  static const text = Color(0xFF111827);
  static const obsidian = Color(0xFF111827);
  static const obsidianSurface = Color(0xFF1F2937);
  static const obsidianLine = Color(0xFF374151);
  static const line = Color(0xFFE5E7EB);
  static const lineStrong = Color(0xFFD1D5DB);
  static const muted = Color(0xFF6B7280);

  // Purposeful athletic color semantics
  static const accent = Color(0xFFE85028);
  static const accentSoft = Color(0xFFFFF1EC);
  static const accentBorder = Color(0xFFFCD5C8);
  static const sage = Color(0xFF1E9E63);
  static const sageSoft = Color(0xFFEAF8F1);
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
}

abstract final class AppShadows {
  static const List<BoxShadow> card = [
    BoxShadow(
      color: Color(0x0B0F172A),
      blurRadius: 18,
      offset: Offset(0, 6),
    ),
    BoxShadow(
      color: Color(0x050F172A),
      blurRadius: 4,
      offset: Offset(0, 1),
    ),
  ];

  static const List<BoxShadow> soft = [
    BoxShadow(
      color: Color(0x080F172A),
      blurRadius: 10,
      offset: Offset(0, 3),
    ),
  ];

  static const List<BoxShadow> darkCard = [
    BoxShadow(
      color: Color(0x38000000),
      blurRadius: 16,
      offset: Offset(0, 6),
    ),
  ];

  static const List<BoxShadow> darkSoft = [
    BoxShadow(
      color: Color(0x28000000),
      blurRadius: 10,
      offset: Offset(0, 3),
    ),
  ];
}

abstract final class AppTextStyles {
  static const tabular = [FontFeature.tabularFigures()];
}

@immutable
class AppPalette extends ThemeExtension<AppPalette> {
  const AppPalette({
    required this.background,
    required this.backgroundRaised,
    required this.panel,
    required this.panelSoft,
    required this.cardBorder,
    required this.text,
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
  final Color backgroundRaised;
  final Color panel;
  final Color panelSoft;
  final Color cardBorder;
  final Color text;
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
  Color get barShadowColor =>
      isDark ? const Color(0x55000000) : const Color(0x0F0F172A);

  static const light = AppPalette(
    background: Color(0xFFF3F4F6),
    backgroundRaised: Color(0xFFECEEF2),
    panel: Color(0xFFFFFFFF),
    panelSoft: Color(0xFFF6F7F9),
    cardBorder: Color(0xFFECEEF2),
    text: Color(0xFF111827),
    muted: Color(0xFF6B7280),
    line: Color(0xFFE5E7EB),
    lineStrong: Color(0xFFD1D5DB),
    accent: Color(0xFFE85028),
    accentSoft: Color(0xFFFFF1EC),
    accentBorder: Color(0xFFFCD5C8),
    sage: Color(0xFF1E9E63),
    sageSoft: Color(0xFFEAF8F1),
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
    cardShadows: AppShadows.card,
    softShadows: AppShadows.soft,
    isDark: false,
  );

  static const dark = AppPalette(
    background: Color(0xFF0B0D12),
    backgroundRaised: Color(0xFF1C2029),
    panel: Color(0xFF151821),
    panelSoft: Color(0xFF1D212D),
    cardBorder: Color(0xFF262B38),
    text: Color(0xFFF3F4F6),
    muted: Color(0xFF9CA3AF),
    line: Color(0xFF262B38),
    lineStrong: Color(0xFF374151),
    accent: Color(0xFFF0643E),
    accentSoft: Color(0xFF2E1B16),
    accentBorder: Color(0xFF5B2E22),
    sage: Color(0xFF34C782),
    sageSoft: Color(0xFF122B21),
    sageBorder: Color(0xFF1F4F3B),
    indigo: Color(0xFF7C8CFF),
    indigoSoft: Color(0xFF1A1E36),
    indigoBorder: Color(0xFF313966),
    danger: Color(0xFFF87171),
    dangerSoft: Color(0xFF2D161A),
    dangerBorder: Color(0xFF5C262E),
    amber: Color(0xFFFBBF24),
    amberSoft: Color(0xFF2B2112),
    bodySilhouette: Color(0xFF343A4A),
    cardShadows: AppShadows.darkCard,
    softShadows: AppShadows.darkSoft,
    isDark: true,
  );

  @override
  AppPalette copyWith({
    Color? background,
    Color? backgroundRaised,
    Color? panel,
    Color? panelSoft,
    Color? cardBorder,
    Color? text,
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
    backgroundRaised: backgroundRaised ?? this.backgroundRaised,
    panel: panel ?? this.panel,
    panelSoft: panelSoft ?? this.panelSoft,
    cardBorder: cardBorder ?? this.cardBorder,
    text: text ?? this.text,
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
      backgroundRaised:
          Color.lerp(backgroundRaised, other.backgroundRaised, t)!,
      panel: Color.lerp(panel, other.panel, t)!,
      panelSoft: Color.lerp(panelSoft, other.panelSoft, t)!,
      cardBorder: Color.lerp(cardBorder, other.cardBorder, t)!,
      text: Color.lerp(text, other.text, t)!,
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
    ThemeMode.system,
  );

  static Future<void> load() async {
    final prefs = await SharedPreferences.getInstance();
    final raw = prefs.getString(_prefsKey);
    mode.value = switch (raw) {
      'light' => ThemeMode.light,
      'dark' => ThemeMode.dark,
      _ => ThemeMode.system,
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
          onSecondary: Colors.white,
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
            fontSize: 16,
            height: 1.35,
            fontWeight: FontWeight.w700,
            letterSpacing: -0.2,
          ),
          bodyLarge: TextStyle(color: p.text, fontSize: 15, height: 1.5),
          bodyMedium: TextStyle(color: p.muted, fontSize: 14, height: 1.5),
          bodySmall: TextStyle(color: p.muted, fontSize: 12, height: 1.4),
          labelLarge: const TextStyle(
            fontSize: 15,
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
            borderRadius: BorderRadius.circular(14),
            borderSide: BorderSide(color: p.line),
          ),
          enabledBorder: OutlineInputBorder(
            borderRadius: BorderRadius.circular(14),
            borderSide: BorderSide(color: p.line),
          ),
          focusedBorder: OutlineInputBorder(
            borderRadius: BorderRadius.circular(14),
            borderSide: BorderSide(color: p.accent, width: 1.5),
          ),
          errorBorder: OutlineInputBorder(
            borderRadius: BorderRadius.circular(14),
            borderSide: BorderSide(color: p.danger),
          ),
          focusedErrorBorder: OutlineInputBorder(
            borderRadius: BorderRadius.circular(14),
            borderSide: BorderSide(color: p.danger, width: 1.5),
          ),
        ),
        chipTheme: ChipThemeData(
          backgroundColor: p.panel,
          selectedColor: p.text,
          disabledColor: p.panelSoft,
          side: BorderSide(color: p.line),
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(999),
          ),
          labelStyle: TextStyle(
            color: WidgetStateColor.resolveWith(
              (states) => states.contains(WidgetState.selected)
                  ? p.onText
                  : p.text,
            ),
            fontWeight: FontWeight.w600,
            fontSize: 13,
          ),
          secondaryLabelStyle: TextStyle(
            color: p.onText,
            fontWeight: FontWeight.w600,
            fontSize: 13,
          ),
          checkmarkColor: p.onText,
          iconTheme: IconThemeData(size: 15, color: p.muted),
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
        ),
        bottomSheetTheme: BottomSheetThemeData(
          backgroundColor: p.panel,
          modalBackgroundColor: p.panel,
          surfaceTintColor: Colors.transparent,
          shape: const RoundedRectangleBorder(
            borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
          ),
          showDragHandle: true,
          dragHandleColor: p.lineStrong,
        ),
        dialogTheme: DialogThemeData(
          backgroundColor: p.panel,
          surfaceTintColor: Colors.transparent,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(20),
          ),
          titleTextStyle: TextStyle(
            color: p.text,
            fontSize: 18,
            fontWeight: FontWeight.w700,
          ),
          contentTextStyle: TextStyle(color: p.muted, fontSize: 14, height: 1.5),
        ),
        filledButtonTheme: FilledButtonThemeData(
          style: FilledButton.styleFrom(
            backgroundColor: p.text,
            foregroundColor: p.onText,
            disabledBackgroundColor: p.lineStrong,
            disabledForegroundColor: p.muted,
            elevation: 0,
            minimumSize: const Size.fromHeight(52),
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(14),
            ),
            textStyle: const TextStyle(
              fontWeight: FontWeight.w700,
              fontSize: 15,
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
              borderRadius: BorderRadius.circular(14),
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
            minimumSize: const Size(44, 44),
            textStyle: const TextStyle(
              fontWeight: FontWeight.w600,
              fontSize: 14,
            ),
          ),
        ),
        iconButtonTheme: IconButtonThemeData(
          style: IconButton.styleFrom(
            foregroundColor: p.text,
            minimumSize: const Size(44, 44),
          ),
        ),
        snackBarTheme: SnackBarThemeData(
          backgroundColor: p.isDark ? const Color(0xFF232836) : p.text,
          contentTextStyle: const TextStyle(color: Colors.white, fontSize: 14),
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(14),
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
