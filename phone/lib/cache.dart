import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import 'models.dart';
import 'prefs.dart';

/// What was seen, kept on the phone up to a size limit (1 GB to start with). When it's full, what was seen longest ago goes
/// first. Offline, the app shows what is here.
class Cache extends ChangeNotifier {
  Cache._();
  static final Cache I = Cache._();

  late Directory _dir;
  late File _indexFile, _metaFile;
  /// file name → (bytes, last seen in ms)
  final Map<String, (int, int)> _files = {};
  /// file id → the file's details, for showing it offline
  final Map<int, Map<String, dynamic>> _meta = {};
  int _total = 0;
  int get totalBytes => _total;
  int get capBytes => Prefs.I.cacheMb * 1024 * 1024;
  Timer? _saveTimer;

  Future<void> init() async {
    final base = await getApplicationCacheDirectory();
    _dir = Directory(p.join(base.path, 'ginkgo'));
    await _dir.create(recursive: true);
    _indexFile = File(p.join(_dir.path, '_index.json'));
    _metaFile = File(p.join(_dir.path, '_meta.json'));
    try {
      if (await _indexFile.exists()) {
        final m = jsonDecode(await _indexFile.readAsString()) as Map;
        m.forEach((k, v) => _files[k as String] = ((v as List)[0] as int, v[1] as int));
      }
    } catch (_) {
      _files.clear();
    }
    try {
      if (await _metaFile.exists()) {
        final m = jsonDecode(await _metaFile.readAsString()) as Map;
        m.forEach((k, v) => _meta[int.parse(k as String)] = (v as Map).cast<String, dynamic>());
      }
    } catch (_) {
      _meta.clear();
    }
    // the list and the folder agree: files the list doesn't know are counted, entries without a file dropped
    final onDisk = <String, int>{};
    await for (final f in _dir.list()) {
      if (f is File) {
        final n = p.basename(f.path);
        if (n.startsWith('_')) continue;
        onDisk[n] = await f.length();
      }
    }
    _files.removeWhere((k, _) => !onDisk.containsKey(k));
    final now = DateTime.now().millisecondsSinceEpoch;
    onDisk.forEach((k, v) => _files.putIfAbsent(k, () => (v, now - 86400000)));
    _total = _files.values.fold(0, (a, b) => a + b.$1);
    _dropOrphanMeta();
    unawaited(trim());
  }

  static int? idOf(String name) {
    final u = name.indexOf('_');
    if (u < 0) return null;
    final dot = name.indexOf('.', u);
    return int.tryParse(name.substring(u + 1, dot < 0 ? name.length : dot));
  }

  String _path(String name) => p.join(_dir.path, name);

  /// The saved copy, if there is one (it counts as seen now).
  Future<Uint8List?> read(String name) async {
    if (!_files.containsKey(name)) return null;
    try {
      final b = await File(_path(name)).readAsBytes();
      _files[name] = (b.length, DateTime.now().millisecondsSinceEpoch);
      _saveSoon();
      return b;
    } catch (_) {
      _forget(name);
      return null;
    }
  }

  bool has(String name) => _files.containsKey(name);
  File fileFor(String name) => File(_path(name));

  Future<void> write(String name, Uint8List bytes) async {
    if (bytes.length > capBytes ~/ 4) return; // a single file may not take over the cache
    try {
      await File(_path(name)).writeAsBytes(bytes, flush: false);
      final old = _files[name]?.$1 ?? 0;
      _files[name] = (bytes.length, DateTime.now().millisecondsSinceEpoch);
      _total += bytes.length - old;
      _saveSoon();
      if (_total > capBytes) unawaited(trim());
    } catch (_) {}
  }

  /// Remembers a file's details, so it can be shown when the PC can't be reached.
  void remember(Item it) {
    _meta[it.id] = {...it.toJson(), 'seen': DateTime.now().millisecondsSinceEpoch};
    _saveSoon();
  }

  void _forget(String name) {
    final v = _files.remove(name);
    if (v != null) _total -= v.$1;
  }

  void _dropOrphanMeta() {
    final ids = <int>{};
    for (final k in _files.keys) {
      final id = idOf(k);
      if (id != null) ids.add(id);
    }
    _meta.removeWhere((id, _) => !ids.contains(id));
  }

  bool _trimming = false;
  /// Down to 90% of the limit, longest-unseen first.
  Future<void> trim() async {
    if (_trimming || _total <= capBytes) return;
    _trimming = true;
    try {
      final target = (capBytes * 0.9).round();
      final byAge = _files.entries.toList()..sort((a, b) => a.value.$2.compareTo(b.value.$2));
      for (final e in byAge) {
        if (_total <= target) break;
        try {
          await File(_path(e.key)).delete();
        } catch (_) {}
        _forget(e.key);
      }
      _dropOrphanMeta();
      _saveSoon();
      notifyListeners();
    } finally {
      _trimming = false;
    }
  }

  /// Drops what's kept for these files (they changed on the PC, such as turned pictures).
  Future<void> purge(Iterable<int> ids) async {
    final set = ids.toSet();
    for (final k in _files.keys.where((k) => set.contains(idOf(k))).toList()) {
      try {
        await File(_path(k)).delete();
      } catch (_) {}
      _forget(k);
    }
    _saveSoon();
  }

  Future<void> clear() async {
    for (final k in _files.keys.toList()) {
      try {
        await File(_path(k)).delete();
      } catch (_) {}
    }
    _files.clear();
    _meta.clear();
    _total = 0;
    await _saveNow();
    notifyListeners();
  }

  /// What can be shown offline: files with a saved picture, most recently seen first.
  List<Item> offlineItems() {
    final have = <int>{};
    for (final k in _files.keys) {
      if (k.startsWith('t') || k.startsWith('p_') || k.startsWith('z_') || k.startsWith('o_')) {
        final id = idOf(k);
        if (id != null) have.add(id);
      }
    }
    final list = _meta.entries.where((e) => have.contains(e.key)).toList()
      ..sort((a, b) => ((b.value['seen'] as int?) ?? 0).compareTo((a.value['seen'] as int?) ?? 0));
    return [for (final e in list) Item(e.value)];
  }

  int get offlineCount => offlineItems().length;

  void _saveSoon() {
    _saveTimer ??= Timer(const Duration(seconds: 3), () {
      _saveTimer = null;
      _saveNow();
    });
  }

  Future<void> _saveNow() async {
    try {
      final idx = {for (final e in _files.entries) e.key: [e.value.$1, e.value.$2]};
      await File('${_indexFile.path}.tmp').writeAsString(jsonEncode(idx));
      await File('${_indexFile.path}.tmp').rename(_indexFile.path);
      final meta = {for (final e in _meta.entries) '${e.key}': e.value};
      await File('${_metaFile.path}.tmp').writeAsString(jsonEncode(meta));
      await File('${_metaFile.path}.tmp').rename(_metaFile.path);
    } catch (_) {}
  }

  Future<void> flush() async {
    _saveTimer?.cancel();
    _saveTimer = null;
    await _saveNow();
  }

  /// A scratch file for a download in progress (not counted in the cache).
  File scratch(String name) => File(p.join(_dir.path, '_dl_$name'));
}
