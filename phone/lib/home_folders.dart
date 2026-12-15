import 'package:material_ui/material_ui.dart';

import 'pc.dart';
import 'prefs.dart';
import 'theme.dart';

class _Node {
  _Node(this.path, this.name, this.depth);
  final String path, name;
  final int depth;
  int own = 0, total = 0;
  final List<_Node> kids = [];
}

/// Which folders Home shows on the phone (its own choice; starts as the PC's). Ticking a folder ticks everything inside it.
class HomeFolders extends StatefulWidget {
  const HomeFolders({super.key});
  @override
  State<HomeFolders> createState() => _HomeFoldersState();
}

class _HomeFoldersState extends State<HomeFolders> {
  final Map<String, _Node> _nodes = {};
  final List<_Node> _roots = [];
  Set<String> _off = {};
  List<String> _pcOff = [];
  final Set<String> _open = {};
  String? _error;
  bool _loaded = false;
  final _search = TextEditingController();
  bool _changed = false;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    try {
      final m = await Pc.I.getJson('/api/homefolders', timeout: const Duration(seconds: 60));
      _pcOff = (m['pcOff'] as List).cast<String>();
      for (final f in (m['folders'] as List)) {
        final path = f['path'] as String;
        _ensure(path).own = (f['own'] as num).toInt();
      }
      for (final r in _roots) {
        _tally(r);
      }
      _off = (Prefs.I.homeOff ?? _pcOff).toSet();
      if (mounted) setState(() => _loaded = true);
    } catch (e) {
      if (mounted) setState(() => _error = '$e');
    }
  }

  _Node _ensure(String path) {
    final have = _nodes[path];
    if (have != null) return have;
    final cut = path.lastIndexOf('\\');
    final parent = cut < 0 ? null : _ensure(path.substring(0, cut));
    final n = _Node(path, cut < 0 ? path : path.substring(cut + 1), parent == null ? 0 : parent.depth + 1);
    _nodes[path] = n;
    (parent?.kids ?? _roots).add(n);
    return n;
  }

  int _tally(_Node n) {
    n.kids.sort((a, b) => a.name.toLowerCase().compareTo(b.name.toLowerCase()));
    n.total = n.own + n.kids.fold(0, (a, k) => a + _tally(k));
    return n.total;
  }

  Iterable<_Node> _all(_Node n) sync* {
    yield n;
    for (final k in n.kids) {
      yield* _all(k);
    }
  }

  /// true: all shown, false: none shown, null: some.
  bool? _state(_Node n) {
    var on = 0, off = 0;
    for (final x in _all(n)) {
      if (x.own == 0 && x.kids.isNotEmpty) continue;
      if (_off.contains(x.path)) {
        off++;
      } else {
        on++;
      }
      if (on > 0 && off > 0) return null;
    }
    return off == 0;
  }

  void _set(_Node n, bool show) {
    setState(() {
      for (final x in _all(n)) {
        show ? _off.remove(x.path) : _off.add(x.path);
      }
      _changed = true;
    });
  }

  List<_Node> get _rows {
    final q = _search.text.trim().toLowerCase();
    if (q.isNotEmpty) {
      return _nodes.values.where((n) => n.path.toLowerCase().contains(q)).toList()..sort((a, b) => a.path.toLowerCase().compareTo(b.path.toLowerCase()));
    }
    final out = <_Node>[];
    void walk(_Node n) {
      out.add(n);
      if (_open.contains(n.path)) {
        for (final k in n.kids) {
          walk(k);
        }
      }
    }

    for (final r in _roots) {
      walk(r);
    }
    return out;
  }

  void _save() {
    if (_changed) Prefs.I.homeOff = _off.toList()..sort();
  }

  @override
  Widget build(BuildContext context) {
    final rows = _loaded ? _rows : const <_Node>[];
    final searching = _search.text.trim().isNotEmpty;
    final shown = _nodes.values.where((n) => !_off.contains(n.path)).fold(0, (a, n) => a + n.own);
    return PopScope(
      onPopInvokedWithResult: (_, _) => _save(),
      child: Scaffold(
        appBar: AppBar(
          title: const Text('Folders in Home'),
          actions: [
            PopupMenuButton<String>(
              onSelected: (v) => setState(() {
                _changed = true;
                if (v == 'all') _off.clear();
                if (v == 'pc') _off = _pcOff.toSet();
                if (v == 'none') _off = _nodes.keys.toSet();
              }),
              itemBuilder: (_) => const [
                PopupMenuItem(value: 'all', child: Text('Show every folder')),
                PopupMenuItem(value: 'pc', child: Text('The same as Home on the PC')),
                PopupMenuItem(value: 'none', child: Text('Leave every folder out')),
              ],
            ),
          ],
        ),
        body: _error != null
            ? Center(child: Padding(padding: const EdgeInsets.all(24), child: Text(_error!)))
            : !_loaded
                ? const Center(child: CircularProgressIndicator())
                : Column(children: [
                    Padding(
                      padding: const EdgeInsets.fromLTRB(12, 4, 12, 4),
                      child: TextField(
                        controller: _search,
                        decoration: const InputDecoration(prefixIcon: Icon(Icons.search), hintText: 'Find a folder'),
                        onChanged: (_) => setState(() {}),
                      ),
                    ),
                    Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 4),
                      child: Text('Home shows $shown files. Ticking a folder ticks everything inside it.', style: TextStyle(color: tk.dim, fontSize: 12)),
                    ),
                    Expanded(
                      child: ListView.builder(
                        itemCount: rows.length,
                        itemBuilder: (_, i) {
                          final n = rows[i];
                          final st = _state(n);
                          return InkWell(
                            onTap: n.kids.isEmpty || searching ? () => _set(n, st != true) : () => setState(() => _open.contains(n.path) ? _open.remove(n.path) : _open.add(n.path)),
                            child: Padding(
                              padding: EdgeInsets.only(left: searching ? 4 : 4.0 + n.depth * 18, right: 12),
                              child: Row(children: [
                                Checkbox(tristate: true, value: st, onChanged: (_) => _set(n, st != true)),
                                Expanded(
                                  child: Text(searching ? n.path : n.name, maxLines: 1, overflow: TextOverflow.ellipsis,
                                      style: TextStyle(color: st == false ? tk.dim : tk.text)),
                                ),
                                Text('${n.total}', style: TextStyle(color: tk.dim, fontSize: 12)),
                                if (n.kids.isNotEmpty && !searching)
                                  Icon(_open.contains(n.path) ? Icons.expand_less : Icons.expand_more, color: tk.dim)
                                else
                                  const SizedBox(width: 24),
                              ]),
                            ),
                          );
                        },
                      ),
                    ),
                    SafeArea(
                      top: false,
                      child: Padding(
                        padding: const EdgeInsets.all(12),
                        child: SizedBox(
                          width: double.infinity,
                          child: FilledButton(
                            onPressed: () {
                              _save();
                              _changed = false;
                              Navigator.pop(context, true);
                            },
                            child: const Text('Show these'),
                          ),
                        ),
                      ),
                    ),
                  ]),
      ),
    );
  }
}
