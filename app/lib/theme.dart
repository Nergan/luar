import 'package:flutter/material.dart';

const ink = Color(0xFF1E1E1E);
const lime = Color(0xFFDEFBAC);
const luarRadius = BorderRadius.all(Radius.circular(16));

ThemeData luarTheme() {
  final base = ThemeData(
    useMaterial3: true,
    brightness: Brightness.dark,
    scaffoldBackgroundColor: ink,
    splashFactory: NoSplash.splashFactory,
    highlightColor: ink,
  );
  return base.copyWith(
    colorScheme: const ColorScheme.dark(
      surface: ink,
      primary: lime,
      onPrimary: ink,
      onSurface: lime,
      secondary: lime,
      onSecondary: ink,
    ),
    dividerColor: lime,
    pageTransitionsTheme: const PageTransitionsTheme(
      builders: {
        TargetPlatform.android: RiseFadeTransitions(),
        TargetPlatform.iOS: RiseFadeTransitions(),
        TargetPlatform.windows: RiseFadeTransitions(),
        TargetPlatform.linux: RiseFadeTransitions(),
        TargetPlatform.macOS: RiseFadeTransitions(),
        TargetPlatform.fuchsia: RiseFadeTransitions(),
      },
    ),
    bottomSheetTheme: const BottomSheetThemeData(
      backgroundColor: ink,
      modalBackgroundColor: ink,
      showDragHandle: false,
    ),
    textTheme: base.textTheme.apply(bodyColor: lime, displayColor: lime),
    appBarTheme: const AppBarTheme(
      backgroundColor: ink,
      foregroundColor: lime,
      elevation: 0,
      scrolledUnderElevation: 0,
      centerTitle: false,
    ),
    filledButtonTheme: FilledButtonThemeData(
      style: FilledButton.styleFrom(
        backgroundColor: lime,
        foregroundColor: ink,
        disabledBackgroundColor: ink,
        disabledForegroundColor: lime,
        shape: const RoundedRectangleBorder(borderRadius: luarRadius, side: BorderSide(color: lime, width: 2)),
        textStyle: const TextStyle(fontWeight: FontWeight.w600, fontSize: 16),
        minimumSize: const Size.fromHeight(52),
      ),
    ),
    outlinedButtonTheme: OutlinedButtonThemeData(
      style: OutlinedButton.styleFrom(
        foregroundColor: lime,
        side: const BorderSide(color: lime, width: 2),
        shape: const RoundedRectangleBorder(borderRadius: luarRadius, side: BorderSide(color: lime, width: 2)),
        minimumSize: const Size.fromHeight(52),
      ),
    ),
    inputDecorationTheme: const InputDecorationTheme(
      filled: true,
      fillColor: ink,
      hintStyle: TextStyle(color: lime),
      labelStyle: TextStyle(color: lime),
      enabledBorder: OutlineInputBorder(borderSide: BorderSide(color: lime, width: 2), borderRadius: luarRadius),
      focusedBorder: OutlineInputBorder(borderSide: BorderSide(color: lime, width: 2), borderRadius: luarRadius),
      border: OutlineInputBorder(borderSide: BorderSide(color: lime, width: 2), borderRadius: luarRadius),
    ),
    textButtonTheme: TextButtonThemeData(
      style: TextButton.styleFrom(
        foregroundColor: lime,
        shape: const RoundedRectangleBorder(borderRadius: luarRadius),
      ),
    ),
    switchTheme: SwitchThemeData(
      thumbColor: WidgetStateProperty.resolveWith((states) => states.contains(WidgetState.selected) ? ink : lime),
      trackColor: WidgetStateProperty.resolveWith((states) => states.contains(WidgetState.selected) ? lime : ink),
      trackOutlineColor: const WidgetStatePropertyAll(lime),
    ),
    snackBarTheme: const SnackBarThemeData(
      backgroundColor: ink,
      contentTextStyle: TextStyle(color: lime),
      behavior: SnackBarBehavior.floating,
    ),
    dialogTheme: const DialogThemeData(
      backgroundColor: ink,
      surfaceTintColor: ink,
      shape: RoundedRectangleBorder(borderRadius: luarRadius, side: BorderSide(color: lime, width: 2)),
    ),
  );
}

/// Fade and a short rise when a screen opens.
class RiseFadeTransitions extends PageTransitionsBuilder {
  const RiseFadeTransitions();

  @override
  Widget buildTransitions<T>(PageRoute<T> route, BuildContext context, Animation<double> animation, Animation<double> secondaryAnimation, Widget child) {
    final curved = CurvedAnimation(parent: animation, curve: Curves.easeOutCubic, reverseCurve: Curves.easeInCubic);
    return FadeTransition(
      opacity: curved,
      child: SlideTransition(
        position: Tween<Offset>(begin: const Offset(0.04, 0), end: Offset.zero).animate(curved),
        child: child,
      ),
    );
  }
}
