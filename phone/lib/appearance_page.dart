import 'package:material_ui/material_ui.dart';

import 'prefs.dart';
import 'theme.dart';

/// The phone app's own look (separate from the PC's): colours, the grid, the bars and the viewer.
class AppearancePage extends StatelessWidget {
  const AppearancePage({super.key});

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: Prefs.I,
      builder: (context, _) {
        final p = Prefs.I;
        Widget head(String t) => Padding(
              padding: const EdgeInsets.fromLTRB(16, 20, 16, 6),
              child: Text(t.toUpperCase(), style: TextStyle(color: tk.accentSoft, fontSize: 12, fontWeight: FontWeight.w600, letterSpacing: 0.8)),
            );
        Widget choice<T>(String title, T value, Map<T, String> options, ValueChanged<T> set) => ListTile(
              title: Text(title),
              trailing: DropdownButton<T>(
                value: value,
                items: [for (final e in options.entries) DropdownMenuItem(value: e.key, child: Text(e.value))],
                onChanged: (v) {
                  if (v != null) set(v);
                },
              ),
            );
        Widget toggle(String title, String? note, bool value, ValueChanged<bool> set) =>
            SwitchListTile(title: Text(title), subtitle: note == null ? null : Text(note, style: TextStyle(color: tk.dim, fontSize: 12)), value: value, onChanged: set);
        Widget slider(String title, double value, double min, double max, String label, ValueChanged<double> set, {int? divisions}) => Padding(
              padding: const EdgeInsets.fromLTRB(16, 8, 16, 0),
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Row(children: [Expanded(child: Text(title)), Text(label, style: TextStyle(color: tk.dim))]),
                Slider(min: min, max: max, divisions: divisions, value: value.clamp(min, max), onChanged: set),
              ]),
            );
        return Scaffold(
          appBar: AppBar(
            title: const Text('Appearance'),
            actions: [
              TextButton(
                onPressed: () {
                  for (final k in const ['theme', 'accent', 'tileRadius', 'tileGap', 'badges', 'stars', 'textScale', 'navLabels', 'compactBars', 'viewerBlack', 'seekSeconds', 'layout', 'folderShape', 'gifsPlay', 'hideBars', 'tileWidth']) {
                    p.put(k, null);
                  }
                },
                child: const Text('Reset all'),
              ),
            ],
          ),
          body: ListView(padding: const EdgeInsets.only(bottom: 32), children: [
            head('Colours'),
            SizedBox(
              height: 92,
              child: ListView(scrollDirection: Axis.horizontal, padding: const EdgeInsets.symmetric(horizontal: 12), children: [
                for (final e in palettes.entries)
                  GestureDetector(
                    onTap: () => p.theme = e.key,
                    child: Container(
                      width: 92,
                      margin: const EdgeInsets.symmetric(horizontal: 4),
                      decoration: BoxDecoration(
                        color: e.value.bg,
                        borderRadius: BorderRadius.circular(12),
                        border: Border.all(color: p.theme == e.key ? tk.accent : e.value.edge, width: p.theme == e.key ? 3 : 1),
                      ),
                      padding: const EdgeInsets.all(8),
                      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                        Container(height: 14, decoration: BoxDecoration(color: e.value.bar, borderRadius: BorderRadius.circular(4))),
                        const SizedBox(height: 6),
                        Row(children: [
                          Expanded(child: Container(height: 22, color: e.value.field)),
                          const SizedBox(width: 4),
                          Expanded(child: Container(height: 22, color: tk.accent.withValues(alpha: 0.7))),
                        ]),
                        const Spacer(),
                        Text(e.value.name, maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(color: e.value.text, fontSize: 11)),
                      ]),
                    ),
                  ),
              ]),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 12, 16, 0),
              child: Wrap(spacing: 10, runSpacing: 10, children: [
                for (final e in accents.entries)
                  Tooltip(
                    message: e.key,
                    child: GestureDetector(
                      onTap: () => p.accent = e.key,
                      child: Container(
                        width: 36,
                        height: 36,
                        decoration: BoxDecoration(color: e.value, shape: BoxShape.circle, border: Border.all(color: p.accent == e.key ? tk.text : Colors.transparent, width: 3)),
                        child: p.accent == e.key ? const Icon(Icons.check, color: Colors.white, size: 18) : null,
                      ),
                    ),
                  ),
              ]),
            ),
            slider('Text size', p.textScale, 0.85, 1.3, '${(p.textScale * 100).round()}%', (v) => p.textScale = (v * 20).round() / 20, divisions: 9),
            head('Grid'),
            choice('Layout', p.layout, const {'masonry': 'Masonry', 'grid': 'Grid (squares)', 'rows': 'Equal rows'}, (v) => p.layout = v),
            slider('Picture size', p.tileWidth, 60, 420, '${p.tileWidth.round()}', (v) => p.tileWidth = v),
            slider('Rounded corners', p.tileRadius, 0, 20, '${p.tileRadius.round()}', (v) => p.tileRadius = v.roundToDouble(), divisions: 20),
            slider('Gap between pictures', p.tileGap, 0, 12, '${p.tileGap.round()}', (v) => p.tileGap = v.roundToDouble(), divisions: 12),
            choice('Folder covers in Browse', p.folderShape, const {'pc': 'Tall (as on the PC)', 'square': 'Square', 'wide': 'Wide', 'own': 'Each picture\'s shape'}, (v) => p.folderShape = v),
            toggle('Play GIFs in the grid', 'GIFs up to 12 MB play where they are; bigger ones show a still', p.gifsPlay, (v) => p.gifsPlay = v),
            toggle('GIF and video marks', null, p.badges, (v) => p.badges = v),
            toggle('Stars on favourites', 'Not shown in Favourites itself', p.stars, (v) => p.stars = v),
            head('Bars'),
            toggle('Hide the bars while scrolling down', 'They come back when you scroll up', p.hideBars, (v) => p.hideBars = v),
            toggle('Names under the section buttons', null, p.navLabels, (v) => p.navLabels = v),
            toggle('Slimmer bottom bar', null, p.compactBars, (v) => p.compactBars = v),
            head('Viewer'),
            toggle('Black background', 'Off: the theme\'s background', p.viewerBlack, (v) => p.viewerBlack = v),
            choice('Double-tap a video\'s side to skip', p.seekSeconds, const {5: '5 seconds', 10: '10 seconds', 15: '15 seconds', 30: '30 seconds'}, (v) => p.seekSeconds = v),
          ]),
        );
      },
    );
  }
}
