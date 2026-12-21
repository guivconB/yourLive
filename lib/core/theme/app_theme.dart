import 'package:material_ui/material_ui.dart';

/// Design tokens e tema escuro de estúdio de broadcast (otimizado para OLED / One UI 9).
/// Segue grid estrito de 8px e alto contraste para leitura rápida durante lives.
abstract final class AppColors {
  static const Color canvas = Color(0xFF090B10);
  static const Color surface = Color(0xFF121620);
  static const Color surfaceElevated = Color(0xFF1A2030);
  static const Color surfaceGlass = Color(0xCC10141D);
  static const Color borderSubtle = Color(0xFF283044);

  static const Color textPrimary = Color(0xFFF4F6FB);
  static const Color textSecondary = Color(0xFFA2ACC2);
  static const Color textMuted = Color(0xFF6E7891);

  static const Color liveRed = Color(0xFFFF3B5C);
  static const Color liveRedGlow = Color(0x44FF3B5C);
  static const Color accentCyan = Color(0xFF26D0CE);
  static const Color accentAmber = Color(0xFFFFB020);
  static const Color successGreen = Color(0xFF22C55E);
  static const Color dangerRed = Color(0xFFEF4444);

  // Cores de marca sutis para identificação rápida dos presets
  static const Color youtube = Color(0xFFFF0033);
  static const Color twitch = Color(0xFF9146FF);
  static const Color kick = Color(0xFF53FC18);
  static const Color custom = Color(0xFF38BDF8);
}

abstract final class AppSpacing {
  static const double xs = 8;
  static const double sm = 16;
  static const double md = 24;
  static const double lg = 32;
  static const double xl = 40;
}

abstract final class AppTheme {
  static ThemeData dark() {
    const scheme = ColorScheme.dark(
      primary: AppColors.accentCyan,
      onPrimary: Color(0xFF041316),
      secondary: AppColors.liveRed,
      onSecondary: Colors.white,
      surface: AppColors.surface,
      onSurface: AppColors.textPrimary,
      error: AppColors.dangerRed,
      outline: AppColors.borderSubtle,
    );

    return ThemeData(
      useMaterial3: true,
      brightness: Brightness.dark,
      scaffoldBackgroundColor: AppColors.canvas,
      colorScheme: scheme,
      appBarTheme: const AppBarTheme(
        backgroundColor: Colors.transparent,
        elevation: 0,
        scrolledUnderElevation: 0,
        foregroundColor: AppColors.textPrimary,
      ),
      cardTheme: CardThemeData(
        color: AppColors.surfaceElevated,
        elevation: 0,
        margin: EdgeInsets.zero,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(16),
          side: const BorderSide(color: AppColors.borderSubtle),
        ),
      ),
      inputDecorationTheme: InputDecorationTheme(
        filled: true,
        fillColor: AppColors.canvas,
        contentPadding: const EdgeInsets.symmetric(
          horizontal: AppSpacing.sm,
          vertical: AppSpacing.sm,
        ),
        labelStyle: const TextStyle(color: AppColors.textSecondary),
        hintStyle: const TextStyle(color: AppColors.textMuted),
        border: OutlineInputBorder(
          borderRadius: BorderRadius.circular(12),
          borderSide: const BorderSide(color: AppColors.borderSubtle),
        ),
        enabledBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(12),
          borderSide: const BorderSide(color: AppColors.borderSubtle),
        ),
        focusedBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(12),
          borderSide: const BorderSide(color: AppColors.accentCyan, width: 1.5),
        ),
      ),
      snackBarTheme: SnackBarThemeData(
        behavior: SnackBarBehavior.floating,
        backgroundColor: AppColors.surfaceElevated,
        contentTextStyle: const TextStyle(color: AppColors.textPrimary),
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(12),
          side: const BorderSide(color: AppColors.borderSubtle),
        ),
      ),
    );
  }
}
