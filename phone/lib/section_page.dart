import 'dart:async';

import 'package:flutter_staggered_grid_view/flutter_staggered_grid_view.dart';
import 'package:material_ui/material_ui.dart';

import 'cache.dart';
import 'connect.dart';
import 'downloads.dart';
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
    _debounce?.cancel();
    super.dispose();
  }

  void _changed() {
    if (mounted) setState(() {});
  }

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
    if (_scroll.position.extentAfter < 2000) _ctl.more();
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
              Text('Size of the pictures', style: TextStyle(color: tk.dim)),
              Slider(
                min: 70,
                max: 360,
                value: Prefs.I.tileWidth.clamp(70, 360),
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

  @override
  Widget build(BuildContext context) {
    super.build(context);
    final sel = Selection.I;
    final online = Pc.I.online;
    final title = widget.section == 'browse' && _ctl.folder.isNotEmpty && online ? _ctl.folder.split('\\').last : _titles[widget.section]!;
    return Scaffold(
      appBar: sel.active
          ? AppBar(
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
            )
          : AppBar(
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
                  IconButton(icon: const Icon(Icons.tune), tooltip: 'Show and order', onPressed: _filters),
                ],
              ],
            ),
      body: !online ? _offline() : _list(),
    );
  }

  Widget _offline() {
    final items = Cache.I.offlineItems();
    return Column(children: [
      _banner(),
      Expanded(
        child: items.isEmpty
            ? Center(child: Padding(padding: const EdgeInsets.all(32), child: Text('Nothing saved on this phone yet. Pictures you look at while connected are kept here (up to ${sizeText(Cache.I.capBytes)}).', textAlign: TextAlign.center, style: TextStyle(color: tk.dim))))
            : CustomScrollView(slivers: [
                SliverPadding(
                  padding: const EdgeInsets.all(3),
                  sliver: _grid(items),
                ),
              ]),
      ),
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
    final slivers = <Widget>[];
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
    if (c.tiles.isNotEmpty) {
      final w = MediaQuery.of(context).size.width;
      final cols = (w / (Prefs.I.tileWidth * 1.25)).round().clamp(2, 8);
      slivers.add(SliverPadding(
        padding: const EdgeInsets.fromLTRB(4, 4, 4, 8),
        sliver: SliverGrid.builder(
          gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(crossAxisCount: cols, mainAxisSpacing: 6, crossAxisSpacing: 6, childAspectRatio: 0.82),
          itemCount: c.tiles.length,
          itemBuilder: (_, i) => _FolderCard(tile: c.tiles[i], width: w / cols, onTap: () => _openFolder(c.tiles[i].path)),
        ),
      ));
    }
    slivers.add(SliverPadding(padding: const EdgeInsets.all(3), sliver: _grid(c.items)));
    slivers.add(SliverToBoxAdapter(
      child: Padding(
        padding: const EdgeInsets.all(20),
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
      child: CustomScrollView(controller: _scroll, physics: const AlwaysScrollableScrollPhysics(), slivers: slivers),
    );
  }

  Widget _grid(List<Item> items) {
    final w = MediaQuery.of(context).size.width;
    final cols = (w / Prefs.I.tileWidth).round().clamp(1, 12);
    final tilePx = w / cols * MediaQuery.of(context).devicePixelRatio;
    final tier = tierFor(tilePx);
    return SliverMasonryGrid.count(
      crossAxisCount: cols,
      mainAxisSpacing: 3,
      crossAxisSpacing: 3,
      childCount: items.length,
      itemBuilder: (_, i) => ItemTile(
        item: items[i],
        tier: tier,
        picked: Selection.I.has(items[i].id),
        onTap: () => _tap(items, i),
        onLongPress: () => _long(items, i),
      ),
    );
  }
}

class _FolderCard extends StatelessWidget {
  const _FolderCard({required this.tile, required this.width, required this.onTap});
  final Tile tile;
  final double width;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final px = width * MediaQuery.of(context).devicePixelRatio;
    final bits = [
      if (tile.images > 0) '${tile.images} images',
      if (tile.gifs > 0) '${tile.gifs} GIFs',
      if (tile.videos > 0) '${tile.videos} videos',
    ];
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(8),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Expanded(
          child: ClipRRect(
            borderRadius: BorderRadius.circular(8),
            child: SizedBox.expand(
              child: tile.cover >= 0
                  ? Image(image: GinkgoImage(tile.cover, tierFor(px)), fit: BoxFit.cover, gaplessPlayback: true, errorBuilder: (_, _, _) => Container(color: tk.field))
                  : Container(color: tk.field, child: Icon(Icons.folder, color: tk.dim, size: 40)),
            ),
          ),
        ),
        const SizedBox(height: 4),
        Text(tile.name, maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(fontWeight: FontWeight.w600, fontSize: 13)),
        Text(bits.isEmpty ? '${tile.sub} folders' : bits.join(' · '), maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(color: tk.dim, fontSize: 11)),
      ]),
    );
  }
}

/// A picture in the grid: its shape kept, a mark for GIFs and videos, the star for favourites, and a tick when selected.
class ItemTile extends StatelessWidget {
  const ItemTile({super.key, required this.item, required this.tier, required this.picked, required this.onTap, required this.onLongPress});
  final Item item;
  final Variant tier;
  final bool picked;
  final VoidCallback onTap, onLongPress;

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      onTap: onTap,
      onLongPress: onLongPress,
      child: AspectRatio(
        aspectRatio: item.aspect,
        child: Stack(fit: StackFit.expand, children: [
          ColoredBox(
            color: tk.surface,
            child: Image(
              image: GinkgoImage(item.id, tier),
              fit: BoxFit.cover,
              gaplessPlayback: true,
              frameBuilder: (_, child, frame, sync) => sync || frame != null ? child : const SizedBox.shrink(),
              errorBuilder: (_, _, _) => Center(child: Icon(Icons.image_not_supported_outlined, color: tk.dim)),
            ),
          ),
          if (item.isGif || item.isVideo)
            Positioned(
              right: 4,
              bottom: 4,
              child: Container(
                padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 1),
                decoration: BoxDecoration(color: Colors.black.withValues(alpha: 0.6), borderRadius: BorderRadius.circular(4)),
                child: Text(item.isGif ? 'GIF' : clock(Duration(seconds: item.duration.round())), style: const TextStyle(fontSize: 10, color: Colors.white)),
              ),
            ),
          if (item.fav) Positioned(right: 3, top: 3, child: Icon(Icons.star, size: 15, color: tk.star, shadows: const [Shadow(blurRadius: 4)])),
          if (picked) ...[
            Container(decoration: BoxDecoration(color: tk.accent.withValues(alpha: 0.28), border: Border.all(color: tk.accent, width: 3))),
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
    );
  }
}
