import 'package:material_ui/material_ui.dart';

import 'appearance_page.dart';
import 'cache.dart';
import 'connect.dart';
import 'downloads.dart';
import 'models.dart';
import 'ops.dart';
import 'pc.dart';
import 'prefs.dart';
import 'theme.dart';
import 'core/app_updater.dart';
import 'update.dart';


/// The connection, downloads, what's kept on the phone, and the viewer's settings.
class MorePage extends StatelessWidget {
  const MorePage({super.key});

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('More')),
      body: ListenableBuilder(
        listenable: Listenable.merge([Pc.I, Downloads.I, Cache.I, Prefs.I, AppUpdater.I]),
        builder: (context, _) => ListView(padding: const EdgeInsets.only(bottom: 24), children: [
          _head('PC'),
          ListTile(
            leading: Icon(Pc.I.online ? Icons.computer : Icons.wifi_off, color: Pc.I.online ? tk.accentSoft : tk.dim),
            title: Text(Pc.I.pcName),
            subtitle: Text(switch (Pc.I.state) {
              PcState.online => 'Connected · ${Pc.I.host}:${Pc.I.port}',
              PcState.connecting => 'Looking for it…',
              _ => Pc.I.lastError ?? 'Not connected. Ginkgo has to be open on the PC, with this phone on the same WiFi.',
            }),
            trailing: TextButton(onPressed: () => Pc.I.check(), child: const Text('Check')),
          ),
          ListTile(
            leading: const Icon(Icons.link),
            title: const Text('Pair again or with another PC'),
            onTap: () => Navigator.push(context, MaterialPageRoute(builder: (_) => const ConnectPage())),
          ),
          ListTile(
            leading: const Icon(Icons.link_off),
            title: const Text('Forget this PC'),
            onTap: () async {
              if (await confirm(context, 'Forget ${Pc.I.pcName}?', 'The phone has to pair again to connect. What\'s saved on the phone stays.', 'Forget')) Pc.I.forget();
            },
          ),
          _head('Look'),
          ListTile(
            leading: const Icon(Icons.palette_outlined),
            title: const Text('Appearance'),
            subtitle: const Text('Colours, the grid, the bars and the viewer (the phone\'s own)'),
            trailing: const Icon(Icons.chevron_right),
            onTap: () => Navigator.push(context, MaterialPageRoute(builder: (_) => const AppearancePage())),
          ),
          _head('Downloads'),
          ..._downloads(context),
          _head('Saved on this phone'),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16),
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text('Pictures you look at are kept so they open at once and can be seen offline. When it\'s full, what you saw longest ago goes first.',
                  style: TextStyle(color: tk.dim, fontSize: 13)),
              const SizedBox(height: 10),
              LinearProgressIndicator(value: (Cache.I.totalBytes / Cache.I.capBytes).clamp(0.0, 1.0), minHeight: 6, borderRadius: BorderRadius.circular(3)),
              const SizedBox(height: 6),
              Text('${sizeText(Cache.I.totalBytes)} of ${sizeText(Cache.I.capBytes)}  ·  ${Cache.I.offlineCount} files to see offline'),
              const SizedBox(height: 8),
              Text('Limit: ${sizeText(Prefs.I.cacheMb * 1024 * 1024)}', style: TextStyle(color: tk.dim)),
              Slider(
                min: 0,
                max: _caps.length - 1.0,
                divisions: _caps.length - 1,
                value: _caps.indexWhere((c) => c >= Prefs.I.cacheMb).clamp(0, _caps.length - 1).toDouble(),
                label: sizeText(_caps[_caps.indexWhere((c) => c >= Prefs.I.cacheMb).clamp(0, _caps.length - 1)] * 1024 * 1024),
                onChanged: (v) {
                  Prefs.I.cacheMb = _caps[v.round()];
                  Cache.I.trim();
                },
              ),
              Align(
                alignment: Alignment.centerLeft,
                child: OutlinedButton(
                  onPressed: () async {
                    if (await confirm(context, 'Empty what\'s saved on this phone?', 'Nothing on the PC changes. Pictures load from the PC again as you look at them.', 'Empty')) {
                      await Cache.I.clear();
                    }
                  },
                  child: const Text('Empty it'),
                ),
              ),
            ]),
          ),
          _head('Viewer'),
          ListTile(
            title: const Text('Picture size'),
            subtitle: Text(Prefs.I.picMax == 0 ? 'The original files (slower, take more space)' : 'Fitted to ${Prefs.I.picMax} pixels; sharper ones load when you zoom in'),
            trailing: DropdownButton<int>(
              value: Prefs.I.picMax,
              items: const [
                DropdownMenuItem(value: 1600, child: Text('1600 px')),
                DropdownMenuItem(value: 2560, child: Text('2560 px')),
                DropdownMenuItem(value: 4096, child: Text('4096 px')),
                DropdownMenuItem(value: 0, child: Text('Original')),
              ],
              onChanged: (v) => Prefs.I.picMax = v ?? 2560,
            ),
          ),
          ListTile(
            title: const Text('Slideshow'),
            subtitle: Text('${Prefs.I.slideSeconds.toStringAsFixed(Prefs.I.slideSeconds % 1 == 0 ? 0 : 1)} seconds a picture (videos play to the end)'),
          ),
          Slider(min: 1, max: 30, divisions: 58, value: Prefs.I.slideSeconds.clamp(1, 30), onChanged: (v) => Prefs.I.slideSeconds = v),
          _head('Version'),
          ListTile(
            title: Text('Ginkgo for Android ${appVersion == 'dev' ? '(a build made outside GitHub)' : appVersion}'),
            subtitle: Text(AppUpdater.I.checking
                ? 'Looking for updates…'
                : AppUpdater.I.available
                    ? 'A newer version is out: ${AppUpdater.I.latest!.version}'
                    : AppUpdater.I.checkError != null
                        ? 'Couldn\'t reach GitHub just now.'
                        : AppUpdater.I.checkedAt != null
                            ? 'This is the newest version.'
                            : ''),
          ),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16),
            child: Wrap(spacing: 8, children: [
              if (AppUpdater.I.available)
                FilledButton.icon(
                  onPressed: () => startUpdate(context),
                  icon: const Icon(Icons.system_update),
                  label: Text(AppUpdater.I.ready ? 'Install ${AppUpdater.I.latest!.version}' : AppUpdater.I.busy ? 'Show the download' : 'Update to ${AppUpdater.I.latest!.version}'),
                ),
              OutlinedButton(onPressed: AppUpdater.I.checking ? null : () => AppUpdater.I.check(), child: const Text('Check for updates')),
            ]),
          ),
          const SizedBox(height: 8),
        ]),
      ),
    );
  }

  static const _caps = [256, 512, 1024, 2048, 3072, 5120, 8192, 10240, 16384];

  Widget _head(String t) => Padding(
        padding: const EdgeInsets.fromLTRB(16, 20, 16, 6),
        child: Text(t.toUpperCase(), style: TextStyle(color: tk.accentSoft, fontSize: 12, fontWeight: FontWeight.w600, letterSpacing: 0.8)),
      );

  List<Widget> _downloads(BuildContext context) {
    final list = Downloads.I.list;
    if (list.isEmpty) {
      return [
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 16),
          child: Text('Select files (press and hold) or open one, then Download. They go to the phone\'s Download/Ginkgo folder.', style: TextStyle(color: tk.dim, fontSize: 13)),
        ),
      ];
    }
    final o = Downloads.I.overall;
    return [
      if (o.files > 0)
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text('${o.files} to go  ·  ${sizeText(o.received)} of ${sizeText(o.total)}  ·  ${o.total == 0 ? 0 : (o.received * 100 / o.total).toStringAsFixed(0)}%'
                '  ·  ${clock(o.elapsed)}${o.left == null ? '' : '  ·  ${clock(o.left!)} left'}'),
            const SizedBox(height: 4),
            LinearProgressIndicator(value: o.total == 0 ? null : o.received / o.total, minHeight: 6, borderRadius: BorderRadius.circular(3)),
          ]),
        ),
      for (final d in list.take(60))
        ListTile(
          dense: true,
          leading: Icon(switch (d.state) {
            'done' => Icons.download_done,
            'failed' => Icons.error_outline,
            'waiting' => Icons.schedule,
            _ => Icons.downloading,
          }, color: d.state == 'failed' ? const Color(0xFFFF8A80) : null),
          title: Text(d.item.name, maxLines: 1, overflow: TextOverflow.ellipsis),
          subtitle: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text(downloadLine(d), style: const TextStyle(fontSize: 12)),
            if (d.state == 'downloading') Padding(padding: const EdgeInsets.only(top: 4), child: LinearProgressIndicator(value: d.total > 0 ? d.fraction : null)),
          ]),
          trailing: d.active ? IconButton(icon: const Icon(Icons.close), onPressed: () => Downloads.I.cancel(d)) : null,
        ),
      if (list.any((d) => !d.active)) Align(alignment: Alignment.centerLeft, child: TextButton(onPressed: Downloads.I.clearFinished, child: const Text('Clear finished'))),
    ];
  }
}
