import 'dart:async';
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';

import 'cache.dart';
import 'pc.dart';
import 'prefs.dart';

/// Which version of a file to show: a thumbnail tier (m 112 px, s 192, f 320, l up to 1280), the picture fitted to the phone's
/// screen, or the original file.
enum Variant { m, s, f, l, pic, zoom, orig }

String cacheName(int id, Variant v) => switch (v) {
      Variant.pic => 'p_$id',
      Variant.zoom => 'z_$id',
      Variant.orig => 'o_$id',
      _ => 't${v.name}_$id',
    };

String pathFor(int id, Variant v) => switch (v) {
      Variant.pic => '/api/pic/$id?max=${Prefs.I.picMax > 0 ? Prefs.I.picMax : 8192}',
      Variant.zoom => '/api/pic/$id?max=4096',
      Variant.orig => '/api/file/$id',
      _ => '/api/thumb/$id?t=${v.name}',
    };

/// The bytes of a file's picture: from the phone's cache when it's there, else from the PC (and then kept).
Future<Uint8List> loadBytes(int id, Variant v) async {
  final name = cacheName(id, v);
  final hit = await Cache.I.read(name);
  if (hit != null) return hit;
  final b = await Pc.I.getBytes(pathFor(id, v), timeout: v == Variant.orig ? const Duration(minutes: 5) : null);
  unawaited(Cache.I.write(name, b));
  return b;
}

/// Offline: the best version this phone has of a file (null when none).
Variant? bestCached(int id, {bool big = true}) {
  final order = big ? [Variant.orig, Variant.zoom, Variant.pic, Variant.l, Variant.f, Variant.s, Variant.m] : [Variant.f, Variant.s, Variant.m, Variant.l, Variant.pic];
  for (final v in order) {
    if (Cache.I.has(cacheName(id, v))) return v;
  }
  return null;
}

/// The tier that suits a tile this many pixels wide.
Variant tierFor(double px) => px <= 130 ? Variant.m : px <= 220 ? Variant.s : px <= 520 ? Variant.f : Variant.l;

/// A file's picture as Flutter loads images: from the cache or the PC, with GIFs animated.
@immutable
class GinkgoImage extends ImageProvider<GinkgoImage> {
  const GinkgoImage(this.id, this.variant, {this.fallback});
  final int id;
  final Variant variant;
  /// Offline or when the PC can't send it: another version to show instead.
  final Variant? fallback;

  @override
  Future<GinkgoImage> obtainKey(ImageConfiguration configuration) => SynchronousFuture(this);

  @override
  ImageStreamCompleter loadImage(GinkgoImage key, ImageDecoderCallback decode) {
    return MultiFrameImageStreamCompleter(
      codec: _load(decode),
      scale: 1,
      debugLabel: 'ginkgo $id ${variant.name}',
    );
  }

  Future<ui.Codec> _load(ImageDecoderCallback decode) async {
    Uint8List bytes;
    try {
      if (!Pc.I.online && !Cache.I.has(cacheName(id, variant)) && fallback != null && Cache.I.has(cacheName(id, fallback!))) {
        bytes = (await Cache.I.read(cacheName(id, fallback!)))!;
      } else {
        bytes = await loadBytes(id, variant);
      }
    } catch (e) {
      final fb = fallback ?? bestCached(id, big: variant.index >= Variant.l.index);
      final b = fb == null ? null : await Cache.I.read(cacheName(id, fb));
      if (b == null) rethrow;
      bytes = b;
    }
    final buf = await ui.ImmutableBuffer.fromUint8List(bytes);
    return decode(buf);
  }

  @override
  bool operator ==(Object other) => other is GinkgoImage && other.id == id && other.variant == variant;
  @override
  int get hashCode => Object.hash(id, variant);
}
