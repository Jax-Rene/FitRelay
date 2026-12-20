import 'package:flutter/cupertino.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

abstract final class AppColors {
  // Swiss Editorial Athletic / Precision Industrial Print Palette
  static const background = Color(0xFFFAF9F6);
  static const backgroundRaised = Color(0xFFF2F0EA);
  static const panel = Color(0xFFFFFFFF);
  static const panelSoft = Color(0xFFF3F2EC);
  static const ink = Color(0xFF141413);
  static const text = Color(0xFF141413);
  static const obsidian = Color(0xFF141413);
  static const obsidianSurface = Color(0xFF1F1F1D);
  static const obsidianLine = Color(0xFF2D2D2A);
  static const line = Color(0xFFE5E3DC);
  static const lineStrong = Color(0xFFCECCC3);
  static const muted = Color(0xFF6B6A64);

  // Restrained athletic accents
  static const accent = Color(0xFFD94F2A);
  static const accentSoft = Color(0xFFFDF0EB);
  static const accentBorder = Color(0xFFF0C6B9);
  static const sage = Color(0xFF236B4B);
  static const sageSoft = Color(0xFFECF5F0);
  static const sageBorder = Color(0xFFC2DFD0);
  static const danger = Color(0xFFC63F32);
  static const dangerSoft = Color(0xFFFDECEB);
  static const dangerBorder = Color(0xFFF0C2BE);
  static const amber = Color(0xFFB36B14);
  static const amberSoft = Color(0xFFFDF3E6);

  // Compatibility aliases kept to avoid churn during screen refactor; all map to light tokens
  static const lime = accent;
  static const limeDeep = accent;
  static const limeSurface = accentSoft;
  static const coral = danger;
  static const sky = sage;
  static const violet = text;
  static const orange = amber;
}

abstract final class AppTextStyles {
  static const tabular = [FontFeature.tabularFigures()];
}

abstract final class AppTheme {
  static ThemeData get light => ThemeData(
    brightness: Brightness.light,
    scaffoldBackgroundColor: AppColors.background,
    colorScheme: const ColorScheme.light(
      primary: AppColors.text,
      onPrimary: Colors.white,
      secondary: AppColors.accent,
      onSecondary: Colors.white,
      surface: AppColors.panel,
      onSurface: AppColors.text,
      surfaceContainerHighest: AppColors.panelSoft,
      outline: AppColors.line,
      error: AppColors.danger,
      onError: Colors.white,
    ),
    splashFactory: InkRipple.splashFactory,
    dividerColor: AppColors.line,
    textTheme: const TextTheme(
      displaySmall: TextStyle(
        color: AppColors.text,
        fontSize: 30,
        height: 1.14,
        fontWeight: FontWeight.w800,
        letterSpacing: -0.9,
      ),
      titleLarge: TextStyle(
        color: AppColors.text,
        fontSize: 22,
        height: 1.24,
        fontWeight: FontWeight.w800,
        letterSpacing: -0.5,
      ),
      titleMedium: TextStyle(
        color: AppColors.text,
        fontSize: 16,
        height: 1.3,
        fontWeight: FontWeight.w700,
        letterSpacing: -0.2,
      ),
      bodyLarge: TextStyle(color: AppColors.text, fontSize: 15, height: 1.5),
      bodyMedium: TextStyle(color: AppColors.muted, fontSize: 14, height: 1.5),
      bodySmall: TextStyle(color: AppColors.muted, fontSize: 12, height: 1.4),
      labelLarge: TextStyle(
        fontSize: 15,
        fontWeight: FontWeight.w700,
        letterSpacing: -0.1,
      ),
    ),
    appBarTheme: const AppBarTheme(
      backgroundColor: AppColors.background,
      foregroundColor: AppColors.text,
      surfaceTintColor: Colors.transparent,
      elevation: 0,
      centerTitle: false,
      scrolledUnderElevation: 0,
      systemOverlayStyle: SystemUiOverlayStyle.dark,
      titleTextStyle: TextStyle(
        color: AppColors.text,
        fontSize: 17,
        fontWeight: FontWeight.w700,
        letterSpacing: -0.3,
      ),
    ),
    inputDecorationTheme: InputDecorationTheme(
      filled: true,
      fillColor: AppColors.panelSoft,
      hintStyle: const TextStyle(color: AppColors.muted, fontSize: 14),
      contentPadding: const EdgeInsets.symmetric(horizontal: 14, vertical: 14),
      border: OutlineInputBorder(
        borderRadius: BorderRadius.circular(10),
        borderSide: const BorderSide(color: AppColors.line),
      ),
      enabledBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(10),
        borderSide: const BorderSide(color: AppColors.line),
      ),
      focusedBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(10),
        borderSide: const BorderSide(color: AppColors.text, width: 1.4),
      ),
      errorBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(10),
        borderSide: const BorderSide(color: AppColors.danger),
      ),
      focusedErrorBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(10),
        borderSide: const BorderSide(color: AppColors.danger, width: 1.4),
      ),
    ),
    chipTheme: ChipThemeData(
      backgroundColor: AppColors.panel,
      selectedColor: AppColors.text,
      disabledColor: AppColors.panelSoft,
      side: const BorderSide(color: AppColors.line),
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
      labelStyle: TextStyle(
        color: WidgetStateColor.resolveWith(
          (states) => states.contains(WidgetState.selected)
              ? Colors.white
              : AppColors.text,
        ),
        fontWeight: FontWeight.w600,
        fontSize: 13,
      ),
      secondaryLabelStyle: const TextStyle(
        color: Colors.white,
        fontWeight: FontWeight.w600,
        fontSize: 13,
      ),
      checkmarkColor: Colors.white,
      iconTheme: const IconThemeData(size: 15, color: AppColors.muted),
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
    ),
    bottomSheetTheme: const BottomSheetThemeData(
      backgroundColor: AppColors.panel,
      modalBackgroundColor: AppColors.panel,
      surfaceTintColor: Colors.transparent,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(18)),
      ),
      showDragHandle: true,
      dragHandleColor: AppColors.lineStrong,
    ),
    dialogTheme: DialogThemeData(
      backgroundColor: AppColors.panel,
      surfaceTintColor: Colors.transparent,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
      titleTextStyle: const TextStyle(
        color: AppColors.text,
        fontSize: 18,
        fontWeight: FontWeight.w700,
      ),
      contentTextStyle: const TextStyle(
        color: AppColors.muted,
        fontSize: 14,
        height: 1.5,
      ),
    ),
    filledButtonTheme: FilledButtonThemeData(
      style: FilledButton.styleFrom(
        backgroundColor: AppColors.text,
        foregroundColor: Colors.white,
        disabledBackgroundColor: AppColors.lineStrong,
        disabledForegroundColor: AppColors.muted,
        elevation: 0,
        minimumSize: const Size.fromHeight(52),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
        textStyle: const TextStyle(fontWeight: FontWeight.w700, fontSize: 15),
      ),
    ),
    outlinedButtonTheme: OutlinedButtonThemeData(
      style: OutlinedButton.styleFrom(
        foregroundColor: AppColors.text,
        backgroundColor: AppColors.panel,
        minimumSize: const Size(48, 48),
        side: const BorderSide(color: AppColors.lineStrong),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
        textStyle: const TextStyle(fontWeight: FontWeight.w600, fontSize: 14),
      ),
    ),
    textButtonTheme: TextButtonThemeData(
      style: TextButton.styleFrom(
        foregroundColor: AppColors.text,
        minimumSize: const Size(44, 44),
        textStyle: const TextStyle(fontWeight: FontWeight.w600, fontSize: 14),
      ),
    ),
    iconButtonTheme: IconButtonThemeData(
      style: IconButton.styleFrom(
        foregroundColor: AppColors.text,
        minimumSize: const Size(44, 44),
      ),
    ),
    snackBarTheme: SnackBarThemeData(
      backgroundColor: AppColors.text,
      contentTextStyle: const TextStyle(color: Colors.white, fontSize: 14),
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
      behavior: SnackBarBehavior.floating,
    ),
    progressIndicatorTheme: const ProgressIndicatorThemeData(
      color: AppColors.text,
      linearTrackColor: AppColors.line,
    ),
    pageTransitionsTheme: const PageTransitionsTheme(
      builders: {
        TargetPlatform.android: PredictiveBackPageTransitionsBuilder(),
        TargetPlatform.iOS: CupertinoPageTransitionsBuilder(),
      },
    ),
    useMaterial3: true,
  );
}
