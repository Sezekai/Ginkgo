import 'dart:async';

import 'package:flutter_staggered_grid_view/flutter_staggered_grid_view.dart';
import 'package:flutter/rendering.dart';
import 'package:material_ui/material_ui.dart';

import 'cache.dart';
import 'connect.dart';
import 'downloads.dart';
import 'home_folders.dart';
import 'images.dart';
import 'lists.dart';
import 'main.dart';
import 'models.dart';
import 'ops.dart';
import 'pc.dart';
import 'prefs.dart';
import 'theme.dart';
import 'viewer.dart';

const _titles = {'home': 'Home', 'browse': 'Browse', 'favourites': 'Favourites'};

/// Home, Browse or Favourites: the PC's list in its order, as a grid of columns. Offline: what's saved on this phone.
class SectionPage extends StatefulWidget {
  const SectionPage({super.key, required this.section});
  final String section;
  @override
  State<SectionPage> createState() => SectionPageState();
}

class SectionPageState extends State<SectionPage> with AutomaticKeepAliveClientMixin {
  late final ListController _ctl;
  final _scroll = ScrollController();
  final _searchBox = TextEditingController();
  bool _searching = false;
  Timer? _debounce;
  bool _wasOnline = false;
  /// Browse: where you were in each folder, to come back to it.
  final Map<String, double> _offsets = {};

  @override
  bool get wantKeepAlive => true;

  @override
  void initState() {
    super.initState();
    final saved = Prefs.I.get<Map>('q.${widget.section}', const {}).cast<String, dynamic>();
    _ctl = ListController(ListQuery(
      section: widget.section,
      sort: saved['sort'] as String? ?? '',
      reverse: saved['rev'] as bool?,
      levels: saved['levels'] as String? ?? 'gnv',
      types: saved['types'] as String? ?? 'igv',
    ));
    _ctl.addListener(_changed);
    Pc.I.addListener(_pcChanged);
    Pc.I.version.addListener(_versionChanged);
    Selection.I.addListener(_changed);
    Cache.I.addListener(_changed);
    Prefs.I.addListener(_changed);
    pinchingNow.addListener(_changed);
    _scroll.addListener(_onScroll);
    _wasOnline = Pc.I.online;
    if (Pc.I.online) _ctl.reload();
  }

  @override
  void dispose() {
    _ctl.removeListener(_changed);
    Pc.I.removeListener(_pcChanged);
    Pc.I.version.removeListener(_versionChanged);
    Selection.I.removeListener(_changed);
    Cache.I.removeListener(_changed);
    Prefs.I.removeListener(_changed);
    pinchingNow.removeListener(_changed);
    _debounce?.cancel();
    super.dispose();
  }

  void _changed() {
    if (!mounted) return;
    // bigger or smaller pictures: stay at about the same place in the list
    final w = Prefs.I.tileWidth;
    if (_lastTileW != null && (w - _lastTileW!).abs() > 0.5 && _scroll.hasClients) {
      final ratio = w / _lastTileW!;
      final off = _scroll.offset;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (_scroll.hasClients) _scroll.jumpTo((off * ratio).clamp(0.0, _scroll.position.maxScrollExtent));
      });
    }
    _lastTileW = w;
    setState(() {});
  }

  double? _lastTileW;

  void _pcChanged() {
    if (Pc.I.online && !_wasOnline) {
      _ctl.reload();
    }
    _wasOnline = Pc.I.online;
    _changed();
  }

  /// Files changed on the PC: shown as a bar to tap, so the grid doesn't move under your finger.
  bool _stale = false;
  void _versionChanged() {
    if (!_ctl.loaded || Pc.I.version.value == _ctl.version) return;
    setState(() => _stale = true);
  }

  void _onScroll() {
    if (_scroll.position.extentAfter < 4000) _ctl.more();
    _prefetchMore();
  }

  void _saveQuery() {
    final q = _ctl.query;
    Prefs.I.put('q.${widget.section}', {'sort': q.sort, if (q.reverse != null) 'rev': q.reverse, 'levels': q.levels, 'types': q.types});
  }

  Future<void> refresh() async {
    _stale = false;
    await _ctl.reload();
  }

  void toTop() {
    if (_scroll.hasClients) _scroll.animateTo(0, duration: const Duration(milliseconds: 300), curve: Curves.easeOut);
  }

  /// Android's back: out of search, then up a folder in Browse.
  bool handleBack() {
    if (_searching) {
      _closeSearch();
      return true;
    }
    if (widget.section == 'browse' && _ctl.folder.isNotEmpty && Pc.I.online) {
      _openFolder(_ctl.parent, back: true);
      return true;
    }
    return false;
  }

  void _openFolder(String path, {bool back = false}) {
    if (_scroll.hasClients) _offsets[_ctl.folder] = _scroll.offset;
    final from = _ctl.folder;
    _ctl.reload(q: _ctl.query.copyWith(folder: path, search: '', sort: '', clearReverse: true)).then((_) {
      if (!mounted || !_scroll.hasClients) return;
      final to = back ? (_offsets[path] ?? 0.0) : 0.0;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (_scroll.hasClients) _scroll.jumpTo(to.clamp(0.0, _scroll.position.maxScrollExtent));
      });
      if (!back) _offsets.remove(from == path ? '' : path);
    });
    _searchBox.clear();
    _searching = false;
  }

  void _closeSearch() {
    _searchBox.clear();
    setState(() => _searching = false);
    if (_ctl.query.search.isNotEmpty) _ctl.reload(q: _ctl.query.copyWith(search: ''));
  }

  void _onSearch(String v) {
    _debounce?.cancel();
    _debounce = Timer(const Duration(milliseconds: 450), () => _ctl.reload(q: _ctl.query.copyWith(search: v.trim())));
  }

  // ---- opening and picking ----

  void _tap(List<Item> list, int i) {
    final it = list[i];
    if (Selection.I.active) {
      Selection.I.toggle(it);
      return;
    }
    _open(list, i);
  }

  void _long(List<Item> list, int i) {
    final it = list[i];
    if (Selection.I.active && Selection.I.anchor != null && !Selection.I.has(it.id)) {
      Selection.I.range(list, it); // a long-press while picking picks the run from the last one
    } else {
      Selection.I.toggle(it);
    }
  }

  Future<void> _open(List<Item> list, int i) async {
    final online = Pc.I.online;
    await Navigator.push(context, MaterialPageRoute(builder: (_) => ViewerPage(controller: online ? _ctl : null, items: online ? null : list, index: i)));
    if (_ctl.version >= 0 && Pc.I.version.value != _ctl.version && Pc.I.online) {
      // something was changed from the viewer: read the list again, staying where you were
      final off = _scroll.hasClients ? _scroll.offset : 0.0;
      await refresh();
      if (_scroll.hasClients) _scroll.jumpTo(off.clamp(0.0, _scroll.position.maxScrollExtent));
    }
  }

  Future<void> _ops() async {
    final ids = Selection.I.picked.keys.toList();
    final r = await showFileOps(context, ids);
    if (r == null) return;
    Selection.I.remove(r.gone);
    final off = _scroll.hasClients ? _scroll.offset : 0.0;
    await refresh();
    if (_scroll.hasClients) _scroll.jumpTo(off.clamp(0.0, _scroll.position.maxScrollExtent));
  }

  Future<void> _favourite(bool on) async {
    final ids = Selection.I.picked.keys.toList();
    try {
      await Pc.I.postJson('/api/fav', {'ids': ids, 'on': on});
      for (final it in Selection.I.picked.values) {
        it.fav = on;
      }
      for (final it in _ctl.items) {
        if (ids.contains(it.id)) it.fav = on;
      }
      if (mounted) toast(context, on ? 'Added to Favourites on the PC.' : 'Removed from Favourites (the copies are in the PC\'s Recycle Bin).');
      _ctl.changed();
    } catch (e) {
      if (mounted) toast(context, '$e');
    }
  }

  void _download() {
    Downloads.I.add(Selection.I.picked.values.toList());
    toast(context, 'Downloading ${Selection.I.picked.length} file${Selection.I.picked.length == 1 ? '' : 's'} to Download/Ginkgo (progress in More).');
  }

  // ---- the switches ----

  Future<void> _filters() async {
    await showModalBottomSheet<void>(
      context: context,
      showDragHandle: true,
      isScrollControlled: true,
      builder: (ctx) => StatefulBuilder(builder: (ctx, set) {
        final q = _ctl.query;
        void apply(ListQuery nq) {
          _ctl.reload(q: nq);
          _saveQuery();
          set(() {});
        }

        Widget chip(String label, bool on, VoidCallback tap) => FilterChip(label: Text(label), selected: on, onSelected: (_) => tap());
        String flip(String s, String c) => s.contains(c) ? s.replaceAll(c, '') : s + c;
        final defaultSort = widget.section == 'browse' && q.folder.isNotEmpty ? 'Name' : 'FirstSeen';
        final sort = q.sort.isEmpty ? defaultSort : q.sort;
        return SafeArea(
          child: Padding(
            padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
            child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text('Show', style: TextStyle(color: tk.dim)),
              Wrap(spacing: 8, children: [
                chip('General', q.levels.contains('g'), () => apply(q.copyWith(levels: flip(q.levels, 'g')))),
                chip('NSFW', q.levels.contains('n'), () => apply(q.copyWith(levels: flip(q.levels, 'n')))),
                chip('Very', q.levels.contains('v'), () => apply(q.copyWith(levels: flip(q.levels, 'v')))),
              ]),
              Wrap(spacing: 8, children: [
                chip('Images', q.types.contains('i'), () => apply(q.copyWith(types: flip(q.types, 'i')))),
                chip('GIFs', q.types.contains('g'), () => apply(q.copyWith(types: flip(q.types, 'g')))),
                chip('Videos', q.types.contains('v'), () => apply(q.copyWith(types: flip(q.types, 'v')))),
              ]),
              const SizedBox(height: 12),
              Text('Order', style: TextStyle(color: tk.dim)),
              Row(children: [
                Expanded(
                  child: DropdownButton<String>(
                    isExpanded: true,
                    value: sort,
                    items: [for (final e in sorts.entries) DropdownMenuItem(value: e.key, child: Text(e.value))],
                    onChanged: (v) => apply(q.copyWith(sort: v)),
                  ),
                ),
                IconButton(
                  tooltip: 'Reverse',
                  isSelected: q.reverse == true,
                  icon: const Icon(Icons.swap_vert),
                  onPressed: () => apply(q.copyWith(reverse: !(q.reverse ?? false))),
                ),
                if (sort == 'Random')
                  IconButton(tooltip: 'Shuffle again', icon: const Icon(Icons.shuffle), onPressed: () => apply(q.copyWith(seed: q.seed + 1))),
              ]),
              const SizedBox(height: 12),
              Text('Layout', style: TextStyle(color: tk.dim)),
              const SizedBox(height: 6),
              SegmentedButton<String>(
                segments: const [
                  ButtonSegment(value: 'masonry', label: Text('Masonry'), icon: Icon(Icons.view_quilt_outlined)),
                  ButtonSegment(value: 'grid', label: Text('Grid'), icon: Icon(Icons.grid_view)),
                  ButtonSegment(value: 'rows', label: Text('Equal rows'), icon: Icon(Icons.view_stream_outlined)),
                ],
                selected: {Prefs.I.layout},
                showSelectedIcon: false,
                onSelectionChanged: (v) {
                  Prefs.I.layout = v.first;
                  set(() {});
                },
              ),
              const SizedBox(height: 12),
              Text('Size of the pictures (or pinch the grid)', style: TextStyle(color: tk.dim)),
              Slider(
                min: 60,
                max: 420,
                value: Prefs.I.tileWidth.clamp(60, 420),
                onChanged: (v) {
                  Prefs.I.tileWidth = v;
                  set(() {});
                  setState(() {});
                },
              ),
            ]),
          ),
        );
      }),
    );
  }

  // ---- drawing ----

  /// The bar at the top: it slides away as you scroll down and comes back as you scroll up.
  Widget _appBar() {
    final sel = Selection.I;
    final online = Pc.I.online;
    final title = widget.section == 'browse' && _ctl.folder.isNotEmpty && online ? _ctl.folder.split('\\').last : _titles[widget.section]!;
    final hide = Prefs.I.hideBars;
    if (sel.active) {
      return SliverAppBar(
        pinned: !hide,
        floating: hide,
        snap: hide,
        leading: IconButton(icon: const Icon(Icons.close), onPressed: sel.clear),
        title: Text('${sel.picked.length} selected'),
        actions: [
          IconButton(
            tooltip: 'Select everything shown',
            icon: const Icon(Icons.select_all),
            onPressed: () => sel.addAll(online ? _ctl.items : Cache.I.offlineItems()),
          ),
          if (online) ...[
            IconButton(tooltip: 'Download to this phone', icon: const Icon(Icons.download_outlined), onPressed: _download),
            PopupMenuButton<String>(
              onSelected: (v) {
                if (v == 'favOn') _favourite(true);
                if (v == 'favOff') _favourite(false);
              },
              itemBuilder: (_) => const [
                PopupMenuItem(value: 'favOn', child: Text('Add to Favourites')),
                PopupMenuItem(value: 'favOff', child: Text('Remove from Favourites')),
              ],
              icon: const Icon(Icons.star_outline),
            ),
            IconButton(tooltip: 'File commands', icon: const Icon(Icons.more_vert), onPressed: _ops),
          ],
        ],
      );
    }
    return SliverAppBar(
      pinned: !hide,
      floating: hide,
      snap: hide,
      leading: widget.section == 'browse' && _ctl.folder.isNotEmpty && online
          ? IconButton(icon: const Icon(Icons.arrow_upward), tooltip: 'Up a folder', onPressed: () => _openFolder(_ctl.parent, back: true))
          : Padding(padding: const EdgeInsets.all(12), child: Image.asset('assets/ginkgo.png')),
      title: _searching
          ? TextField(
              controller: _searchBox,
              autofocus: true,
              decoration: InputDecoration(hintText: widget.section == 'browse' ? 'Search this folder' : 'Search file and folder names'),
              onChanged: _onSearch,
            )
          : Text(title),
      actions: [
        if (online) ...[
          IconButton(icon: Icon(_searching ? Icons.close : Icons.search), onPressed: _searching ? _closeSearch : () => setState(() => _searching = true)),
          if (widget.section == 'home' && !_searching)
            IconButton(icon: const Icon(Icons.folder_copy_outlined), tooltip: 'Folders in Home', onPressed: _homeFolders),
          IconButton(icon: const Icon(Icons.tune), tooltip: 'Show and order', onPressed: _filters),
        ],
      ],
    );
  }

  Future<void> _homeFolders() async {
    final changed = await Navigator.push<bool>(context, MaterialPageRoute(builder: (_) => const HomeFolders()));
    if (changed == true || Prefs.I.homeOff != null) await refresh();
  }

  @override
  Widget build(BuildContext context) {
    super.build(context);
    final online = Pc.I.online;
    // the bars hide as you scroll down and come back as you scroll up
    return NotificationListener<UserScrollNotification>(
      onNotification: (n) {
        if (!Prefs.I.hideBars || n.metrics.axis != Axis.vertical) return false;
        if (n.direction == ScrollDirection.reverse) barsShown.value = false;
        if (n.direction == ScrollDirection.forward) barsShown.value = true;
        return false;
      },
      child: Scaffold(body: Pinch(child: !online ? _offline() : _list())),
    );
  }

  Widget _offline() {
    final items = Cache.I.offlineItems();
    return CustomScrollView(scrollCacheExtent: const ScrollCacheExtent.pixels(2500), slivers: [
      _appBar(),
      SliverToBoxAdapter(child: _banner()),
      if (items.isEmpty)
        SliverToBoxAdapter(
          child: Padding(
            padding: const EdgeInsets.all(32),
            child: Text('Nothing saved on this phone yet. Pictures you look at while connected are kept here (up to ${sizeText(Cache.I.capBytes)}).',
                textAlign: TextAlign.center, style: TextStyle(color: tk.dim)),
          ),
        )
      else
        SliverPadding(padding: EdgeInsets.all(Prefs.I.tileGap), sliver: _grid(items)),
    ]);
  }

  Widget _banner() {
    final state = Pc.I.state;
    final text = state == PcState.connecting
        ? 'Looking for ${Pc.I.pcName}…'
        : Pc.I.lastError ?? 'Not connected to ${Pc.I.pcName}. Showing what\'s saved on this phone.';
    return Material(
      color: tk.field,
      child: InkWell(
        onTap: () => Pc.I.check(),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
          child: Row(children: [
            if (state == PcState.connecting)
              const SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2))
            else
              Icon(Icons.wifi_off, size: 18, color: tk.dim),
            const SizedBox(width: 10),
            Expanded(child: Text(text, style: const TextStyle(fontSize: 13))),
            if (Pc.I.lastError != null)
              TextButton(onPressed: () => Navigator.push(context, MaterialPageRoute(builder: (_) => const ConnectPage())), child: const Text('Pair'))
            else
              Text('Try again', style: TextStyle(color: tk.accentSoft, fontSize: 13)),
          ]),
        ),
      ),
    );
  }

  Widget _list() {
    final c = _ctl;
    final slivers = <Widget>[_appBar()];
    if (_stale) {
      slivers.add(SliverToBoxAdapter(
        child: Material(
          color: tk.accent.withValues(alpha: 0.25),
          child: InkWell(
            onTap: refresh,
            child: const Padding(padding: EdgeInsets.all(10), child: Row(children: [Icon(Icons.refresh, size: 18), SizedBox(width: 8), Text('Files changed on the PC. Tap to show them.')])),
          ),
        ),
      ));
    }
    if (widget.section == 'browse' && c.folder.isNotEmpty) {
      final parts = c.folder.split('\\');
      slivers.add(SliverToBoxAdapter(
        child: SingleChildScrollView(
          scrollDirection: Axis.horizontal,
          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
          child: Row(children: [
            TextButton(onPressed: () => _openFolder('', back: true), child: const Text('All folders')),
            for (var k = 0; k < parts.length; k++) ...[
              Icon(Icons.chevron_right, size: 16, color: tk.dim),
              TextButton(
                onPressed: k == parts.length - 1 ? null : () => _openFolder(parts.take(k + 1).join('\\'), back: true),
                child: Text(parts[k], style: TextStyle(fontWeight: k == parts.length - 1 ? FontWeight.w600 : FontWeight.normal)),
              ),
            ],
          ]),
        ),
      ));
    }
    if (c.tiles.isNotEmpty) slivers.add(_folders(c.tiles));
    slivers.add(SliverPadding(padding: EdgeInsets.all(Prefs.I.tileGap), sliver: _grid(c.items)));
    slivers.add(SliverToBoxAdapter(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(20, 20, 20, 90),
        child: Center(
          child: c.error != null
              ? Column(children: [Text(c.error!, textAlign: TextAlign.center), TextButton(onPressed: refresh, child: const Text('Try again'))])
              : c.loading || !c.loaded
                  ? const CircularProgressIndicator()
                  : Text(
                      c.total == 0 && c.tiles.isEmpty ? 'Nothing to show here with these switches.' : '${c.total} file${c.total == 1 ? '' : 's'}${c.tiles.isEmpty ? '' : ' · ${c.tiles.length} folders'}',
                      style: TextStyle(color: tk.dim, fontSize: 12)),
        ),
      ),
    ));
    return RefreshIndicator(
      onRefresh: refresh,
      edgeOffset: 80,
      child: CustomScrollView(
        controller: _scroll,
        // pictures a couple of screens above and below are loaded too, so they're there when you get to them
        scrollCacheExtent: const ScrollCacheExtent.pixels(2500),
        physics: pinchingNow.value ? const NeverScrollableScrollPhysics() : const AlwaysScrollableScrollPhysics(),
        slivers: slivers,
      ),
    );
  }

  /// Browse's folders, as covers in the shape chosen in Appearance.
  Widget _folders(List<Tile> tiles) {
    final w = MediaQuery.of(context).size.width;
    final shape = Prefs.I.folderShape;
    final cols = (w / (Prefs.I.tileWidth * 1.15)).round().clamp(2, 8);
    final cellW = w / cols;
    const caption = 40.0;
    double aspectOf(Tile t) => switch (shape) {
          'square' => 1.0,
          'wide' => 4 / 3,
          'own' => t.cw > 0 && t.ch > 0 ? (t.cw / t.ch).clamp(0.5, 2.0) : 0.75,
          _ => 0.7, // as on the PC
        };
    Widget card(Tile t) => _FolderCard(tile: t, width: cellW, aspect: aspectOf(t), onTap: () => _openFolder(t.path));
    if (shape == 'own') {
      return SliverPadding(
        padding: const EdgeInsets.fromLTRB(6, 4, 6, 10),
        sliver: SliverMasonryGrid.count(crossAxisCount: cols, mainAxisSpacing: 8, crossAxisSpacing: 8, childCount: tiles.length, itemBuilder: (_, i) => card(tiles[i])),
      );
    }
    final a = aspectOf(tiles.first);
    return SliverPadding(
      padding: const EdgeInsets.fromLTRB(6, 4, 6, 10),
      sliver: SliverGrid.builder(
        gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
          crossAxisCount: cols, mainAxisSpacing: 8, crossAxisSpacing: 8,
          childAspectRatio: (cellW - 8) / ((cellW - 8) / a + caption),
        ),
        itemCount: tiles.length,
        itemBuilder: (_, i) => card(tiles[i]),
      ),
    );
  }

  /// The files: masonry (columns, each its own shape), grid (squares) or equal rows (as on the PC).
  Widget _grid(List<Item> items) {
    final mq = MediaQuery.of(context);
    final w = mq.size.width - Prefs.I.tileGap * 2;
    final gap = Prefs.I.tileGap;
    final dpr = mq.devicePixelRatio;
    _prefetch(items);
    Widget tile(int i, double widthPx, {double? aspect}) => ItemTile(
          item: items[i],
          widthPx: widthPx,
          aspect: aspect,
          showStar: Prefs.I.stars && widget.section != 'favourites',
          picked: Selection.I.has(items[i].id),
          onTap: () => _tap(items, i),
          onLongPress: () => _long(items, i),
        );
    switch (Prefs.I.layout) {
      case 'grid':
        final cols = (w / Prefs.I.tileWidth).round().clamp(1, 14);
        final cell = (w - gap * (cols - 1)) / cols;
        return SliverGrid.builder(
          gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(crossAxisCount: cols, mainAxisSpacing: gap, crossAxisSpacing: gap),
          itemCount: items.length,
          itemBuilder: (_, i) => tile(i, cell * dpr, aspect: 1),
        );
      case 'rows':
        final rows = _rowsFor(items, w, gap);
        return SliverList.builder(
          itemCount: rows.length,
          itemBuilder: (_, r) {
            final row = rows[r];
            return Padding(
              padding: EdgeInsets.only(bottom: gap),
              child: SizedBox(
                height: row.height,
                child: Row(children: [
                  for (var k = 0; k < row.count; k++) ...[
                    if (k > 0) SizedBox(width: gap),
                    SizedBox(
                      width: items[row.first + k].aspect * row.height,
                      child: tile(row.first + k, items[row.first + k].aspect * row.height * dpr, aspect: items[row.first + k].aspect),
                    ),
                  ],
                ]),
              ),
            );
          },
        );
      default:
        final cols = (w / Prefs.I.tileWidth).round().clamp(1, 14);
        final cell = (w - gap * (cols - 1)) / cols;
        return SliverMasonryGrid.count(
          crossAxisCount: cols,
          mainAxisSpacing: gap,
          crossAxisSpacing: gap,
          childCount: items.length,
          itemBuilder: (_, i) => tile(i, cell * dpr),
        );
    }
  }

  // ---- equal rows: pictures side by side at one height, each row filling the width ----
  List<({int first, int count, double height})>? _rowCache;
  (int, double, double, double)? _rowKey;

  List<({int first, int count, double height})> _rowsFor(List<Item> items, double width, double gap) {
    final target = Prefs.I.tileWidth * 1.1;
    final key = (items.length, width, target, gap);
    if (_rowCache != null && _rowKey == key && identical(_rowItems, items)) return _rowCache!;
    final rows = <({int first, int count, double height})>[];
    var start = 0;
    var sum = 0.0;
    for (var i = 0; i < items.length; i++) {
      sum += items[i].aspect;
      final n = i - start + 1;
      final h = (width - gap * (n - 1)) / sum;
      if (h <= target) {
        rows.add((first: start, count: n, height: h));
        start = i + 1;
        sum = 0;
      }
    }
    if (start < items.length) {
      // the last, unfilled row keeps the usual height
      final n = items.length - start;
      final s = items.sublist(start).fold(0.0, (a, b) => a + b.aspect);
      rows.add((first: start, count: n, height: ((width - gap * (n - 1)) / s).clamp(0, target).toDouble()));
    }
    _rowCache = rows;
    _rowKey = key;
    _rowItems = items;
    return rows;
  }

  List<Item>? _rowItems;

  // ---- loading ahead: thumbnails a little past what's on screen are fetched into the phone's cache ----
  int _prefetchedTo = 0;
  List<Item>? _prefetchList;
  bool _prefetching = false;

  void _prefetch(List<Item> items) {
    if (!Pc.I.online || items.isEmpty) return;
    if (!identical(_prefetchList, items)) {
      _prefetchList = items;
      _prefetchedTo = 0;
    }
    WidgetsBinding.instance.addPostFrameCallback((_) => _prefetchMore());
  }

  Future<void> _prefetchMore() async {
    final items = _prefetchList;
    if (_prefetching || items == null || !mounted || !Pc.I.online) return;
    // how far down the list the screen is, roughly, and the next 120 after it
    final frac = _scroll.hasClients && _scroll.position.maxScrollExtent > 0 ? (_scroll.offset / _scroll.position.maxScrollExtent).clamp(0.0, 1.0) : 0.0;
    final at = (frac * items.length).round();
    final until = (at + 120).clamp(0, items.length);
    if (_prefetchedTo >= until) return;
    _prefetching = true;
    try {
      final w = MediaQuery.of(context).size.width / ((MediaQuery.of(context).size.width / Prefs.I.tileWidth).round().clamp(1, 14)) * MediaQuery.of(context).devicePixelRatio;
      final tier = tierFor(w);
      var i = _prefetchedTo < at ? at : _prefetchedTo;
      while (i < until && mounted && identical(items, _prefetchList)) {
        final batch = <Future<void>>[];
        for (var k = 0; k < 4 && i < until; k++, i++) {
          batch.add(loadBytes(items[i].id, tier).then((_) {}, onError: (_) {}));
        }
        await Future.wait(batch);
        _prefetchedTo = i;
      }
    } finally {
      _prefetching = false;
    }
  }
}

/// Pinching the grid makes the pictures bigger or smaller (two fingers apart or together).
class Pinch extends StatefulWidget {
  const Pinch({super.key, required this.child});
  final Widget child;
  @override
  State<Pinch> createState() => _PinchState();
}

/// Two fingers on the grid: it doesn't scroll while they're there.
final pinchingNow = ValueNotifier<bool>(false);

class _PinchState extends State<Pinch> {
  final Map<int, Offset> _at = {};
  double? _startDist, _startWidth;

  double get _dist {
    final p = _at.values.toList();
    return (p[0] - p[1]).distance;
  }

  @override
  Widget build(BuildContext context) {
    return Listener(
      onPointerDown: (e) {
        _at[e.pointer] = e.position;
        if (_at.length == 2) {
          _startDist = _dist;
          _startWidth = Prefs.I.tileWidth;
          pinchingNow.value = true;
        }
      },
      onPointerMove: (e) {
        if (!_at.containsKey(e.pointer)) return;
        _at[e.pointer] = e.position;
        if (_at.length == 2 && _startDist != null && _startDist! > 20) {
          final w = (_startWidth! * _dist / _startDist!).clamp(60.0, 420.0);
          if ((w - Prefs.I.tileWidth).abs() > 4) Prefs.I.tileWidth = w;
        }
      },
      onPointerUp: (e) => _end(e.pointer),
      onPointerCancel: (e) => _end(e.pointer),
      child: widget.child,
    );
  }

  void _end(int p) {
    _at.remove(p);
    if (_at.length < 2 && pinchingNow.value) {
      _startDist = null;
      pinchingNow.value = false;
    }
  }
}

class _FolderCard extends StatelessWidget {
  const _FolderCard({required this.tile, required this.width, required this.aspect, required this.onTap});
  final Tile tile;
  final double width, aspect;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final px = width * MediaQuery.of(context).devicePixelRatio;
    final bits = [
      if (tile.images > 0) '${tile.images} images',
      if (tile.gifs > 0) '${tile.gifs} GIFs',
      if (tile.videos > 0) '${tile.videos} videos',
    ];
    final r = BorderRadius.circular(Prefs.I.tileRadius.clamp(4, 24).toDouble());
    return InkWell(
      onTap: onTap,
      borderRadius: r,
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisSize: MainAxisSize.min, children: [
        AspectRatio(
          aspectRatio: aspect,
          child: ClipRRect(
            borderRadius: r,
            child: tile.cover >= 0
                ? Image(image: ResizeImage(GinkgoImage(tile.cover, tierFor(px)), width: px.round(), policy: ResizeImagePolicy.fit), fit: BoxFit.cover, gaplessPlayback: true, errorBuilder: (_, _, _) => Container(color: tk.field))
                : Container(color: tk.field, child: Icon(Icons.folder, color: tk.dim, size: 40)),
          ),
        ),
        const SizedBox(height: 4),
        Text(tile.name, maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(fontWeight: FontWeight.w600, fontSize: 13)),
        Text(bits.isEmpty ? '${tile.sub} folders' : bits.join(' · '), maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(color: tk.dim, fontSize: 11)),
      ]),
    );
  }
}

/// A picture in the grid: its shape kept (or a square), a mark for GIFs and videos, the star for favourites, and a tick when
/// selected. GIFs play. The picture is decoded at the tile's size, so it's quick and light.
class ItemTile extends StatelessWidget {
  const ItemTile({super.key, required this.item, required this.widthPx, required this.picked, required this.onTap, required this.onLongPress, this.aspect, this.showStar = true});
  final Item item;
  final double widthPx;
  final double? aspect;
  final bool picked, showStar;
  final VoidCallback onTap, onLongPress;

  @override
  Widget build(BuildContext context) {
    final tier = tierFor(widthPx);
    final px = widthPx.round().clamp(32, 2048);
    final still = ResizeImage(GinkgoImage(item.id, tier), width: px, policy: ResizeImagePolicy.fit);
    final playGif = item.isGif && Prefs.I.gifsPlay && Pc.I.online && item.size <= 12 * 1024 * 1024;
    Widget pic = Image(
      image: still,
      fit: BoxFit.cover,
      gaplessPlayback: true,
      frameBuilder: (_, child, frame, sync) => sync || frame != null ? child : const SizedBox.shrink(),
      errorBuilder: (_, _, _) => Center(child: Icon(Icons.image_not_supported_outlined, color: tk.dim)),
    );
    if (playGif) {
      // the GIF itself, played at the tile's size; the still thumbnail shows until it's ready
      final still0 = pic;
      pic = Image(
        image: ResizeImage(GinkgoImage(item.id, Variant.orig), width: px, policy: ResizeImagePolicy.fit),
        fit: BoxFit.cover,
        gaplessPlayback: true,
        frameBuilder: (_, child, frame, sync) => sync || frame != null ? child : still0,
        errorBuilder: (_, _, _) => still0,
      );
    }
    final radius = BorderRadius.circular(Prefs.I.tileRadius);
    return GestureDetector(
      onTap: onTap,
      onLongPress: onLongPress,
      child: AspectRatio(
        aspectRatio: aspect ?? item.aspect,
        child: ClipRRect(
          borderRadius: radius,
          child: Stack(fit: StackFit.expand, children: [
            ColoredBox(color: tk.surface, child: pic),
            if (Prefs.I.badges && (item.isGif || item.isVideo))
              Positioned(
                right: 4,
                bottom: 4,
                child: Container(
                  padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 1),
                  decoration: BoxDecoration(color: Colors.black.withValues(alpha: 0.6), borderRadius: BorderRadius.circular(4)),
                  child: Text(item.isGif ? 'GIF' : clock(Duration(seconds: item.duration.round())), style: const TextStyle(fontSize: 10, color: Colors.white)),
                ),
              ),
            if (item.fav && showStar) Positioned(right: 3, top: 3, child: Icon(Icons.star, size: 15, color: tk.star, shadows: const [Shadow(blurRadius: 4)])),
            if (picked) ...[
              Container(decoration: BoxDecoration(color: tk.accent.withValues(alpha: 0.28), border: Border.all(color: tk.accent, width: 3), borderRadius: radius)),
              Positioned(
                left: 5,
                top: 5,
                child: Container(
                  decoration: BoxDecoration(color: tk.accent, shape: BoxShape.circle),
                  padding: const EdgeInsets.all(2),
                  child: const Icon(Icons.check, size: 15, color: Colors.white),
                ),
              ),
            ],
          ]),
        ),
      ),
    );
  }
}
