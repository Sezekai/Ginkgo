import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

/// The phone's own settings: a small JSON file in the app's private folder.
class Prefs extends ChangeNotifier {
  Prefs._();
  static final Prefs I = Prefs._();

  late File _file;
  Map<String, dynamic> _m = {};

  Future<void> load() async {
    final dir = await getApplicationSupportDirectory();
    _file = File(p.join(dir.path, 'settings.json'));
    try {
      if (await _file.exists()) _m = (jsonDecode(await _file.readAsString()) as Map).cast<String, dynamic>();
    } catch (_) {
      _m = {};
    }
  }

  T get<T>(String key, T fallback) {
    final v = _m[key];
    if (v is T) return v;
    if (T == double && v is int) return v.toDouble() as T;
    return fallback;
  }

  void put(String key, Object? value) {
    if (value == null) {
      _m.remove(key);
    } else {
      _m[key] = value;
    }
    _save();
    notifyListeners();
  }

  bool _saving = false, _again = false;
  Future<void> _save() async {
    if (_saving) {
      _again = true;
      return;
    }
    _saving = true;
    try {
      do {
        _again = false;
        final tmp = File('${_file.path}.tmp');
        await tmp.writeAsString(jsonEncode(_m));
        await tmp.rename(_file.path);
      } while (_again);
    } catch (_) {
    } finally {
      _saving = false;
    }
  }

  // ---- the settings themselves ----
  /// The most the saved pictures may take on this phone, in MB (1 GB to start with).
  int get cacheMb => get<int>('cacheMb', 1024);
  set cacheMb(int v) => put('cacheMb', v);
  /// Pictures are fitted to this many pixels on their longest side (0 = the original file).
  int get picMax => get<int>('picMax', 2560);
  set picMax(int v) => put('picMax', v);
  double get tileWidth => get<double>('tileWidth', 130);
  set tileWidth(double v) => put('tileWidth', v);
  double get slideSeconds => get<double>('slideSeconds', 5);
  set slideSeconds(double v) => put('slideSeconds', v);
  // ---- the grid ----
  /// masonry (columns, each picture its own shape), grid (squares) or rows (equal rows, as on the PC)
  String get layout => get<String>('layout', 'masonry');
  set layout(String v) => put('layout', v);
  /// Folder covers in Browse: pc (tall, as on the PC), square, wide or own (each cover its picture's shape)
  String get folderShape => get<String>('folderShape', 'pc');
  set folderShape(String v) => put('folderShape', v);
  bool get gifsPlay => get<bool>('gifsPlay', true);
  set gifsPlay(bool v) => put('gifsPlay', v);
  bool get hideBars => get<bool>('hideBars', true);
  set hideBars(bool v) => put('hideBars', v);
  /// Home's folders left out (the phone's own choice; null until chosen, when the PC's is used)
  List<String>? get homeOff => (_m['homeOff'] as List?)?.cast<String>();
  set homeOff(List<String>? v) => put('homeOff', v);

  // ---- appearance (the phone's own, separate from the PC's) ----
  String get theme => get<String>('theme', 'ginkgo');
  set theme(String v) => put('theme', v);
  String get accent => get<String>('accent', 'Violet');
  set accent(String v) => put('accent', v);
  double get tileRadius => get<double>('tileRadius', 0);
  set tileRadius(double v) => put('tileRadius', v);
  double get tileGap => get<double>('tileGap', 3);
  set tileGap(double v) => put('tileGap', v);
  bool get badges => get<bool>('badges', true);
  set badges(bool v) => put('badges', v);
  bool get stars => get<bool>('stars', true);
  set stars(bool v) => put('stars', v);
  double get textScale => get<double>('textScale', 1.0);
  set textScale(double v) => put('textScale', v);
  bool get navLabels => get<bool>('navLabels', true);
  set navLabels(bool v) => put('navLabels', v);
  bool get compactBars => get<bool>('compactBars', false);
  set compactBars(bool v) => put('compactBars', v);
  /// The viewer's background: black, or the theme's own
  bool get viewerBlack => get<bool>('viewerBlack', true);
  set viewerBlack(bool v) => put('viewerBlack', v);
  /// Seconds skipped by a double tap on a video's side
  int get seekSeconds => get<int>('seekSeconds', 10);
  set seekSeconds(int v) => put('seekSeconds', v);

  List<String> get recentFolders => (get<List>('recentFolders', const [])).cast<String>();
  void addRecentFolder(String f) {
    final l = recentFolders.where((x) => x != f).toList()..insert(0, f);
    put('recentFolders', l.take(8).toList());
  }
}
