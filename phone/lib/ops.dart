import 'dart:async';

import 'package:material_ui/material_ui.dart';

import 'cache.dart';
import 'images.dart';
import 'models.dart';
import 'pc.dart';
import 'prefs.dart';
import 'theme.dart';

/// What happened after a file command: done files, and the ids that are gone (deleted).
class OpResult {
  OpResult(this.ok, this.message, {this.gone = const {}});
  final bool ok;
  final String message;
  final Set<int> gone;
}

/// The file commands for these files, as on the PC's right-click menu. Returns null when nothing was done.
Future<OpResult?> showFileOps(BuildContext context, List<int> ids) async {
  if (!Pc.I.online) {
    toast(context, 'Connect to the PC to change files.');
    return null;
  }
  Map<String, dynamic> o;
  try {
    o = await Pc.I.postJson('/api/options', {'ids': ids});
  } catch (e) {
    if (context.mounted) toast(context, '$e');
    return null;
  }
  if (!context.mounted) return null;
  final n = ids.length;
  final many = n == 1 ? '' : ' ($n files)';
  int c(String k) => (o[k] as num?)?.toInt() ?? 0;
  final busy = o['busy'] == true;
  final choice = await showModalBottomSheet<String>(
    context: context,
    isScrollControlled: true,
    showDragHandle: true,
    builder: (ctx) {
      Widget item(String key, IconData icon, String text, {bool enabled = true, String? note, Widget? trailing}) => ListTile(
            leading: Icon(icon),
            title: Text(text),
            subtitle: note == null ? null : Text(note, style: TextStyle(color: tk.dim, fontSize: 12)),
            enabled: enabled && !busy,
            trailing: trailing,
            onTap: () => Navigator.pop(ctx, key),
          );
      String cnt(int x) => x == n || x == 1 && n == 1 ? '' : ' ($x files)';
      return SafeArea(
        child: ConstrainedBox(
          constraints: BoxConstraints(maxHeight: MediaQuery.of(ctx).size.height * 0.85),
          child: ListView(shrinkWrap: true, children: [
            if (busy) Padding(padding: const EdgeInsets.all(12), child: Text('Another file command is still running on the PC.', style: TextStyle(color: tk.dim))),
            item('rotateCw', Icons.rotate_right, 'Rotate clockwise$many', enabled: c('rotate') > 0, note: c('rotate') == 0 ? 'Only JPEG, PNG, BMP, TIFF and still GIF pictures can be turned' : null),
            item('rotateCcw', Icons.rotate_left, 'Rotate anticlockwise$many', enabled: c('rotate') > 0),
            const Divider(height: 8),
            item('move', Icons.drive_file_move_outline, 'Move to folder…$many'),
            item('copy', Icons.file_copy_outlined, 'Copy to folder…$many'),
            if (c('nsfw') > 0) item('nsfw', Icons.south_east, 'Move to the NSFW folder${cnt(c('nsfw'))}', note: 'Into the NSFW folder inside the folder it is in now; made if it isn\'t there'),
            if (c('very') > 0) item('very', Icons.south_east, 'Move to the Very folder${cnt(c('very'))}'),
            if (c('upGeneral') > 0) item('upGeneral', Icons.north_west, 'Move up to General${cnt(c('upGeneral'))}', note: 'Out of its NSFW / Very folder, into the folder above'),
            if (c('upNsfw') > 0) item('upNsfw', Icons.north_west, 'Move up to NSFW${cnt(c('upNsfw'))}'),
            const Divider(height: 8),
            item('findhq', Icons.travel_explore, 'Find Higher Quality$many', enabled: c('library') > 0, note: r'To Sort\Find Higher Quality, in a folder named like the one it came from'),
            item('upscale', Icons.high_quality_outlined, 'Upscale$many', enabled: c('library') > 0, note: r'To Sort\Upscale, in a folder named like the one it came from'),
            item('combine', Icons.join_inner, 'Combine$many', enabled: o['combine'] == true,
                note: o['combine'] == true ? 'Together into ${o['combineTo']}' : 'Select two or more files from the same folder'),
            item('average', Icons.low_priority, 'Move to Average & LQ$many', enabled: c('library') > 0,
                note: 'Into its NSFW / Very folder for NSFW / Very files',
                trailing: IconButton(
                  tooltip: 'Choose a folder inside it',
                  icon: const Icon(Icons.chevron_right),
                  onPressed: c('library') > 0 && !busy ? () => Navigator.pop(ctx, 'averageIn') : null,
                )),
            const Divider(height: 8),
            item('delete', Icons.delete_outline, 'Delete (to the Recycle Bin)$many'),
            const SizedBox(height: 8),
          ]),
        ),
      );
    },
  );
  if (choice == null || !context.mounted) return null;
  switch (choice) {
    case 'delete':
      final ok = await confirm(context, 'Send ${n == 1 ? 'this file' : '$n files'} to the Recycle Bin on the PC?',
          'Ginkgo only ever deletes to the Recycle Bin. If a file\'s drive has no Recycle Bin, nothing is deleted.', 'Delete');
      if (!ok || !context.mounted) return null;
      return run(context, {'op': 'delete', 'ids': ids}, verb: 'Deleting', deleting: true);
    case 'move':
    case 'copy':
      final folder = await Navigator.push<String>(context, MaterialPageRoute(builder: (_) => FolderPicker(copy: choice == 'copy', count: n)));
      if (folder == null || !context.mounted) return null;
      Prefs.I.addRecentFolder(folder);
      return transfer(context, {'op': choice, 'ids': ids, 'folder': folder}, copy: choice == 'copy');
    case 'averageIn':
      final folder = await Navigator.push<String>(context, MaterialPageRoute(builder: (_) => AveragePicker(root: (o['average'] as String?) ?? 'Average & LQ')));
      if (folder == null || !context.mounted) return null;
      return transfer(context, {'op': 'average', 'ids': ids, 'folder': folder}, copy: false);
    case 'rotateCw':
    case 'rotateCcw':
      return run(context, {'op': choice, 'ids': ids}, verb: 'Turning');
    default:
      return transfer(context, {'op': choice, 'ids': ids}, copy: false);
  }
}

/// A move or copy: name clashes are asked about first (both pictures side by side), then it runs.
Future<OpResult?> transfer(BuildContext context, Map<String, dynamic> body, {required bool copy}) async {
  Map<String, dynamic> chk;
  try {
    chk = await Pc.I.postJson('/api/check', body);
  } catch (e) {
    if (context.mounted) toast(context, '$e');
    return null;
  }
  if (!context.mounted) return null;
  if ((chk['error'] as String? ?? '').isNotEmpty) {
    toast(context, chk['error'] as String);
    return null;
  }
  if ((chk['count'] as num? ?? 0) == 0) {
    toast(context, 'Nothing to ${copy ? 'copy' : 'move'}: already there.');
    return null;
  }
  final clashes = [for (final x in chk['clashes'] as List) (x as Map).cast<String, dynamic>()];
  final decisions = <String, String>{};
  String? rest;
  for (var i = 0; i < clashes.length; i++) {
    final cl = clashes[i];
    final r = await showDialog<(String, bool)>(
      context: context,
      barrierDismissible: false,
      builder: (_) => ClashDialog(clash: cl, copy: copy, left: clashes.length - i - 1),
    );
    if (!context.mounted) return null;
    if (r == null) return null; // cancelled the whole thing
    decisions['${cl['id']}'] = r.$1;
    if (r.$2) {
      rest = r.$1;
      break;
    }
  }
  return run(context, {...body, 'decisions': decisions, 'rest': ?rest}, verb: copy ? 'Copying' : 'Moving');
}

/// Runs a command on the PC with a progress window (how many, %, time taken, time left), then says how it went.
Future<OpResult?> run(BuildContext context, Map<String, dynamic> body, {required String verb, bool deleting = false}) async {
  final res = await showDialog<Map<String, dynamic>>(
    context: context,
    barrierDismissible: false,
    builder: (_) => _Progress(body: body, verb: verb),
  );
  if (res == null || !context.mounted) return null;
  final failed = [for (final f in (res['failed'] as List? ?? const [])) (f as Map).cast<String, dynamic>()];
  final msg = res['message'] as String? ?? (res['error'] as String? ?? 'Done.');
  if (failed.isNotEmpty) {
    await showDialog<void>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(msg),
        content: SingleChildScrollView(
          child: Text(
            '${failed.length} file${failed.length == 1 ? '' : 's'} couldn\'t be done:\n\n${failed.take(12).map((f) => '•  ${f['name']}: ${f['why']}').join('\n')}${failed.length > 12 ? '\n…and ${failed.length - 12} more.' : ''}',
          ),
        ),
        actions: [TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('OK'))],
      ),
    );
  } else if (context.mounted) {
    toast(context, msg);
  }
  final done = (res['done'] as num?)?.toInt() ?? 0;
  final ids = (body['ids'] as List).cast<int>();
  if ((body['op'] as String).startsWith('rotate') && done > 0) {
    // turned pictures look different now: what's kept of them is read again
    await Cache.I.purge(ids);
    PaintingBinding.instance.imageCache.clear();
    PaintingBinding.instance.imageCache.clearLiveImages();
  }
  final failedNames = failed.map((f) => f['name']).toSet();
  return OpResult(done > 0, msg, gone: deleting && done > 0 && failedNames.isEmpty ? ids.toSet() : const {});
}

class _Progress extends StatefulWidget {
  const _Progress({required this.body, required this.verb});
  final Map<String, dynamic> body;
  final String verb;
  @override
  State<_Progress> createState() => _ProgressState();
}

class _ProgressState extends State<_Progress> {
  Timer? _poll;
  int _done = 0, _count = 0;
  String _verb = '';
  final _watch = Stopwatch()..start();
  Duration _pcElapsed = Duration.zero;

  @override
  void initState() {
    super.initState();
    _count = (widget.body['ids'] as List).length;
    _verb = widget.verb;
    _poll = Timer.periodic(const Duration(milliseconds: 400), (_) async {
      try {
        final s = await Pc.I.getJson('/api/status');
        if (!mounted || s['busy'] != true) return;
        setState(() {
          _done = (s['done'] as num?)?.toInt() ?? 0;
          _count = (s['count'] as num?)?.toInt() ?? _count;
          _verb = s['verb'] as String? ?? _verb;
          _pcElapsed = Duration(milliseconds: (s['elapsedMs'] as num?)?.toInt() ?? 0);
        });
      } catch (_) {}
    });
    _go();
  }

  Future<void> _go() async {
    Map<String, dynamic> r;
    try {
      r = await Pc.I.postJson('/api/op', widget.body, timeout: const Duration(hours: 2));
    } catch (e) {
      r = {'ok': false, 'message': '$e', 'done': 0};
    }
    if (mounted) Navigator.pop(context, r);
  }

  @override
  void dispose() {
    _poll?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final f = _count == 0 ? 0.0 : _done / _count;
    final el = _pcElapsed > Duration.zero ? _pcElapsed : _watch.elapsed;
    final left = _done == 0 ? null : Duration(microseconds: (el.inMicroseconds * (_count - _done) / _done).round());
    return PopScope(
      canPop: false,
      child: AlertDialog(
        title: Text('$_verb on the PC'),
        content: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
          LinearProgressIndicator(value: _done == 0 ? null : f, minHeight: 6, borderRadius: BorderRadius.circular(3)),
          const SizedBox(height: 10),
          Text('${(_done + 1).clamp(1, _count == 0 ? 1 : _count)} of $_count  ·  ${(f * 100).toStringAsFixed(0)}%'),
          Text('${clock(el)} so far${left == null ? '' : '  ·  ${clock(left)} left'}', style: TextStyle(color: tk.dim)),
        ]),
      ),
    );
  }
}

/// A name clash: the file coming in and the one already there, side by side.
class ClashDialog extends StatefulWidget {
  const ClashDialog({super.key, required this.clash, required this.copy, required this.left});
  final Map<String, dynamic> clash;
  final bool copy;
  final int left;
  @override
  State<ClashDialog> createState() => _ClashDialogState();
}

class _ClashDialogState extends State<ClashDialog> {
  bool _all = false;

  @override
  Widget build(BuildContext context) {
    final c = widget.clash;
    int i(String k) => (c[k] as num?)?.toInt() ?? 0;
    String date(int s) => s <= 0 ? '' : DateTime.fromMillisecondsSinceEpoch(s * 1000).toString().substring(0, 16);
    Widget card(String title, int id, int size, int w, int h, int when, Color edge) => Expanded(
          child: Container(
            decoration: BoxDecoration(border: Border.all(color: edge, width: 1.5), borderRadius: BorderRadius.circular(10)),
            padding: const EdgeInsets.all(6),
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text(title, style: const TextStyle(fontWeight: FontWeight.w600)),
              const SizedBox(height: 6),
              AspectRatio(
                aspectRatio: 1,
                child: ClipRRect(
                  borderRadius: BorderRadius.circular(6),
                  child: id >= 0
                      ? Image(image: GinkgoImage(id, Variant.f), fit: BoxFit.contain, errorBuilder: (_, _, _) => const Icon(Icons.image_not_supported_outlined))
                      : Container(color: tk.field, child: Icon(Icons.insert_drive_file_outlined, color: tk.dim, size: 40)),
                ),
              ),
              const SizedBox(height: 6),
              Text(sizeText(size), style: const TextStyle(fontSize: 12)),
              if (w > 0) Text('$w × $h', style: TextStyle(fontSize: 12, color: tk.dim)),
              if (when > 0) Text(date(when), style: TextStyle(fontSize: 12, color: tk.dim)),
            ]),
          ),
        );
    final verb = widget.copy ? 'copy' : 'move';
    return AlertDialog(
      title: Text('${c['name']} is already there'),
      content: SingleChildScrollView(
        child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text('In ${c['to']}', style: TextStyle(color: tk.dim, fontSize: 12)),
          const SizedBox(height: 8),
          Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
            card(widget.copy ? 'Being copied' : 'Being moved', i('id'), i('size'), i('w'), i('h'), i('modified'), tk.accent),
            const SizedBox(width: 8),
            card('Already there', i('existingId'), i('existingSize'), i('ew'), i('eh'), i('existingModified'), tk.edge),
          ]),
          const SizedBox(height: 10),
          if (widget.left > 0)
            CheckboxListTile(
              contentPadding: EdgeInsets.zero,
              value: _all,
              onChanged: (v) => setState(() => _all = v ?? false),
              title: Text('Do the same for the other ${widget.left} clash${widget.left == 1 ? '' : 'es'}'),
            ),
          const SizedBox(height: 4),
          _choice('skip', 'Don\'t $verb it'),
          _choice('both', 'Keep both', note: 'This one becomes ${c['free']}'),
          _choice('incoming', 'Keep the one coming in', note: 'The one already there goes to the Recycle Bin'),
          _choice('existing', 'Keep the one already there', note: widget.copy ? null : 'The one being moved goes to the Recycle Bin'),
        ]),
      ),
      actions: [TextButton(onPressed: () => Navigator.pop(context), child: const Text('Cancel all'))],
    );
  }

  Widget _choice(String key, String text, {String? note}) => Padding(
        padding: const EdgeInsets.only(top: 6),
        child: SizedBox(
          width: double.infinity,
          child: OutlinedButton(
            onPressed: () => Navigator.pop(context, (key, _all)),
            style: OutlinedButton.styleFrom(alignment: Alignment.centerLeft, padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10)),
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text(text),
              if (note != null) Text(note, style: TextStyle(fontSize: 11, color: tk.dim)),
            ]),
          ),
        ),
      );
}

/// Choosing a library folder to move or copy into: search, recent folders first, and a new folder.
class FolderPicker extends StatefulWidget {
  const FolderPicker({super.key, required this.copy, required this.count});
  final bool copy;
  final int count;
  @override
  State<FolderPicker> createState() => _FolderPickerState();
}

class _FolderPickerState extends State<FolderPicker> {
  List<String>? _all;
  String? _error;
  final _search = TextEditingController();
  String? _picked;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    try {
      final m = await Pc.I.getJson('/api/folders', timeout: const Duration(minutes: 2));
      if (mounted) setState(() => _all = (m['folders'] as List).cast<String>());
    } catch (e) {
      if (mounted) setState(() => _error = '$e');
    }
  }

  List<String> get _shown {
    final all = _all ?? [];
    final words = _search.text.toLowerCase().split(RegExp(r'\s+')).where((w) => w.isNotEmpty).toList();
    if (words.isEmpty) {
      final recent = Prefs.I.recentFolders.where(all.contains).toList();
      return [...recent, ...all.where((f) => !recent.contains(f))];
    }
    return all.where((f) {
      final l = f.toLowerCase();
      return words.every(l.contains);
    }).toList();
  }

  Future<void> _newFolder() async {
    final parent = _picked ?? '';
    final name = await ask(context, 'New folder', parent.isEmpty ? 'In the library folder' : 'Inside $parent');
    if (name == null || name.trim().isEmpty || !mounted) return;
    try {
      final m = await Pc.I.postJson('/api/mkdir', {'parent': parent, 'name': name});
      final made = m['folder'] as String;
      setState(() {
        _all = [...?_all, made]..sort((a, b) => a.toLowerCase().compareTo(b.toLowerCase()));
        _picked = made;
        _search.text = '';
      });
    } catch (e) {
      if (mounted) toast(context, '$e');
    }
  }

  @override
  Widget build(BuildContext context) {
    final shown = _shown;
    final recent = Prefs.I.recentFolders.toSet();
    final n = widget.count == 1 ? '1 file' : '${widget.count} files';
    return Scaffold(
      appBar: AppBar(title: Text('${widget.copy ? 'Copy' : 'Move'} $n to…')),
      body: Column(children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(12, 4, 12, 8),
          child: TextField(
            controller: _search,
            autofocus: false,
            decoration: const InputDecoration(prefixIcon: Icon(Icons.search), hintText: 'Search folders (every word must match)'),
            onChanged: (_) => setState(() {}),
          ),
        ),
        Expanded(
          child: _error != null
              ? Center(child: Padding(padding: const EdgeInsets.all(24), child: Text(_error!)))
              : _all == null
                  ? const Center(child: CircularProgressIndicator())
                  : ListView.builder(
                      itemCount: shown.length,
                      itemBuilder: (_, i) {
                        final f = shown[i];
                        final depth = '\\'.allMatches(f).length;
                        return ListTile(
                          dense: true,
                          selected: f == _picked,
                          selectedTileColor: tk.accent.withValues(alpha: 0.18),
                          leading: Icon(recent.contains(f) && _search.text.isEmpty ? Icons.history : Icons.folder_outlined, size: 20),
                          title: Text(f.split('\\').last),
                          subtitle: depth == 0 ? null : Text(f.substring(0, f.lastIndexOf('\\')), style: TextStyle(fontSize: 11, color: tk.dim)),
                          onTap: () => setState(() => _picked = f),
                          onLongPress: () => Navigator.pop(context, f),
                        );
                      },
                    ),
        ),
        SafeArea(
          top: false,
          child: Padding(
            padding: const EdgeInsets.all(12),
            child: Row(children: [
              OutlinedButton.icon(onPressed: _all == null ? null : _newFolder, icon: const Icon(Icons.create_new_folder_outlined), label: const Text('New folder')),
              const Spacer(),
              FilledButton(
                onPressed: _picked == null ? null : () => Navigator.pop(context, _picked),
                child: Text(widget.copy ? 'Copy here' : 'Move here'),
              ),
            ]),
          ),
        ),
      ]),
    );
  }
}

/// Average & LQ and its folders (NSFW and Very folders aren't listed: files go into the right one for their rating).
class AveragePicker extends StatefulWidget {
  const AveragePicker({super.key, required this.root, this.rel});
  final String root;
  final String? rel;
  @override
  State<AveragePicker> createState() => _AveragePickerState();
}

class _AveragePickerState extends State<AveragePicker> {
  List<String>? _kids;
  String get _here => widget.rel ?? widget.root;

  @override
  void initState() {
    super.initState();
    Pc.I.getJson('/api/subfolders?rel=${Uri.encodeQueryComponent(_here)}').then((m) {
      if (mounted) setState(() => _kids = (m['folders'] as List).cast<String>());
    }).catchError((Object e) {
      if (mounted) setState(() => _kids = []);
    });
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: Text(_here.split('\\').last)),
      body: Column(children: [
        ListTile(
          leading: const Icon(Icons.low_priority),
          title: Text('Move into ${_here.split('\\').last}'),
          subtitle: Text(_here, style: TextStyle(color: tk.dim, fontSize: 12)),
          tileColor: tk.accent.withValues(alpha: 0.12),
          onTap: () => Navigator.pop(context, _here),
        ),
        Expanded(
          child: _kids == null
              ? const Center(child: CircularProgressIndicator())
              : _kids!.isEmpty
                  ? Center(child: Text('No folders inside.', style: TextStyle(color: tk.dim)))
                  : ListView(children: [
                      for (final k in _kids!)
                        ListTile(
                          leading: const Icon(Icons.folder_outlined),
                          title: Text(k.split('\\').last),
                          trailing: const Icon(Icons.chevron_right),
                          onTap: () async {
                            final r = await Navigator.push<String>(context, MaterialPageRoute(builder: (_) => AveragePicker(root: widget.root, rel: k)));
                            if (r != null && context.mounted) Navigator.pop(context, r);
                          },
                        ),
                    ]),
        ),
      ]),
    );
  }
}

// ---- small shared bits ----

void toast(BuildContext context, String text) {
  ScaffoldMessenger.maybeOf(context)
    ?..hideCurrentSnackBar()
    ..showSnackBar(SnackBar(content: Text(text), behavior: SnackBarBehavior.floating, duration: const Duration(seconds: 4)));
}

Future<bool> confirm(BuildContext context, String title, String text, String yes) async {
  final r = await showDialog<bool>(
    context: context,
    builder: (ctx) => AlertDialog(
      title: Text(title),
      content: Text(text),
      actions: [
        TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancel')),
        FilledButton(onPressed: () => Navigator.pop(ctx, true), child: Text(yes)),
      ],
    ),
  );
  return r ?? false;
}

Future<String?> ask(BuildContext context, String title, String note) async {
  final c = TextEditingController();
  return showDialog<String>(
    context: context,
    builder: (ctx) => AlertDialog(
      title: Text(title),
      content: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
        Text(note, style: TextStyle(color: tk.dim, fontSize: 12)),
        TextField(controller: c, autofocus: true, onSubmitted: (v) => Navigator.pop(ctx, v)),
      ]),
      actions: [
        TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Cancel')),
        FilledButton(onPressed: () => Navigator.pop(ctx, c.text), child: const Text('Make')),
      ],
    ),
  );
}
