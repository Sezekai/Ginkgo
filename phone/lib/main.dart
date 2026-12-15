import 'dart:async';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import 'cache.dart';
import 'connect.dart';
import 'downloads.dart';
import 'models.dart';
import 'more_page.dart';
import 'pc.dart';
import 'prefs.dart';
import 'section_page.dart';
import 'theme.dart';
import 'update.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  await Prefs.I.load();
  await Cache.I.init();
  // what was seen is kept in memory too, up to a sensible share of the phone's memory
  PaintingBinding.instance.imageCache.maximumSizeBytes = 160 << 20;
  PaintingBinding.instance.imageCache.maximumSize = 2000;
  Pc.I.start();
  SystemChrome.setSystemUIOverlayStyle(const SystemUiOverlayStyle(statusBarColor: Colors.transparent, systemNavigationBarColor: Color(0xFF1C1C20)));
  runApp(const GinkgoApp());
}

/// Whether the top and bottom bars are showing (they slide away while scrolling down).
final barsShown = ValueNotifier<bool>(true);

/// The files picked across the sections (long-press, then tap), as Ctrl+click picks them on the PC.
class Selection extends ChangeNotifier {
  Selection._();
  static final Selection I = Selection._();
  final Map<int, Item> picked = {};
  int? anchor;
  bool get active => picked.isNotEmpty;
  bool has(int id) => picked.containsKey(id);

  void toggle(Item it) {
    if (picked.remove(it.id) == null) picked[it.id] = it;
    anchor = it.id;
    notifyListeners();
  }

  /// Picks everything between the last one picked and this one (in the list given).
  void range(List<Item> list, Item to) {
    final a = list.indexWhere((x) => x.id == anchor);
    final b = list.indexWhere((x) => x.id == to.id);
    if (a < 0 || b < 0) {
      toggle(to);
      return;
    }
    for (var i = a < b ? a : b; i <= (a < b ? b : a); i++) {
      picked[list[i].id] = list[i];
    }
    anchor = to.id;
    notifyListeners();
  }

  void addAll(Iterable<Item> items) {
    for (final it in items) {
      picked[it.id] = it;
    }
    notifyListeners();
  }

  void remove(Iterable<int> ids) {
    for (final id in ids) {
      picked.remove(id);
    }
    notifyListeners();
  }

  void clear() {
    picked.clear();
    anchor = null;
    notifyListeners();
  }
}

class GinkgoApp extends StatefulWidget {
  const GinkgoApp({super.key});
  @override
  State<GinkgoApp> createState() => _GinkgoAppState();
}

class _GinkgoAppState extends State<GinkgoApp> {
  String _look = '';
  String get _now => '${Prefs.I.theme}|${Prefs.I.accent}|${Prefs.I.textScale}|${Prefs.I.compactBars}|${Prefs.I.navLabels}';

  @override
  void initState() {
    super.initState();
    _look = _now;
    // the app's look is made again only when an Appearance setting changed (not for every setting)
    Prefs.I.addListener(() {
      if (_now != _look && mounted) setState(() => _look = _now);
    });
  }

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'Ginkgo',
      debugShowCheckedModeBanner: false,
      theme: ginkgoTheme(),
      builder: (context, child) => MediaQuery(
        data: MediaQuery.of(context).copyWith(textScaler: TextScaler.linear(Prefs.I.textScale)),
        child: child!,
      ),
      home: const Shell(),
    );
  }
}

class Shell extends StatefulWidget {
  const Shell({super.key});
  @override
  State<Shell> createState() => _ShellState();
}

class _ShellState extends State<Shell> with WidgetsBindingObserver {
  int _tab = 0;
  Timer? _poll;
  final _keys = [GlobalKey<SectionPageState>(), GlobalKey<SectionPageState>(), GlobalKey<SectionPageState>()];

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _poll = Timer.periodic(const Duration(seconds: 8), (_) => Pc.I.poll());
    Pc.I.addListener(_changed);
    Updates.I.addListener(_updateFound);
    Future<void>.delayed(const Duration(seconds: 4), Updates.I.check);
  }

  void _changed() {
    if (mounted) setState(() {});
  }

  String? _told;
  void _updateFound() {
    final v = Updates.I.newer;
    if (mounted) setState(() {});
    if (v == null || v == _told || !mounted) return;
    _told = v;
    ScaffoldMessenger.maybeOf(context)?.showSnackBar(SnackBar(
      content: Text('Ginkgo $v is out (you have $appVersion).'),
      behavior: SnackBarBehavior.floating,
      duration: const Duration(seconds: 10),
      action: SnackBarAction(label: 'Update', onPressed: Updates.I.openDownloadPage),
    ));
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState s) {
    if (s == AppLifecycleState.resumed) Pc.I.check();
    if (s == AppLifecycleState.paused) Cache.I.flush();
  }

  @override
  void dispose() {
    _poll?.cancel();
    Pc.I.removeListener(_changed);
    Updates.I.removeListener(_updateFound);
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (!Pc.I.paired) return const ConnectPage(first: true);
    final pages = [
      SectionPage(key: _keys[0], section: 'home'),
      SectionPage(key: _keys[1], section: 'browse'),
      SectionPage(key: _keys[2], section: 'favourites'),
      const MorePage(),
    ];
    return PopScope(
      canPop: false,
      onPopInvokedWithResult: (did, _) {
        if (did) return;
        if (_tab < 3 && _keys[_tab].currentState?.handleBack() == true) return;
        if (Selection.I.active) {
          Selection.I.clear();
          return;
        }
        if (_tab != 0) {
          setState(() => _tab = 0);
          return;
        }
        SystemNavigator.pop();
      },
      child: Scaffold(
        body: IndexedStack(index: _tab, children: pages),
        bottomNavigationBar: ListenableBuilder(
          listenable: Listenable.merge([Downloads.I, barsShown]),
          builder: (_, _) => AnimatedSize(
            duration: const Duration(milliseconds: 200),
            curve: Curves.easeOut,
            child: SizedBox(
              height: barsShown.value || _tab == 3 ? null : 0,
              child: NavigationBar(
            selectedIndex: _tab,
            onDestinationSelected: (i) {
              if (i == _tab && i < 3) {
                _keys[i].currentState?.toTop();
                return;
              }
              barsShown.value = true;
              setState(() => _tab = i);
            },
            destinations: [
              const NavigationDestination(icon: Icon(Icons.home_outlined), selectedIcon: Icon(Icons.home), label: 'Home'),
              const NavigationDestination(icon: Icon(Icons.folder_outlined), selectedIcon: Icon(Icons.folder), label: 'Browse'),
              const NavigationDestination(icon: Icon(Icons.star_outline), selectedIcon: Icon(Icons.star), label: 'Favourites'),
              NavigationDestination(
                icon: Badge(
                  isLabelVisible: Downloads.I.activeCount > 0 || Updates.I.newer != null,
                  label: Text(Downloads.I.activeCount > 0 ? '${Downloads.I.activeCount}' : '1'),
                  child: const Icon(Icons.more_horiz),
                ),
                label: 'More',
              ),
            ],
          ),
            ),
          ),
        ),
      ),
    );
  }
}
