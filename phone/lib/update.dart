import 'dart:async';

import 'package:material_ui/material_ui.dart';

import 'core/app_updater.dart';
import 'models.dart';
import 'pc.dart';
import 'prefs.dart';
import 'theme.dart';

/// This build's version (1.0.n, n = the build's number), set when GitHub builds it.
const appVersion = String.fromEnvironment('GINKGO_VERSION', defaultValue: 'dev');

/// The updates kit (app-standards/updates): Ginkgo for Android looks for a newer version a few seconds after it opens and twice a
/// day, asks before downloading (version, size, what's new), downloads with the full progress display and Stop, checks the file,
/// then opens Android's installer.
void setUpUpdates() {
  AppUpdater.setUp(UpdateConfig(appName: 'Ginkgo', repo: 'Sezekai/Ginkgo', current: appVersion));
}

AppUpdater get _u => AppUpdater.I;
Timer? _twiceADay;

/// A few seconds after the app opens, then every 12 hours: says so when there's a newer version.
void checkForUpdatesSoon(BuildContext Function() context) {
  Future<void> look() async {
    await _u.check();
    final ctx = context();
    if (_u.available && ctx.mounted) {
      ScaffoldMessenger.maybeOf(ctx)?.showSnackBar(SnackBar(
        content: Text('Ginkgo ${_u.latest!.version} is out (you have $appVersion).'),
        behavior: SnackBarBehavior.floating,
        duration: const Duration(seconds: 10),
        action: SnackBarAction(label: 'Update', onPressed: () => startUpdate(context())),
      ));
    }
  }

  Timer(const Duration(seconds: 4), look);
  _twiceADay ??= Timer.periodic(const Duration(hours: 12), (_) => look());
}

/// "Updated to X" once, the first time a new version opens.
void sayIfUpdated(BuildContext context) {
  final last = Prefs.I.get<String>('lastVersion', '');
  if (appVersion != 'dev' && last.isNotEmpty && AppUpdater.newer(appVersion, last)) {
    ScaffoldMessenger.maybeOf(context)?.showSnackBar(SnackBar(content: Text('Updated to $appVersion.'), behavior: SnackBarBehavior.floating));
  }
  if (appVersion != 'dev' && last != appVersion) Prefs.I.put('lastVersion', appVersion);
}

void openReleasePage() => Native.openUrl(_u.latest?.page.isNotEmpty == true ? _u.latest!.page : 'https://github.com/${_u.cfg.repo}/releases/latest');

/// The Update button: asks, downloads with progress, then opens Android's installer.
Future<void> startUpdate(BuildContext context) async {
  final r = _u.latest;
  if (r == null || !context.mounted) return;
  if (_u.ready || _u.busy) return _showProgress(context);
  final why = _u.cantUpdate;
  if (why != null) {
    await showDialog<void>(
      context: context,
      builder: (c) => AlertDialog(
        title: const Text('Update Ginkgo by hand'),
        content: Text(why),
        actions: [
          TextButton(onPressed: () => Navigator.pop(c), child: const Text('Close')),
          FilledButton(onPressed: () { Navigator.pop(c); openReleasePage(); }, child: const Text('Open the download page')),
        ],
      ),
    );
    return;
  }
  final notes = r.notes.split('\n').where((l) => l.trim().isNotEmpty).take(10).join('\n');
  final ok = await showDialog<bool>(
    context: context,
    builder: (c) => AlertDialog(
      title: Text('Update to Ginkgo ${r.version}?'),
      content: SingleChildScrollView(
        child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text('You have $appVersion. It downloads from GitHub (${r.size > 0 ? sizeText(r.size) : 'size not known'}) and is checked, then Android\'s installer opens: press Install. '
              'What\'s saved on the phone and the pairing stay as they are.', style: TextStyle(color: tk.dim)),
          if (notes.isNotEmpty) ...[
            const SizedBox(height: 12),
            const Text('What\'s new', style: TextStyle(fontWeight: FontWeight.w600)),
            const SizedBox(height: 4),
            Text(notes, style: TextStyle(fontSize: 12, color: tk.dim)),
          ],
        ]),
      ),
      actions: [
        TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('Later')),
        FilledButton(onPressed: () => Navigator.pop(c, true), child: const Text('Update')),
      ],
    ),
  );
  if (ok != true || !context.mounted) return;
  unawaited(_u.download());
  await _showProgress(context);
}

/// The download with its full progress, then Install.
Future<void> _showProgress(BuildContext context) => showDialog<void>(
      context: context,
      barrierDismissible: false,
      builder: (c) => ListenableBuilder(
        listenable: _u,
        builder: (c, _) {
          final r = _u.latest;
          final f = _u.fraction;
          final left = _u.timeLeft;
          final downloading = _u.phase == UpdatePhase.downloading || _u.phase == UpdatePhase.checking;
          return AlertDialog(
            title: Text(_u.ready ? 'Ginkgo ${r?.version} is ready' : downloading ? 'Downloading Ginkgo ${r?.version}' : 'Update'),
            content: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
              if (downloading || _u.ready) ...[
                LinearProgressIndicator(value: _u.ready ? 1 : f, minHeight: 6, borderRadius: BorderRadius.circular(3)),
                const SizedBox(height: 10),
                Text(_u.ready
                    ? 'Downloaded and checked. Press Install, then Install again in Android\'s window.'
                    : '${f == null ? '' : '${(f * 100).toStringAsFixed(0)}%  ·  '}${sizeText(_u.received)} of ${_u.total > 0 ? sizeText(_u.total) : '?'}  ·  ${sizeText(_u.speed.round())}/s'),
                if (downloading) Text('${clock(_u.elapsed)} so far${left == null ? '' : '  ·  ${clock(left)} left'}', style: TextStyle(color: tk.dim)),
                if (downloading && _u.step.isNotEmpty) Text(_u.step, style: TextStyle(color: tk.dim, fontSize: 12)),
              ],
              if (_u.error != null) Padding(padding: const EdgeInsets.only(top: 8), child: Text(_u.error!, style: const TextStyle(color: Color(0xFFFF8A80)))),
            ]),
            actions: [
              if (downloading) TextButton(onPressed: _u.cancel, child: const Text('Stop')),
              if (!downloading) TextButton(onPressed: () => Navigator.pop(c), child: const Text('Close')),
              if (_u.ready) FilledButton(onPressed: () => _u.install(), child: const Text('Install')),
              if (!downloading && !_u.ready && _u.available) FilledButton(onPressed: () => _u.download(), child: const Text('Try again')),
            ],
          );
        },
      ),
    );
