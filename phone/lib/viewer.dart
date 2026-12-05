import 'dart:async';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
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

/// One file at a time, swiping through the list: pinch or double-tap to zoom (sharper as you zoom in), GIFs play, videos stream.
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
  bool _chrome = true;
  bool _zoomed = false;
  Timer? _slide;
  bool get _sliding => _slide != null;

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
    _seen();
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
  }

  void _toggleChrome() {
    setState(() => _chrome = !_chrome);
    SystemChrome.setEnabledSystemUIMode(_chrome ? SystemUiMode.edgeToEdge : SystemUiMode.immersiveSticky);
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
    SystemChrome.setEnabledSystemUIMode(SystemUiMode.immersiveSticky);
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

  Future<void> _info() async {
    final it = _item;
    if (it == null) return;
    Map<String, dynamic> m = it.m;
    if (Pc.I.online) {
      try {
        m = await Pc.I.getJson('/api/info/${it.id}');
      } catch (_) {}
    }
    if (!mounted) return;
    String date(Object? s) {
      final n = (s as num?)?.toInt() ?? 0;
      return n <= 0 ? '' : DateTime.fromMillisecondsSinceEpoch(n * 1000).toString().substring(0, 16);
    }

    final rows = <(String, String)>[
      ('Name', '${m['name'] ?? it.name}'),
      ('Folder', '${m['folder'] ?? it.folder}'),
      if (m['path'] != null) ('Place', '${m['path']}'),
      ('Size', sizeText(((m['size'] ?? it.size) as num).toInt())),
      ('Dimensions', '${it.w} × ${it.h}'),
      if (it.isVideo) ('Length', clock(Duration(seconds: it.duration.round()))),
      ('Rating', levelName(it.level)),
      if (date(m['modified']).isNotEmpty) ('Modified', date(m['modified'])),
      if (date(m['taken']).isNotEmpty) ('Taken', date(m['taken'])),
      if (date(m['firstSeen']).isNotEmpty) ('First seen', date(m['firstSeen'])),
      ('Favourite', it.fav ? 'Yes' : 'No'),
    ];
    await showModalBottomSheet<void>(
      context: context,
      showDragHandle: true,
      builder: (_) => SafeArea(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(20, 0, 20, 16),
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            for (final r in rows)
              Padding(
                padding: const EdgeInsets.symmetric(vertical: 3),
                child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  SizedBox(width: 100, child: Text(r.$1, style: TextStyle(color: tk.dim))),
                  Expanded(child: SelectableText(r.$2)),
                ]),
              ),
          ]),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final it = _item;
    final online = Pc.I.online;
    final picked = it != null && Selection.I.has(it.id);
    return Scaffold(
      backgroundColor: Colors.black,
      body: Stack(children: [
        PageView.builder(
          controller: _pages,
          physics: _zoomed ? const NeverScrollableScrollPhysics() : const PageScrollPhysics(),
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
            return _FileView(
              key: ValueKey(x.id),
              item: x,
              active: i == _index,
              sliding: _sliding,
              onTap: _toggleChrome,
              onZoom: (z) {
                if (z != _zoomed) setState(() => _zoomed = z);
              },
              onEnded: () {
                if (_sliding && i == _index) _next();
              },
            );
          },
        ),
        if (_chrome && it != null) ...[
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
            bottom: 0,
            child: Container(
              decoration: const BoxDecoration(gradient: LinearGradient(begin: Alignment.bottomCenter, end: Alignment.topCenter, colors: [Color(0xCC000000), Color(0x00000000)])),
              child: SafeArea(
                top: false,
                child: Padding(
                  padding: const EdgeInsets.only(bottom: 4),
                  child: Row(mainAxisAlignment: MainAxisAlignment.spaceEvenly, children: [
                    _btn(_sliding ? Icons.pause : Icons.slideshow, _sliding ? 'Stop' : 'Slideshow', _toggleSlides),
                    _btn(Icons.info_outline, 'Info', _info),
                    if (online) _btn(Icons.download_outlined, 'Download', _download),
                    if (online) _btn(Icons.more_horiz, Selection.I.has(it.id) && Selection.I.picked.length > 1 ? '${Selection.I.picked.length} files' : 'More', _ops),
                  ]),
                ),
              ),
            ),
          ),
        ],
      ]),
    );
  }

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

/// One page of the viewer.
class _FileView extends StatefulWidget {
  const _FileView({super.key, required this.item, required this.active, required this.sliding, required this.onTap, required this.onZoom, required this.onEnded});
  final Item item;
  final bool active, sliding;
  final VoidCallback onTap, onEnded;
  final ValueChanged<bool> onZoom;
  @override
  State<_FileView> createState() => _FileViewState();
}

class _FileViewState extends State<_FileView> {
  final _tc = TransformationController();
  Offset _tapAt = Offset.zero;
  bool _sharp = false; // zoomed in far enough to want the bigger picture

  @override
  void initState() {
    super.initState();
    _tc.addListener(() {
      final s = _tc.value.getMaxScaleOnAxis();
      widget.onZoom(s > 1.02);
      if (s > 1.8 && !_sharp && Pc.I.online && widget.item.isImage && (widget.item.w > Prefs.I.picMax || widget.item.h > Prefs.I.picMax) && Prefs.I.picMax > 0) {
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
    if (it.isVideo) {
      return _VideoView(item: it, active: widget.active, sliding: widget.sliding, onTap: widget.onTap, onEnded: widget.onEnded);
    }
    final online = Pc.I.online;
    final main = it.isGif ? Variant.orig : (_sharp ? Variant.zoom : (Prefs.I.picMax == 0 ? Variant.orig : Variant.pic));
    final thumb = Image(image: GinkgoImage(it.id, Variant.f), fit: BoxFit.contain, gaplessPlayback: true, errorBuilder: (_, _, _) => const SizedBox.shrink());
    Widget pic = Image(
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
        child: SizedBox.expand(child: pic),
      ),
    );
  }
}

/// A video, streamed from the PC (seeking asks the PC for just that part).
class _VideoView extends StatefulWidget {
  const _VideoView({required this.item, required this.active, required this.sliding, required this.onTap, required this.onEnded});
  final Item item;
  final bool active, sliding;
  final VoidCallback onTap, onEnded;
  @override
  State<_VideoView> createState() => _VideoViewState();
}

class _VideoViewState extends State<_VideoView> {
  VideoPlayerController? _vc;
  String? _error;
  bool _controls = true;
  bool _ended = false;
  Timer? _hide;

  @override
  void initState() {
    super.initState();
    if (widget.active) _start();
  }

  @override
  void didUpdateWidget(covariant _VideoView old) {
    super.didUpdateWidget(old);
    if (widget.active && _vc == null) _start();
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
      _autoHide();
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

  @override
  void dispose() {
    _hide?.cancel();
    _vc?.removeListener(_tick);
    _vc?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final vc = _vc;
    final ready = vc != null && vc.value.isInitialized;
    final thumb = Image(image: GinkgoImage(widget.item.id, Variant.f), fit: BoxFit.contain, errorBuilder: (_, _, _) => const SizedBox.shrink());
    return GestureDetector(
      onTap: () {
        setState(() => _controls = !_controls);
        widget.onTap();
        _autoHide();
      },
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
        if (ready && _controls) ...[
          Center(
            child: IconButton.filledTonal(
              iconSize: 44,
              icon: Icon(vc.value.isPlaying ? Icons.pause : Icons.play_arrow),
              onPressed: () {
                vc.value.isPlaying ? vc.pause() : vc.play();
                _autoHide();
              },
            ),
          ),
          Positioned(
            left: 8,
            right: 8,
            bottom: 96,
            child: Row(children: [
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
        ],
      ]),
    );
  }
}
