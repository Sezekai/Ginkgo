import 'package:material_ui/material_ui.dart';

/// Ginkgo's colours on the PC, so the phone app looks like it.
class Tokens {
  const Tokens();
  Color get bg => const Color(0xFF121214);
  Color get bar => const Color(0xFF1C1C20);
  Color get surface => const Color(0xFF161619);
  Color get field => const Color(0xFF26262C);
  Color get edge => const Color(0xFF3A3A42);
  Color get text => const Color(0xFFE4E4E8);
  Color get dim => const Color(0xFF9AA0A6);
  Color get accent => const Color(0xFF8A5CF5);
  Color get accentSoft => const Color(0xFFC9A8FF);
  Color get star => const Color(0xFFFFC83D);
}

const tk = Tokens();

ThemeData ginkgoTheme() {
  final scheme = ColorScheme.fromSeed(seedColor: tk.accent, brightness: Brightness.dark).copyWith(
    primary: tk.accent,
    secondary: tk.accentSoft,
    surface: tk.bg,
    onSurface: tk.text,
    surfaceContainer: tk.bar,
    surfaceContainerHigh: tk.field,
    surfaceContainerHighest: tk.field,
    outline: tk.edge,
  );
  final base = ThemeData(colorScheme: scheme, useMaterial3: true, fontFamily: 'Inter', brightness: Brightness.dark);
  return base.copyWith(
    scaffoldBackgroundColor: tk.bg,
    appBarTheme: AppBarTheme(backgroundColor: tk.bar, foregroundColor: tk.text, elevation: 0, scrolledUnderElevation: 0, titleTextStyle: TextStyle(fontFamily: 'Inter', fontSize: 18, fontWeight: FontWeight.w600, color: tk.text)),
    navigationBarTheme: NavigationBarThemeData(
      backgroundColor: tk.bar,
      indicatorColor: tk.accent.withValues(alpha: 0.30),
      labelTextStyle: WidgetStatePropertyAll(TextStyle(fontFamily: 'Inter', fontSize: 12, color: tk.text)),
      height: 64,
    ),
    inputDecorationTheme: InputDecorationTheme(
      filled: true,
      fillColor: tk.field,
      isDense: true,
      border: OutlineInputBorder(borderRadius: BorderRadius.circular(10), borderSide: BorderSide.none),
    ),
    dialogTheme: DialogThemeData(backgroundColor: tk.bar),
    bottomSheetTheme: BottomSheetThemeData(backgroundColor: tk.bar),
    snackBarTheme: SnackBarThemeData(backgroundColor: tk.field, contentTextStyle: TextStyle(color: tk.text, fontFamily: 'Inter')),
    dividerTheme: DividerThemeData(color: tk.edge.withValues(alpha: 0.6)),
  );
}
