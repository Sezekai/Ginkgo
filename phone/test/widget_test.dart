import 'package:flutter_test/flutter_test.dart';
import 'package:ginkgo/cache.dart';
import 'package:ginkgo/images.dart';
import 'package:ginkgo/lists.dart';
import 'package:ginkgo/main.dart';
import 'package:ginkgo/models.dart';
import 'package:ginkgo/core/app_updater.dart';

Item item(int id, {int w = 100, int h = 100}) => Item({'id': id, 'w': w, 'h': h, 'k': 0, 'l': 0, 'n': 'f$id.jpg', 'f': 'A', 's': 1000});

void main() {
  test('cache names give back the file id', () {
    for (final v in Variant.values) {
      expect(Cache.idOf(cacheName(12345, v)), 12345);
    }
  });

  test('tile shapes stay within what a tile shows', () {
    expect(item(1, w: 100, h: 1000).aspect, 0.4);
    expect(item(1, w: 1000, h: 100).aspect, 3.0);
    expect(item(1, w: 0, h: 0).aspect, 1);
  });

  test('sizes and clocks read well', () {
    expect(sizeText(1536), '2 KB');
    expect(sizeText(5 << 20), '5.0 MB');
    expect(sizeText(3 << 30), '3.0 GB');
    expect(clock(const Duration(seconds: 75)), '1:15');
    expect(clock(const Duration(hours: 1, seconds: 5)), '1:00:05');
  });

  test('a list query asks for the right things', () {
    final q = ListQuery(section: 'browse', folder: r'Art\Set A', reverse: true);
    final u = Uri.parse(q.path(240, 240));
    expect(u.queryParameters['folder'], r'Art\Set A');
    expect(u.queryParameters['rev'], '1');
    expect(u.queryParameters['offset'], '240');
    expect(ListQuery(section: 'home').path(0, 10).contains('rev='), isFalse);
  });

  test('picking a run selects everything between', () {
    final list = [for (var i = 0; i < 10; i++) item(i)];
    final s = Selection.I..clear();
    s.toggle(list[2]);
    s.range(list, list[6]);
    expect(s.picked.keys.toSet(), {2, 3, 4, 5, 6});
    s.toggle(list[4]);
    expect(s.has(4), isFalse);
    s.clear();
    expect(s.active, isFalse);
  });

  test('thumbnail sizes suit the tile', () {
    expect(tierFor(100), Variant.m);
    expect(tierFor(200), Variant.s);
    expect(tierFor(400), Variant.f);
    expect(tierFor(900), Variant.l);
  });

  test('a newer build is told apart from this one', () {
    expect(AppUpdater.newer('1.0.40', '1.0.39'), isTrue);
    expect(AppUpdater.newer('1.0.39', '1.0.39'), isFalse);
    expect(AppUpdater.newer('1.0.100', '1.0.99'), isTrue);
    expect(AppUpdater.newer('1.0.38', '1.0.39'), isFalse);
    expect(AppUpdater.newer('2.0.1', 'dev'), isFalse);
  });
}
