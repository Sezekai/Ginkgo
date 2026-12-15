/// A file as the PC lists it.
class Item {
  Item(this.m)
      : id = (m['id'] as num).toInt(),
        w = (m['w'] as num?)?.toInt() ?? 0,
        h = (m['h'] as num?)?.toInt() ?? 0,
        kind = (m['k'] as num?)?.toInt() ?? 0,
        level = (m['l'] as num?)?.toInt() ?? 0,
        name = m['n'] as String? ?? '',
        folder = m['f'] as String? ?? '',
        size = (m['s'] as num?)?.toInt() ?? 0,
        duration = (m['d'] as num?)?.toDouble() ?? 0,
        modified = (m['t'] as num?)?.toInt() ?? 0,
        fav = m['fav'] as bool? ?? false;

  final Map<String, dynamic> m;
  final int id, w, h, kind, level, size, modified;
  final String name, folder;
  final double duration;
  bool fav;

  bool get isGif => kind == 1;
  bool get isVideo => kind == 2;
  bool get isImage => kind == 0;

  /// Width over height, kept within what a tile can show (as on the PC).
  double get aspect {
    if (w <= 0 || h <= 0) return 1;
    final a = w / h;
    return a.clamp(0.4, 3.0);
  }

  Map<String, dynamic> toJson() => {...m, 'fav': fav};
}

/// A folder in Browse.
class Tile {
  Tile(Map<String, dynamic> m)
      : path = m['path'] as String,
        name = m['name'] as String,
        images = (m['images'] as num).toInt(),
        gifs = (m['gifs'] as num).toInt(),
        videos = (m['videos'] as num).toInt(),
        size = (m['size'] as num).toInt(),
        sub = (m['sub'] as num).toInt(),
        cover = (m['cover'] as num).toInt(),
        cw = (m['cw'] as num?)?.toInt() ?? 0,
        ch = (m['ch'] as num?)?.toInt() ?? 0;
  final String path, name;
  final int images, gifs, videos, size, sub, cover, cw, ch;
  int get files => images + gifs + videos;
}

String sizeText(int b) {
  if (b >= 1 << 30) return '${(b / (1 << 30)).toStringAsFixed(1)} GB';
  if (b >= 1 << 20) return '${(b / (1 << 20)).toStringAsFixed(b >= 100 << 20 ? 0 : 1)} MB';
  return '${(b / 1024).toStringAsFixed(0)} KB';
}

String clock(Duration d) {
  final s = d.inSeconds;
  final h = s ~/ 3600, m = (s % 3600) ~/ 60, ss = s % 60;
  String two(int x) => x.toString().padLeft(2, '0');
  return h > 0 ? '$h:${two(m)}:${two(ss)}' : '$m:${two(ss)}';
}

String levelName(int l) => l == 2 ? 'Very' : l == 1 ? 'NSFW' : 'General';

const sorts = <String, String>{
  'FirstSeen': 'First seen',
  'Modified': 'Modified',
  'Created': 'Created',
  'Taken': 'Date taken',
  'Name': 'Name',
  'Folder': 'Folder',
  'Size': 'File size',
  'Width': 'Width',
  'Height': 'Height',
  'Megapixels': 'Megapixels',
  'Duration': 'Video length',
  'Random': 'Random',
};
