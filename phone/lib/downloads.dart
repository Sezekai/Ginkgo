import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';

import 'cache.dart';
import 'models.dart';
import 'pc.dart';

/// One file being copied from the PC into the phone's Downloads.
class Download {
  Download(this.item);
  final Item item;
  int received = 0;
  int total = 0;
  String state = 'waiting'; // waiting, downloading, saving, done, failed
  String? error, savedTo;
  final Stopwatch watch = Stopwatch();
  bool cancelled = false;

  double get fraction => total <= 0 ? 0 : (received / total).clamp(0.0, 1.0);
  Duration get elapsed => watch.elapsed;
  /// Time left at the speed so far (null until there's enough to tell).
  Duration? get left {
    if (received <= 0 || total <= 0 || watch.elapsedMilliseconds < 300) return null;
    final rate = received / watch.elapsedMicroseconds;
    return Duration(microseconds: ((total - received) / rate).round());
  }
  /// Bytes a second.
  double get speed => watch.elapsedMicroseconds == 0 ? 0 : received / (watch.elapsedMicroseconds / 1e6);
  bool get active => state == 'waiting' || state == 'downloading' || state == 'saving';
}

/// Downloads to the phone's Download/Ginkgo folder, one after another, each with its progress.
class Downloads extends ChangeNotifier {
  Downloads._();
  static final Downloads I = Downloads._();

  final List<Download> list = [];
  bool _running = false;
  Timer? _tick;

  int get activeCount => list.where((d) => d.active).length;

  // the whole batch (everything queued since the last time it was idle): bytes, share done, time so far and time left
  final Stopwatch _batch = Stopwatch();
  int _batchTotal = 0, _batchDone = 0;

  ({int received, int total, Duration elapsed, Duration? left, int files}) get overall {
    final el = _batch.elapsed;
    Duration? left;
    if (_batchDone > 0 && el.inMilliseconds > 300) left = Duration(microseconds: (el.inMicroseconds * (_batchTotal - _batchDone) / _batchDone).round());
    return (received: _batchDone, total: _batchTotal, elapsed: el, left: left, files: activeCount);
  }

  void add(List<Item> items) {
    for (final it in items) {
      if (list.any((d) => d.item.id == it.id && d.active)) continue;
      list.insert(0, Download(it));
      _batchTotal += it.size;
      if (!_batch.isRunning) _batch.start();
    }
    if (list.length > 200) list.removeRange(200, list.length);
    notifyListeners();
    _pump();
  }

  void cancel(Download d) {
    d.cancelled = true;
    if (d.state == 'waiting') d.state = 'failed';
    d.error = 'Stopped';
    notifyListeners();
  }

  void clearFinished() {
    list.removeWhere((d) => !d.active);
    notifyListeners();
  }

  Future<void> _pump() async {
    if (_running) return;
    _running = true;
    _tick ??= Timer.periodic(const Duration(milliseconds: 250), (_) {
      if (activeCount > 0) notifyListeners();
    });
    try {
      while (true) {
        final d = list.reversed.where((x) => x.state == 'waiting').firstOrNull;
        if (d == null) break;
        await _one(d);
      }
    } finally {
      _running = false;
      _batch
        ..stop()
        ..reset();
      _batchTotal = _batchDone = 0;
      notifyListeners();
    }
  }

  Future<void> _one(Download d) async {
    d.state = 'downloading';
    d.total = d.item.size;
    d.watch.start();
    notifyListeners();
    final tmp = Cache.I.scratch('${d.item.id}');
    IOSink? sink;
    try {
      final res = await Pc.I.stream('/api/file/${d.item.id}?dl=1');
      if (res.statusCode >= 400) {
        await res.drain<void>();
        throw PcError('The PC said ${res.statusCode}');
      }
      if (res.contentLength > 0) {
        _batchTotal += res.contentLength - d.total;
        d.total = res.contentLength;
      }
      sink = tmp.openWrite();
      await for (final chunk in res) {
        if (d.cancelled) throw PcError('Stopped');
        sink.add(chunk);
        d.received += chunk.length;
        _batchDone += chunk.length;
      }
      await sink.close();
      sink = null;
      d.state = 'saving';
      notifyListeners();
      d.savedTo = await Native.saveToDownloads(tmp.path, d.item.name, _mime(d.item.name));
      d.state = 'done';
    } catch (e) {
      d.state = 'failed';
      d.error = e.toString();
      _batchTotal -= d.total - d.received; // what it won't bring
    } finally {
      d.watch.stop();
      try {
        await sink?.close();
      } catch (_) {}
      try {
        if (await tmp.exists()) await tmp.delete();
      } catch (_) {}
      notifyListeners();
    }
  }

  static String _mime(String name) {
    final e = name.toLowerCase().split('.').last;
    return switch (e) {
      'jpg' || 'jpeg' || 'jfif' => 'image/jpeg',
      'png' => 'image/png',
      'gif' => 'image/gif',
      'webp' => 'image/webp',
      'bmp' => 'image/bmp',
      'avif' => 'image/avif',
      'heic' => 'image/heic',
      'tif' || 'tiff' => 'image/tiff',
      'mp4' || 'm4v' => 'video/mp4',
      'webm' => 'video/webm',
      'mkv' => 'video/x-matroska',
      'mov' => 'video/quicktime',
      'avi' => 'video/x-msvideo',
      'wmv' => 'video/x-ms-wmv',
      _ => 'application/octet-stream',
    };
  }
}

String downloadLine(Download d) {
  switch (d.state) {
    case 'waiting':
      return 'Waiting';
    case 'downloading':
      final l = d.left;
      return '${sizeText(d.received)} of ${sizeText(d.total)}  ·  ${(d.fraction * 100).toStringAsFixed(0)}%  ·  ${clock(d.elapsed)}${l == null ? '' : '  ·  ${clock(l)} left'}  ·  ${sizeText(d.speed.round())}/s';
    case 'saving':
      return 'Saving to Downloads…';
    case 'done':
      return 'Saved to ${d.savedTo ?? 'Downloads'}  ·  ${sizeText(d.total)} in ${clock(d.elapsed)}';
    default:
      return d.error ?? 'Failed';
  }
}

bool get isAndroid => !kIsWeb && Platform.isAndroid;
