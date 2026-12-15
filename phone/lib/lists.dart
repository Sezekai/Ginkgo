import 'dart:async';

import 'package:flutter/foundation.dart';

import 'cache.dart';
import 'models.dart';
import 'pc.dart';
import 'prefs.dart';

/// What a section shows: the switches, order and search sent to the PC.
class ListQuery {
  ListQuery({required this.section, this.folder = '', this.search = '', this.sort = '', this.reverse, this.levels = 'gnv', this.types = 'igv', this.seed = 1});
  final String section, folder, search, sort, levels, types;
  final bool? reverse;
  final int seed;

  ListQuery copyWith({String? folder, String? search, String? sort, bool? reverse, bool clearReverse = false, String? levels, String? types, int? seed}) => ListQuery(
        section: section,
        folder: folder ?? this.folder,
        search: search ?? this.search,
        sort: sort ?? this.sort,
        reverse: clearReverse ? null : (reverse ?? this.reverse),
        levels: levels ?? this.levels,
        types: types ?? this.types,
        seed: seed ?? this.seed,
      );

  /// What's sent to the PC (Home's folder choice goes with it).
  Map<String, dynamic> body(int offset, int limit) => {
        'section': section,
        'folder': folder,
        'search': search,
        'sort': sort,
        'rev': ?reverse,
        'levels': levels,
        'types': types,
        'seed': seed,
        'offset': offset,
        'limit': limit,
        if (section == 'home' && Prefs.I.homeOff != null) 'off': Prefs.I.homeOff,
      };

  String path(int offset, int limit) {
    final q = {
      'section': section,
      'folder': folder,
      'search': search,
      'sort': sort,
      if (reverse != null) 'rev': reverse! ? '1' : '0',
      'levels': levels,
      'types': types,
      'seed': '$seed',
      'offset': '$offset',
      'limit': '$limit',
    };
    return '/api/list?${Uri(queryParameters: q).query}';
  }
}

/// One section's list, read from the PC a page at a time as you scroll.
class ListController extends ChangeNotifier {
  ListController(this.query);
  ListQuery query;

  final List<Item> items = [];
  List<Tile> tiles = [];
  int total = 0;
  String folder = '', parent = '';
  String sort = '';
  bool reverse = false;
  bool loading = false;
  String? error;
  int _version = -1;
  int _gen = 0;
  static const page = 240;

  bool get done => items.length >= total && _version >= 0;
  bool get loaded => _version >= 0;
  int get version => _version;

  Future<void> reload({ListQuery? q}) async {
    if (q != null) query = q;
    final gen = ++_gen;
    loading = true;
    error = null;
    notifyListeners();
    try {
      final m = await Pc.I.postJson('/api/list', query.body(0, page), timeout: const Duration(seconds: 60));
      if (gen != _gen) return;
      items
        ..clear()
        ..addAll(_items(m));
      tiles = [for (final t in (m['tiles'] as List? ?? const [])) Tile((t as Map).cast<String, dynamic>())];
      total = (m['total'] as num?)?.toInt() ?? 0;
      folder = m['folder'] as String? ?? '';
      parent = m['parent'] as String? ?? '';
      sort = m['sort'] as String? ?? '';
      reverse = m['rev'] as bool? ?? false;
      _version = (m['version'] as num?)?.toInt() ?? 0;
    } catch (e) {
      if (gen != _gen) return;
      error = e.toString();
    } finally {
      if (gen == _gen) {
        loading = false;
        notifyListeners();
      }
    }
  }

  List<Item> _items(Map<String, dynamic> m) {
    final list = [for (final x in (m['items'] as List? ?? const [])) Item((x as Map).cast<String, dynamic>())];
    for (final it in list) {
      Cache.I.remember(it);
    }
    return list;
  }

  Future<void> more() async {
    if (loading || done || error != null) return;
    final gen = _gen;
    loading = true;
    notifyListeners();
    try {
      final m = await Pc.I.postJson('/api/list', query.body(items.length, page), timeout: const Duration(seconds: 60));
      if (gen != _gen) return;
      final v = (m['version'] as num?)?.toInt() ?? 0;
      if (v != _version) {
        // the library changed on the PC meanwhile: start again so nothing is skipped or doubled
        loading = false;
        await reload();
        return;
      }
      items.addAll(_items(m));
      total = (m['total'] as num?)?.toInt() ?? total;
    } catch (e) {
      if (gen == _gen) error = e.toString();
    } finally {
      if (gen == _gen) {
        loading = false;
        notifyListeners();
      }
    }
  }

  /// Reads up to [index] (for the viewer reaching the end of what's loaded).
  Future<void> ensure(int index) async {
    while (!done && items.length <= index && error == null) {
      await more();
      if (loading) await Future<void>.delayed(const Duration(milliseconds: 50));
    }
  }

  void changed() => notifyListeners();
}
