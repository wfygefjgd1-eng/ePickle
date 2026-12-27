import 'package:flutter/cupertino.dart' show CupertinoPageTransitionsBuilder;
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

/// System grouped backgrounds, adaptive labels and one accent per palette.
abstract final class AppTheme {
  static final light = _build(dark: false);
  static final blue = _build(dark: true);
  static final orange = _build(dark: true, classic: true);

  static ThemeData _build({required bool dark, bool classic = false}) {
    final typography = Typography.material2021(platform: defaultTargetPlatform);
    final text = dark ? typography.white : typography.black;
    final brightness = dark ? Brightness.dark : Brightness.light;
    final accent = classic
        ? const Color(0xFFFF6B35)
        : dark
        ? const Color(0xFF409CFF)
        : const Color(0xFF0066D6);
    final background = dark ? Colors.black : const Color(0xFFF2F2F7);
    final panel = classic
        ? const Color(0xFF2A2A2A)
        : dark
        ? const Color(0xFF1C1C1E)
        : Colors.white;
    final ink = dark ? Colors.white : const Color(0xFF17171B);
    final secondary = dark ? const Color(0xFFADAEB5) : const Color(0xFF64646C);
    final rule = dark ? const Color(0xFF39393D) : const Color(0xFFE3E3E8);
    final control = dark ? const Color(0xFF303034) : const Color(0xFFE7E7ED);
    final colors =
        ColorScheme.fromSeed(
          seedColor: accent,
          brightness: brightness,
        ).copyWith(
          primary: accent,
          onPrimary: dark ? Colors.black : Colors.white,
          secondary: accent,
          surface: panel,
          surfaceContainer: panel,
          surfaceContainerLow: panel,
          surfaceContainerHigh: control,
          surfaceContainerHighest: control,
          surfaceTint: Colors.transparent,
          onSurface: ink,
          onSurfaceVariant: secondary,
          outlineVariant: rule,
          outline: secondary,
          error: dark ? const Color(0xFFFF6961) : const Color(0xFFC62C36),
        );
    final overlay =
        (dark ? SystemUiOverlayStyle.light : SystemUiOverlayStyle.dark)
            .copyWith(
              statusBarColor: Colors.transparent,
              systemNavigationBarColor: Colors.transparent,
              systemNavigationBarIconBrightness: dark
                  ? Brightness.light
                  : Brightness.dark,
            );
    return ThemeData(
      useMaterial3: true,
      brightness: brightness,
      colorScheme: colors,
      scaffoldBackgroundColor: background,
      canvasColor: background,
      cardColor: panel,
      dividerColor: rule,
      splashFactory: NoSplash.splashFactory,
      highlightColor: ink.withValues(alpha: .075),
      appBarTheme: AppBarTheme(
        centerTitle: !classic,
        backgroundColor: background,
        foregroundColor: ink,
        elevation: 0,
        scrolledUnderElevation: 0,
        systemOverlayStyle: overlay,
        surfaceTintColor: Colors.transparent,
        titleTextStyle: text.titleMedium?.copyWith(
          color: ink,
          fontSize: 17,
          fontWeight: FontWeight.w600,
        ),
      ),
      cardTheme: CardThemeData(
        color: panel,
        elevation: 0,
        surfaceTintColor: Colors.transparent,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(18)),
      ),
      dividerTheme: DividerThemeData(color: rule, thickness: .6, space: .6),
      bottomSheetTheme: BottomSheetThemeData(
        backgroundColor: background,
        modalBackgroundColor: background,
        surfaceTintColor: Colors.transparent,
        dragHandleColor: secondary.withValues(alpha: .4),
        shape: const RoundedRectangleBorder(
          borderRadius: BorderRadius.vertical(top: Radius.circular(26)),
        ),
      ),
      dialogTheme: DialogThemeData(backgroundColor: panel),
      inputDecorationTheme: InputDecorationTheme(
        filled: true,
        fillColor: control,
        hintStyle: TextStyle(color: secondary),
        border: const OutlineInputBorder(
          borderSide: BorderSide.none,
          borderRadius: BorderRadius.all(Radius.circular(14)),
        ),
      ),
      listTileTheme: ListTileThemeData(
        textColor: ink,
        iconColor: secondary,
        titleTextStyle: text.bodyLarge?.copyWith(color: ink, fontSize: 16),
        subtitleTextStyle: text.bodySmall?.copyWith(
          color: secondary,
          fontSize: 13,
          height: 1.4,
        ),
      ),
      switchTheme: SwitchThemeData(
        thumbColor: const WidgetStatePropertyAll(Colors.white),
        trackOutlineColor: const WidgetStatePropertyAll(Colors.transparent),
        trackColor: WidgetStateProperty.resolveWith(
          (states) => states.contains(WidgetState.selected)
              ? (classic ? accent : const Color(0xFF34C759))
              : (dark ? const Color(0xFF48484A) : const Color(0xFFD1D1D6)),
        ),
      ),
      pageTransitionsTheme: const PageTransitionsTheme(
        builders: {
          TargetPlatform.iOS: CupertinoPageTransitionsBuilder(),
          TargetPlatform.windows: CupertinoPageTransitionsBuilder(),
          TargetPlatform.android: CupertinoPageTransitionsBuilder(),
        },
      ),
    );
  }
}
