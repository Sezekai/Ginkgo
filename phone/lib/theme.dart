import 'package:material_ui/material_ui.dart';

import 'prefs.dart';

/// A colour scheme for the phone app (its own, separate from the PC's look).
class Palette {
  const Palette(this.name, {required this.bg, required this.bar, required this.surface, required this.field, required this.edge, required this.text, required this.dim, this.light = false});
  final String name;
  final Color bg, bar, surface, field, edge, text, dim;
  final bool light;
}

const palettes = <String, Palette>{
  'ginkgo': Palette('Ginkgo (dark)', bg: Color(0xFF121214), bar: Color(0xFF1C1C20), surface: Color(0xFF161619), field: Color(0xFF26262C), edge: Color(0xFF3A3A42), text: Color(0xFFE4E4E8), dim: Color(0xFF9AA0A6)),
  'black': Palette('Black (AMOLED)', bg: Color(0xFF000000), bar: Color(0xFF0A0A0C), surface: Color(0xFF08080A), field: Color(0xFF1A1A1E), edge: Color(0xFF2C2C32), text: Color(0xFFE8E8EC), dim: Color(0xFF8E949A)),
  'midnight': Palette('Midnight', bg: Color(0xFF0E1320), bar: Color(0xFF151C2E), surface: Color(0xFF111827), field: Color(0xFF1F2940), edge: Color(0xFF33405E), text: Color(0xFFE2E8F5), dim: Color(0xFF94A0B8)),
  'moss': Palette('Moss', bg: Color(0xFF111612), bar: Color(0xFF19201A), surface: Color(0xFF141A15), field: Color(0xFF243026), edge: Color(0xFF38473A), text: Color(0xFFE3EBE2), dim: Color(0xFF97A597)),
  'plum': Palette('Plum', bg: Color(0xFF17111C), bar: Color(0xFF211828), surface: Color(0xFF1B1421), field: Color(0xFF2E2238), edge: Color(0xFF46355A), text: Color(0xFFEDE4F3), dim: Color(0xFFA698B2)),
  'light': Palette('Light', bg: Color(0xFFF4F4F6), bar: Color(0xFFFFFFFF), surface: Color(0xFFE9E9EE), field: Color(0xFFE2E2E8), edge: Color(0xFFC9C9D2), text: Color(0xFF1C1C22), dim: Color(0xFF5E6470), light: true),
};

const accents = <String, Color>{
  'Violet': Color(0xFF8A5CF5),
  'Ginkgo gold': Color(0xFFE0A526),
  'Leaf': Color(0xFF4CAF50),
  'Teal': Color(0xFF14B8A6),
  'Sky': Color(0xFF3B82F6),
  'Rose': Color(0xFFEC4899),
  'Coral': Color(0xFFF97366),
  'Silver': Color(0xFF9CA3AF),
};

/// The colours in use now (from the phone's Appearance settings).
class Tokens {
  Palette get p => palettes[Prefs.I.theme] ?? palettes['ginkgo']!;
  Color get bg => p.bg;
  Color get bar => p.bar;
  Color get surface => p.surface;
  Color get field => p.field;
  Color get edge => p.edge;
  Color get text => p.text;
  Color get dim => p.dim;
  Color get accent => accents[Prefs.I.accent] ?? accents['Violet']!;
  Color get accentSoft => Color.lerp(accent, p.light ? Colors.black : Colors.white, 0.45)!;
  Color get star => const Color(0xFFFFC83D);
  bool get light => p.light;
}

final tk = Tokens();

ThemeData ginkgoTheme() {
  final scheme = ColorScheme.fromSeed(seedColor: tk.accent, brightness: tk.light ? Brightness.light : Brightness.dark).copyWith(
    primary: tk.accent,
    secondary: tk.accentSoft,
    surface: tk.bg,
    onSurface: tk.text,
    surfaceContainer: tk.bar,
    surfaceContainerHigh: tk.field,
    surfaceContainerHighest: tk.field,
    outline: tk.edge,
  );
  final base = ThemeData(colorScheme: scheme, useMaterial3: true, fontFamily: 'Inter', brightness: tk.light ? Brightness.light : Brightness.dark);
  return base.copyWith(
    scaffoldBackgroundColor: tk.bg,
    appBarTheme: AppBarTheme(backgroundColor: tk.bar, foregroundColor: tk.text, elevation: 0, scrolledUnderElevation: 0, titleTextStyle: TextStyle(fontFamily: 'Inter', fontSize: 18, fontWeight: FontWeight.w600, color: tk.text)),
    navigationBarTheme: NavigationBarThemeData(
      backgroundColor: tk.bar,
      indicatorColor: tk.accent.withValues(alpha: 0.30),
      labelTextStyle: WidgetStatePropertyAll(TextStyle(fontFamily: 'Inter', fontSize: 12, color: tk.text)),
      height: Prefs.I.compactBars ? 56 : 64,
      labelBehavior: Prefs.I.navLabels ? NavigationDestinationLabelBehavior.alwaysShow : NavigationDestinationLabelBehavior.alwaysHide,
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
