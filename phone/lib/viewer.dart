import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:video_player/video_player.dart';

import 'cache.dart';
import 'downloads.dart';
import 'images.dart';
import 'lists.dart';
import 'main.dart';
import 'models.dart';
import 'ops.dart';
import 'pc.dart';
import 'prefs.dart';
import 'theme.dart';

/// One file at a time, swiping sideways through the list. Pictures: tap shows the buttons, pinch or double-tap zooms (sharper as
/// you zoom in). Videos: tap shows the player's controls, press and hold shows the buttons, double-tap a side skips. Swipe up for
/// the file's details, down to put them away; swipe down on the picture to go back to the grid.
class ViewerPage extends StatefulWidget {
  const ViewerPage({super.key, this.controller, this.items, required this.index});
  final ListController? controller;
  final List<Item>? items;
  final int index;
  @override
  State<ViewerPage> createState() => _ViewerPageState();
}

class _ViewerPageState extends State<ViewerPage> {
  late final PageController _pages;
  late int _index;
  bool _chrome = false;
  bool _zoomed = false;
  bool _info = false;
  Map<String, dynamic>? _infoData;
  Timer? _slide;
  bool get _sliding => _slide != null;

  // a swipe up or down (the picture follows the finger on the way down)
  Offset? _down;
  int _pointers = 0;
  double _drag = 0;
  DateTime _downAt = DateTime.now();

  List<Item> get _items => widget.controller?.items ?? widget.items ?? const [];
  int get _total => widget.controller?.total ?? _items.length;
  Item? get _item => _index >= 0 && _index < _items.length ? _items[_index] : null;

  @override
  void initState() {
    super.initState();
    _index = widget.index;
    _pages = PageController(initialPage: _index);
    widget.controller?.addListener(_changed);
    Selection.I.addListener(_changed);
    Downloads.I.addListener(_changed);
    SystemChrome.setEnabledSystemUIMode(SystemUiMode.immersiveSticky);
    WidgetsBinding.instance.addPostFrameCallback((_) => _seen());
  }

  @override
  void dispose() {
    _slide?.cancel();
    widget.controller?.removeListener(_changed);
    Selection.I.removeListener(_changed);
    Downloads.I.removeListener(_changed);
    SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge);
    super.dispose();
  }

  void _changed() {
    if (mounted) setState(() {});
  }

  void _seen() {
    final it = _item;
    if (it != null) Cache.I.remember(it);
    if (widget.controller != null && _index >= _items.length - 20) widget.controller!.more();
    if (_info) _loadInfo();
    _preload();
  }

  /// The pictures either side are loaded (and decoded) while this one is looked at, so swiping shows them at once.
  void _preload() {
    if (!mounted) return;
    for (final d in const [1, -1, 2]) {
      final i = _index + d;
      if (i < 0 || i >= _items.length) continue;
      final x = _items[i];
      if (x.isVideo) {
        precacheImage(GinkgoImage(x.id, Variant.f), context, onError: (_, _) {});
        continue;
      }
      if (x.isGif && d.abs() > 1) continue;
      final v = Pc.I.online ? (x.isGif ? Variant.orig : (Prefs.I.picMax == 0 ? Variant.orig : Variant.pic)) : (bestCached(x.id) ?? Variant.f);
      precacheImage(GinkgoImage(x.id, v, fallback: Variant.l), context, onError: (_, _) {});
    }
  }

  void _setChrome(bool on) => setState(() => _chrome = on);

  // ---- swipes up and down ----

  void _pointerDown(PointerDownEvent e) {
    _pointers++;
    if (_pointers == 1) {
      _down = e.position;
      _downAt = DateTime.now();
    } else {
      _down = null;
      if (_drag != 0) setState(() => _drag = 0);
    }
  }

  void _pointerMove(PointerMoveEvent e) {
    final d = _down;
    if (d == null || _zoomed || _info) return;
    final dy = e.position.dy - d.dy, dx = e.position.dx - d.dx;
    if (dy > 20 && dy.abs() > dx.abs() * 1.5) setState(() => _drag = dy - 20);
  }

  void _pointerUp(PointerEvent e) {
    _pointers = (_pointers - 1).clamp(0, 10);
    final d = _down;
    _down = null;
    if (d == null) return;
    final dy = e.position.dy - d.dy, dx = e.position.dx - d.dx;
    final ms = DateTime.now().difference(_downAt).inMilliseconds.clamp(1, 100000);
    final fast = dy.abs() / ms > 0.5;
    final vertical = dy.abs() > dx.abs() * 1.5 && (dy.abs() > 110 || (fast && dy.abs() > 40));
    if (_drag != 0 && !(vertical && dy > 0 && !_info && !_zoomed)) setState(() => _drag = 0);
    if (!vertical) return;
    if (dy < 0) {
      if (!_zoomed && !_info) _openInfo();
    } else if (_info) {
      setState(() => _info = false);
    } else if (!_zoomed) {
      Navigator.pop(context);
    }
  }

  Future<void> _openInfo() async {
    setState(() {
      _info = true;
      _chrome = false;
    });
    await _loadInfo();
  }

  Future<void> _loadInfo() async {
    final it = _item;
    if (it == null) return;
    setState(() => _infoData = it.m);
    if (Pc.I.online) {
      try {
        final m = await Pc.I.getJson('/api/info/${it.id}');
        if (mounted && _item?.id == it.id) setState(() => _infoData = m);
      } catch (_) {}
    }
  }

  // ---- slideshow ----

  void _toggleSlides() {
    if (_sliding) {
      _slide?.cancel();
      setState(() => _slide = null);
      return;
    }
    setState(() {
      _chrome = false;
      _slide = Timer.periodic(Duration(milliseconds: (Prefs.I.slideSeconds * 1000).round()), (_) {
        if (_item?.isVideo == true) return; // a video moves on when it ends
        _next();
      });
    });
  }

  void _next() {
    if (_index + 1 < _total) {
      _pages.nextPage(duration: const Duration(milliseconds: 350), curve: Curves.easeOut);
    } else if (_sliding) {
      _pages.jumpToPage(0);
    }
  }

  // ---- the buttons ----

  Future<void> _fav() async {
    final it = _item;
    if (it == null) return;
    final on = !it.fav;
    try {
      await Pc.I.postJson('/api/fav', {'ids': [it.id], 'on': on});
      setState(() => it.fav = on);
      if (mounted) toast(context, on ? 'Added to Favourites on the PC.' : 'Removed from Favourites (the copy is in the PC\'s Recycle Bin).');
    } catch (e) {
      if (mounted) toast(context, '$e');
    }
  }

  void _pick() {
    final it = _item;
    if (it != null) Selection.I.toggle(it);
  }

  void _download() {
    final it = _item;
    if (it == null) return;
    Downloads.I.add([it]);
    toast(context, 'Downloading ${it.name} to Download/Ginkgo.');
  }

  Future<void> _ops() async {
    final it = _item;
    if (it == null) return;
    // the open file is in the selection: the command is for all of it (as on the PC)
    final ids = Selection.I.has(it.id) ? Selection.I.picked.keys.toList() : [it.id];
    final r = await showFileOps(context, ids);
    if (r == null || widget.controller == null) return;
    Selection.I.remove(r.gone);
    final keepId = it.id;
    final next = [for (var i = _index + 1; i < _items.length && i < _index + 200; i++) _items[i].id];
    await widget.controller!.reload();
    if (!mounted) return;
    var at = _items.indexWhere((x) => x.id == keepId);
    if (at < 0) {
      for (final n in next) {
        at = _items.indexWhere((x) => x.id == n);
        if (at >= 0) break;
      }
    }
    if (_items.isEmpty) {
      Navigator.pop(context);
      return;
    }
    if (at < 0) at = _index.clamp(0, _items.length - 1);
    setState(() => _index = at);
    _pages.jumpToPage(at);
  }

  // ---- drawing ----

  @override
  Widget build(BuildContext context) {
    final it = _item;
    final online = Pc.I.online;
    final picked = it != null && Selection.I.has(it.id);
    final bg = Prefs.I.viewerBlack ? Colors.black : tk.bg;
    final fade = (1 - _drag / 500).clamp(0.3, 1.0);
    return Scaffold(
      backgroundColor: bg.withValues(alpha: fade),
      body: Listener(
        onPointerDown: _pointerDown,
        onPointerMove: _pointerMove,
        onPointerUp: _pointerUp,
        onPointerCancel: _pointerUp,
        child: Stack(children: [
          Transform.translate(
            offset: Offset(0, _drag),
            child: PageView.builder(
              controller: _pages,
              physics: _zoomed || _drag > 0 ? const NeverScrollableScrollPhysics() : const PageScrollPhysics(),
              itemCount: _items.length + (widget.controller != null && !widget.controller!.done ? 1 : 0),
              onPageChanged: (i) {
                setState(() {
                  _index = i;
                  _zoomed = false;
                });
                _seen();
              },
              itemBuilder: (_, i) {
                if (i >= _items.length) {
                  widget.controller?.more();
                  return const Center(child: CircularProgressIndicator());
                }
                final x = _items[i];
                if (x.isVideo) {
                  return _VideoView(
                    key: ValueKey(x.id),
                    item: x,
                    active: i == _index,
                    sliding: _sliding,
                    onLongPress: () => _setChrome(!_chrome),
                    onEnded: () {
                      if (_sliding && i == _index) _next();
                    },
                  );
                }
                return _PictureView(
                  key: ValueKey(x.id),
                  item: x,
                  onTap: () => _info ? setState(() => _info = false) : _setChrome(!_chrome),
                  onZoom: (z) {
                    if (z != _zoomed) setState(() => _zoomed = z);
                  },
                );
              },
            ),
          ),
          if (_chrome && it != null && !_info) ..._chromeBars(it, online, picked),
          if (it != null)
            AnimatedPositioned(
              duration: const Duration(milliseconds: 220),
              curve: Curves.easeOutCubic,
              left: 0,
              right: 0,
              bottom: _info ? 0 : -420,
              child: _InfoPanel(
                item: it,
                data: _infoData ?? it.m,
                online: online,
                picked: picked,
                onFav: _fav,
                onPick: _pick,
                onDownload: _download,
                onOps: _ops,
                onSlides: () {
                  setState(() => _info = false);
                  _toggleSlides();
                },
              ),
            ),
        ]),
      ),
    );
  }

  List<Widget> _chromeBars(Item it, bool online, bool picked) => [
        Positioned(
          left: 0,
          right: 0,
          top: 0,
          child: Container(
            decoration: const BoxDecoration(gradient: LinearGradient(begin: Alignment.topCenter, end: Alignment.bottomCenter, colors: [Color(0xCC000000), Color(0x00000000)])),
            child: SafeArea(
              bottom: false,
              child: Row(children: [
                IconButton(icon: const Icon(Icons.arrow_back, color: Colors.white), onPressed: () => Navigator.pop(context)),
                Expanded(
                  child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                    Text(it.name, maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(color: Colors.white, fontWeight: FontWeight.w600)),
                    Text('${_index + 1} of $_total  ·  ${it.folder}', maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(color: Colors.white70, fontSize: 12)),
                  ]),
                ),
                if (online) IconButton(tooltip: 'Favourite', icon: Icon(it.fav ? Icons.star : Icons.star_outline, color: it.fav ? tk.star : Colors.white), onPressed: _fav),
                IconButton(
                  tooltip: 'Select',
                  icon: Icon(picked ? Icons.check_circle : Icons.check_circle_outline, color: picked ? tk.accentSoft : Colors.white),
                  onPressed: _pick,
                ),
              ]),
            ),
          ),
        ),
        Positioned(
          left: 0,
          right: 0,
          bottom: it.isVideo ? 72 : 0,
          child: Container(
            decoration: it.isVideo
                ? null
                : const BoxDecoration(gradient: LinearGradient(begin: Alignment.bottomCenter, end: Alignment.topCenter, colors: [Color(0xCC000000), Color(0x00000000)])),
            child: SafeArea(
              top: false,
              child: Padding(
                padding: const EdgeInsets.only(bottom: 4),
                child: Row(mainAxisAlignment: MainAxisAlignment.spaceEvenly, children: [
                  _btn(_sliding ? Icons.pause : Icons.slideshow, _sliding ? 'Stop' : 'Slideshow', _toggleSlides),
                  _btn(Icons.info_outline, 'Info', _openInfo),
                  if (online) _btn(Icons.download_outlined, 'Download', _download),
                  if (online) _btn(Icons.more_horiz, Selection.I.has(it.id) && Selection.I.picked.length > 1 ? '${Selection.I.picked.length} files' : 'More', _ops),
                ]),
              ),
            ),
          ),
        ),
      ];

  Widget _btn(IconData icon, String label, VoidCallback onTap) => InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(10),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            Icon(icon, color: Colors.white),
            const SizedBox(height: 2),
            Text(label, style: const TextStyle(color: Colors.white, fontSize: 11)),
          ]),
        ),
      );
}

/// The file's details, compact, with its buttons: up from the bottom with a swipe up, away with a swipe down.
class _InfoPanel extends StatelessWidget {
  const _InfoPanel({
    required this.item,
    required this.data,
    required this.online,
    required this.picked,
    required this.onFav,
    required this.onPick,
    required this.onDownload,
    required this.onOps,
    required this.onSlides,
  });
  final Item item;
  final Map<String, dynamic> data;
  final bool online, picked;
  final VoidCallback onFav, onPick, onDownload, onOps, onSlides;

  @override
  Widget build(BuildContext context) {
    String date(Object? s) {
      final n = (s as num?)?.toInt() ?? 0;
      if (n <= 0) return '';
      final d = DateTime.fromMillisecondsSinceEpoch(n * 1000);
      const months = ['Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun', 'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec'];
      return '${d.day} ${months[d.month - 1]} ${d.year}, ${d.hour.toString().padLeft(2, '0')}:${d.minute.toString().padLeft(2, '0')}';
    }

    final size = ((data['size'] ?? data['s'] ?? item.size) as num).toInt();
    final facts = [
      sizeText(size),
      '${item.w} × ${item.h}',
      if (item.isVideo) clock(Duration(seconds: item.duration.round())),
      if (item.isGif) 'GIF',
      levelName(item.level),
    ].join('  ·  ');
    final dates = [
      if (date(data['taken']).isNotEmpty) 'Taken ${date(data['taken'])}',
      if (date(data['modified'] ?? data['t']).isNotEmpty) 'Modified ${date(data['modified'] ?? data['t'])}',
      if (date(data['firstSeen']).isNotEmpty) 'First seen ${date(data['firstSeen'])}',
    ];
    Widget act(IconData icon, String label, VoidCallback? onTap, {Color? color}) => Expanded(
          child: InkWell(
            onTap: onTap,
            borderRadius: BorderRadius.circular(10),
            child: Padding(
              padding: const EdgeInsets.symmetric(vertical: 6),
              child: Column(mainAxisSize: MainAxisSize.min, children: [
                Icon(icon, size: 22, color: onTap == null ? tk.dim : color),
                const SizedBox(height: 2),
                Text(label, style: TextStyle(fontSize: 11, color: onTap == null ? tk.dim : tk.text)),
              ]),
            ),
          ),
        );
    return Material(
      color: tk.bar.withValues(alpha: 0.97),
      borderRadius: const BorderRadius.vertical(top: Radius.circular(16)),
      child: SafeArea(
        top: false,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 8, 16, 8),
          child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
            Center(child: Container(width: 36, height: 4, decoration: BoxDecoration(color: tk.edge, borderRadius: BorderRadius.circular(2)))),
            const SizedBox(height: 8),
            Text('${data['name'] ?? item.name}', maxLines: 2, overflow: TextOverflow.ellipsis, style: const TextStyle(fontWeight: FontWeight.w600, fontSize: 15)),
            const SizedBox(height: 2),
            Text('${data['path'] ?? item.folder}', maxLines: 2, overflow: TextOverflow.ellipsis, style: TextStyle(color: tk.dim, fontSize: 12)),
            const SizedBox(height: 6),
            Text(facts, style: const TextStyle(fontSize: 13)),
            for (final d in dates) Text(d, style: TextStyle(color: tk.dim, fontSize: 12)),
            const SizedBox(height: 8),
            Row(children: [
              act(item.fav ? Icons.star : Icons.star_outline, 'Favourite', online ? onFav : null, color: item.fav ? tk.star : null),
              act(picked ? Icons.check_circle : Icons.check_circle_outline, 'Select', onPick, color: picked ? tk.accentSoft : null),
              act(Icons.slideshow, 'Slideshow', onSlides),
              act(Icons.download_outlined, 'Download', online ? onDownload : null),
              act(Icons.more_horiz, 'More', online ? onOps : null),
            ]),
          ]),
        ),
      ),
    );
  }
}

/// A picture page: pinch or double-tap to zoom, a sharper picture once zoomed in.
class _PictureView extends StatefulWidget {
  const _PictureView({super.key, required this.item, required this.onTap, required this.onZoom});
  final Item item;
  final VoidCallback onTap;
  final ValueChanged<bool> onZoom;
  @override
  State<_PictureView> createState() => _PictureViewState();
}

class _PictureViewState extends State<_PictureView> {
  final _tc = TransformationController();
  Offset _tapAt = Offset.zero;
  bool _sharp = false;
  bool _zoomed = false;

  @override
  void initState() {
    super.initState();
    _tc.addListener(() {
      final s = _tc.value.getMaxScaleOnAxis();
      final z = s > 1.02;
      if (z != _zoomed) {
        setState(() => _zoomed = z);
        widget.onZoom(z);
      }
      if (s > 1.8 && !_sharp && Pc.I.online && widget.item.isImage && Prefs.I.picMax > 0 && (widget.item.w > Prefs.I.picMax || widget.item.h > Prefs.I.picMax)) {
        setState(() => _sharp = true);
      }
    });
  }

  @override
  void dispose() {
    _tc.dispose();
    super.dispose();
  }

  void _doubleTap() {
    if (_tc.value.getMaxScaleOnAxis() > 1.02) {
      _tc.value = Matrix4.identity();
    } else {
      const s = 2.6;
      final p = _tapAt;
      _tc.value = Matrix4.identity()
        ..translateByDouble(-p.dx * (s - 1), -p.dy * (s - 1), 0, 1)
        ..scaleByDouble(s, s, 1, 1);
    }
  }

  @override
  Widget build(BuildContext context) {
    final it = widget.item;
    final online = Pc.I.online;
    final main = it.isGif ? Variant.orig : (_sharp ? Variant.zoom : (Prefs.I.picMax == 0 ? Variant.orig : Variant.pic));
    // the thumbnail straight away (the biggest kept), the full picture over it when it's in
    final quick = Cache.I.has(cacheName(it.id, Variant.l)) ? Variant.l : Variant.f;
    final thumb = Image(image: GinkgoImage(it.id, quick), fit: BoxFit.contain, gaplessPlayback: true, errorBuilder: (_, _, _) => const SizedBox.shrink());
    final pic = Image(
      image: GinkgoImage(it.id, online ? main : (bestCached(it.id) ?? Variant.f), fallback: Variant.l),
      fit: BoxFit.contain,
      gaplessPlayback: true,
      filterQuality: FilterQuality.medium,
      frameBuilder: (_, child, frame, sync) => frame == null && !sync ? thumb : child,
      errorBuilder: (_, e, _) => Stack(fit: StackFit.expand, children: [
        thumb,
        Align(
          alignment: Alignment.bottomCenter,
          child: Padding(
            padding: const EdgeInsets.only(bottom: 90),
            child: Text(online ? 'Couldn\'t load the full picture' : 'Only the small version is saved on this phone', style: const TextStyle(color: Colors.white70, fontSize: 12)),
          ),
        ),
      ]),
    );
    return GestureDetector(
      onTap: widget.onTap,
      onDoubleTapDown: (d) => _tapAt = d.localPosition,
      onDoubleTap: _doubleTap,
      child: InteractiveViewer(
        transformationController: _tc,
        minScale: 1,
        maxScale: 10,
        panEnabled: _zoomed,
        child: SizedBox.expand(child: pic),
      ),
    );
  }
}

/// A video, streamed from the PC (seeking asks the PC for just that part). Tap: the player's controls; hold: the viewer's
/// buttons; double-tap the left or right side: back or forward (the middle: pause or play).
class _VideoView extends StatefulWidget {
  const _VideoView({super.key, required this.item, required this.active, required this.sliding, required this.onLongPress, required this.onEnded});
  final Item item;
  final bool active, sliding;
  final VoidCallback onLongPress, onEnded;
  @override
  State<_VideoView> createState() => _VideoViewState();
}

class _VideoViewState extends State<_VideoView> {
  VideoPlayerController? _vc;
  String? _error;
  bool _controls = false;
  bool _ended = false;
  Timer? _hide;
  int _skipSide = 0;
  int _skipTotal = 0;
  Timer? _skipTimer;
  double _w = 1;

  @override
  void initState() {
    super.initState();
    if (widget.active) _start();
  }

  @override
  void didUpdateWidget(covariant _VideoView old) {
    super.didUpdateWidget(old);
    if (widget.active && _vc == null) _start();
    if (widget.active && !old.active) {
      _vc?.play();
      setState(() => _controls = false);
    }
    if (!widget.active) _vc?.pause();
  }

  Future<void> _start() async {
    if (!Pc.I.online) {
      setState(() => _error = 'Videos play only while connected to the PC.');
      return;
    }
    final vc = VideoPlayerController.networkUrl(Pc.I.uri('/api/file/${widget.item.id}'), httpHeaders: Pc.I.authHeaders);
    _vc = vc;
    try {
      await vc.initialize();
      if (!mounted) return;
      vc.addListener(_tick);
      await vc.setLooping(!widget.sliding);
      if (widget.active) await vc.play();
      setState(() {});
    } catch (e) {
      if (mounted) setState(() => _error = 'This video can\'t play on the phone (${widget.item.name.split('.').last.toUpperCase()}). Download it to play it in another app.');
    }
  }

  void _tick() {
    final v = _vc!.value;
    if (!v.isLooping && v.isInitialized && v.duration > Duration.zero && v.position >= v.duration - const Duration(milliseconds: 200) && !_ended) {
      _ended = true;
      widget.onEnded();
    }
    if (mounted) setState(() {});
  }

  void _autoHide() {
    _hide?.cancel();
    _hide = Timer(const Duration(seconds: 3), () {
      if (mounted && (_vc?.value.isPlaying ?? false)) setState(() => _controls = false);
    });
  }

  void _tap() {
    setState(() => _controls = !_controls);
    if (_controls) _autoHide();
  }

  void _doubleTap(TapDownDetails d) {
    final vc = _vc;
    if (vc == null || !vc.value.isInitialized) return;
    final x = d.localPosition.dx / _w;
    if (x > 0.35 && x < 0.65) {
      vc.value.isPlaying ? vc.pause() : vc.play();
      return;
    }
    final side = x < 0.5 ? -1 : 1;
    final step = Duration(seconds: Prefs.I.seekSeconds);
    var to = vc.value.position + (side < 0 ? -step : step);
    if (to < Duration.zero) to = Duration.zero;
    if (to > vc.value.duration) to = vc.value.duration;
    vc.seekTo(to);
    _skipTimer?.cancel();
    setState(() {
      _skipTotal = _skipSide == side ? _skipTotal + Prefs.I.seekSeconds : Prefs.I.seekSeconds;
      _skipSide = side;
    });
    _skipTimer = Timer(const Duration(milliseconds: 700), () {
      if (mounted) setState(() => _skipSide = 0);
    });
  }

  @override
  void dispose() {
    _hide?.cancel();
    _skipTimer?.cancel();
    _vc?.removeListener(_tick);
    _vc?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final vc = _vc;
    final ready = vc != null && vc.value.isInitialized;
    final thumb = Image(image: GinkgoImage(widget.item.id, Variant.f), fit: BoxFit.contain, errorBuilder: (_, _, _) => const SizedBox.shrink());
    return LayoutBuilder(builder: (context, box) {
      _w = box.maxWidth;
      return GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: _tap,
        onLongPress: widget.onLongPress,
        onDoubleTapDown: _doubleTap,
        onDoubleTap: () {},
        child: Stack(fit: StackFit.expand, children: [
          if (!ready) thumb,
          if (ready) Center(child: AspectRatio(aspectRatio: vc.value.aspectRatio, child: VideoPlayer(vc))),
          if (_error != null)
            Center(
              child: Container(
                margin: const EdgeInsets.all(32),
                padding: const EdgeInsets.all(14),
                decoration: BoxDecoration(color: Colors.black.withValues(alpha: 0.7), borderRadius: BorderRadius.circular(10)),
                child: Text(_error!, textAlign: TextAlign.center, style: const TextStyle(color: Colors.white)),
              ),
            )
          else if (!ready)
            const Center(child: CircularProgressIndicator()),
          if (_skipSide != 0)
            Align(
              alignment: _skipSide < 0 ? Alignment.centerLeft : Alignment.centerRight,
              child: Container(
                width: _w * 0.35,
                height: box.maxHeight * 0.5,
                decoration: BoxDecoration(
                  color: Colors.white.withValues(alpha: 0.12),
                  borderRadius: _skipSide < 0 ? const BorderRadius.horizontal(right: Radius.circular(400)) : const BorderRadius.horizontal(left: Radius.circular(400)),
                ),
                alignment: Alignment.center,
                child: Column(mainAxisSize: MainAxisSize.min, children: [
                  Icon(_skipSide < 0 ? Icons.fast_rewind : Icons.fast_forward, color: Colors.white, size: 32),
                  Text('$_skipTotal seconds', style: const TextStyle(color: Colors.white, fontSize: 12)),
                ]),
              ),
            ),
          if (ready)
            Positioned(
              left: 0,
              right: 0,
              bottom: 0,
              child: AnimatedOpacity(
                opacity: _controls ? 1 : 0,
                duration: const Duration(milliseconds: 160),
                child: IgnorePointer(
                  ignoring: !_controls,
                  child: Container(
                    decoration: const BoxDecoration(gradient: LinearGradient(begin: Alignment.bottomCenter, end: Alignment.topCenter, colors: [Color(0xCC000000), Color(0x00000000)])),
                    child: SafeArea(
                      top: false,
                      child: Padding(
                        padding: const EdgeInsets.fromLTRB(4, 12, 4, 4),
                        child: Row(children: [
                          IconButton(
                            icon: Icon(vc.value.isPlaying ? Icons.pause : Icons.play_arrow, color: Colors.white, size: 30),
                            onPressed: () {
                              vc.value.isPlaying ? vc.pause() : vc.play();
                              _autoHide();
                            },
                          ),
                          Text(clock(vc.value.position), style: const TextStyle(color: Colors.white, fontSize: 12)),
                          Expanded(
                            child: Slider(
                              value: vc.value.position.inMilliseconds.toDouble().clamp(0, vc.value.duration.inMilliseconds.toDouble().clamp(1, double.infinity)),
                              max: vc.value.duration.inMilliseconds.toDouble().clamp(1, double.infinity),
                              onChanged: (v) {
                                vc.seekTo(Duration(milliseconds: v.round()));
                                _autoHide();
                              },
                            ),
                          ),
                          Text(clock(vc.value.duration), style: const TextStyle(color: Colors.white, fontSize: 12)),
                          IconButton(
                            icon: Icon(vc.value.volume == 0 ? Icons.volume_off : Icons.volume_up, color: Colors.white),
                            onPressed: () => vc.setVolume(vc.value.volume == 0 ? 1 : 0),
                          ),
                        ]),
                      ),
                    ),
                  ),
                ),
              ),
            ),
        ]),
      );
    });
  }
}
