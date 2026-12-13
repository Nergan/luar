import 'package:flutter/material.dart';

const ink = Color(0xFF1E1E1E);
const lime = Color(0xFFDEFBAC);
const paper = Color(0xFFFFFFFF);
const black = Color(0xFF000000);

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
        shape: const RoundedRectangleBorder(side: BorderSide(color: lime, width: 2)),
        textStyle: const TextStyle(fontWeight: FontWeight.w600, fontSize: 16),
        minimumSize: const Size.fromHeight(52),
      ),
    ),
    outlinedButtonTheme: OutlinedButtonThemeData(
      style: OutlinedButton.styleFrom(
        foregroundColor: lime,
        side: const BorderSide(color: lime, width: 2),
        shape: const RoundedRectangleBorder(),
        minimumSize: const Size.fromHeight(52),
      ),
    ),
    inputDecorationTheme: const InputDecorationTheme(
      filled: true,
      fillColor: ink,
      hintStyle: TextStyle(color: lime),
      labelStyle: TextStyle(color: lime),
      enabledBorder: OutlineInputBorder(borderSide: BorderSide(color: lime, width: 2), borderRadius: BorderRadius.zero),
      focusedBorder: OutlineInputBorder(borderSide: BorderSide(color: lime, width: 2), borderRadius: BorderRadius.zero),
      border: OutlineInputBorder(borderSide: BorderSide(color: lime, width: 2), borderRadius: BorderRadius.zero),
    ),
    dialogTheme: const DialogThemeData(
      backgroundColor: ink,
      surfaceTintColor: ink,
      shape: RoundedRectangleBorder(side: BorderSide(color: lime, width: 2)),
    ),
  );
}
