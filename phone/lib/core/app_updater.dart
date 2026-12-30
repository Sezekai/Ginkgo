// app_updater.dart: updates the app from inside it, on Windows and Android.
//
// Shared by Sezekai's Flutter apps (copied from app-standards/updates, kit 1.1).
// Keep this file the same in every app; anything app-specific goes in the
// UpdateConfig passed to AppUpdater.setUp.
//
// Windows: asks GitHub for the newest release, downloads <Name>-vX.Y.Z-windows.zip
// next to the app (<AppParent>\.update), checks its size and SHA-256, unzips it,
// checks the new app-info.json, then runs the release's own apply-update.ps1,
// which waits for this copy to close, swaps the App folder (putting the old one
// back if anything fails) and starts the new version. A file the app downloads
// itself has no "from the internet" mark, so Windows doesn't block it.
//
// Android: downloads <Name>-vX.Y.Z-android.apk, checks it, and opens Android's
// installer (MainActivity's "app_updater" channel). The first time, Android asks
// to allow installing apps from this app.
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:archive/archive_io.dart';
import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

class UpdateConfig {
  const UpdateConfig({
    required this.appName,
    required this.repo,
    required this.current,
    this.log,
    this.windowsSuffix = '-windows.zip',
    this.androidSuffix = '-android.apk',
  });

  /// "Docket"
  final String appName;

  /// "Sezekai/docket"
  final String repo;

  /// This copy's version ("1.4.7", or "dev" for a build that never updates).
  final String current;

  /// Where messages go (the app's log).
  final void Function(String message, {bool warn})? log;
  final String windowsSuffix;
  final String androidSuffix;
}

/// One release on GitHub.
class Release {
  Release({required this.version, required this.page, required this.notes, this.asset, this.size = 0, this.sha256, this.published});
  final String version;
  final String page;
  final String notes;

  /// The file for this platform, or null when the release has none.
  final String? asset;
  final int size;
  final String? sha256;
  final DateTime? published;
  String? url;
}

enum UpdatePhase { idle, downloading, checking, ready, installing, failed }

class AppUpdater extends ChangeNotifier {
  AppUpdater._(this.cfg);
  static AppUpdater? _i;
  static AppUpdater get I => _i ?? (throw StateError('AppUpdater.setUp first'));

  /// Call once at start-up.
  static AppUpdater setUp(UpdateConfig cfg) => _i = AppUpdater._(cfg);

  final UpdateConfig cfg;

  /// Tests point this at a local server.
  String api = '';
  String get _api => api.isNotEmpty ? api : 'https://api.github.com/repos/${cfg.repo}/releases/latest';

  // ---- Checking ----
  Release? latest;
  bool checking = false;
  String? checkError;
  DateTime? checkedAt;

  /// A newer release that has this device's file. A release can be out before
  /// one of its files is (an APK whose build had to be run again), and an
  /// update that can't be downloaded yet isn't offered.
  bool get available => latest?.asset != null && newer(latest!.version, cfg.current);

  // ---- Downloading and installing ----
  UpdatePhase phase = UpdatePhase.idle;
  int received = 0;
  int total = 0;
  DateTime? started;
  String step = '';
  String? error;
  String? _readyFile;
  String? _readyVersion;
  bool _cancel = false;
  HttpClient? _http;
  final _speed = <(DateTime, int)>[];

  bool get busy => phase == UpdatePhase.downloading || phase == UpdatePhase.checking || phase == UpdatePhase.installing;
  bool get ready => phase == UpdatePhase.ready && _readyVersion == latest?.version;
  Duration get elapsed => started == null ? Duration.zero : DateTime.now().difference(started!);
  double? get fraction => total > 0 ? (received / total).clamp(0.0, 1.0) : null;

  /// Bytes a second over the last few seconds.
  double get speed {
    if (_speed.length < 2) return 0;
    final a = _speed.first, b = _speed.last;
    final ms = b.$1.difference(a.$1).inMilliseconds;
    return ms <= 0 ? 0 : (b.$2 - a.$2) * 1000 / ms;
  }

  Duration? get timeLeft {
    final s = speed;
    if (total <= 0 || s <= 0) return null;
    return Duration(seconds: ((total - received) / s).round());
  }

  /// Why this copy can't update itself, or null when it can.
  String? get cantUpdate {
    if (cfg.current == 'dev') return 'This is a development build, so it doesn\'t update itself.';
    if (Platform.isAndroid) return null;
    if (!_windows) return 'Updates from inside the app work on Windows and Android.';
    if (!File(p.join(appFolder, 'app-info.json')).existsSync()) {
      return 'This copy wasn\'t installed from a release zip (there\'s no app-info.json beside it), so update it by hand.';
    }
    if (!_canWrite(appParent)) return 'Windows won\'t let ${cfg.appName} write beside its App folder ($appParent), so update it by hand.';
    return null;
  }

  // ---- Where things are (Windows) ----
  /// Tests: act as the Windows app installed in this folder.
  @visibleForTesting
  String? testAppFolder;
  bool get _windows => Platform.isWindows || testAppFolder != null;

  /// The folder the program is in (…\Docket\App).
  String get appFolder => testAppFolder ?? p.dirname(Platform.resolvedExecutable);
  String get appParent => p.dirname(appFolder);
  String get workFolder => p.join(appParent, '.update');
  String get exeName => p.basename(Platform.resolvedExecutable);

  void _log(String m, {bool warn = false}) => cfg.log?.call(m, warn: warn);

  /// Self-test screenshots: show a download part-way through.
  @visibleForTesting
  void showForScreenshot(Release r, {int done = 0, Duration took = const Duration(seconds: 7)}) {
    latest = r;
    checkedAt = DateTime.now();
    phase = UpdatePhase.downloading;
    total = r.size;
    received = done;
    started = DateTime.now().subtract(took);
    _speed
      ..clear()
      ..add((started!, 0))
      ..add((DateTime.now(), done));
    notifyListeners();
  }

  /// Self-test screenshots: back to nothing happening.
  @visibleForTesting
  void resetForScreenshot() {
    latest = null;
    phase = UpdatePhase.idle;
    notifyListeners();
  }

  // ---------------------------------------------------------------- check
  Future<Release?> check() async {
    if (checking) return latest;
    checking = true;
    checkError = null;
    notifyListeners();
    final http = HttpClient()..connectionTimeout = const Duration(seconds: 15);
    try {
      final req = await http.getUrl(Uri.parse(_api));
      req.headers.set(HttpHeaders.acceptHeader, 'application/vnd.github+json');
      req.headers.set(HttpHeaders.userAgentHeader, '${cfg.appName}/${cfg.current}');
      final res = await req.close().timeout(const Duration(seconds: 20));
      final text = await res.transform(utf8.decoder).join();
      if (res.statusCode == 403 || res.statusCode == 429) throw const HttpException('GitHub says to wait a while before asking again');
      if (res.statusCode != 200) throw HttpException('GitHub replied ${res.statusCode}');
      latest = parseRelease(jsonDecode(text) as Map, Platform.isAndroid ? cfg.androidSuffix : cfg.windowsSuffix);
      checkedAt = DateTime.now();
      if (available) {
        _log('${cfg.appName} ${latest!.version} is out (this is ${cfg.current}).');
      } else if (latest!.asset == null && newer(latest!.version, cfg.current)) {
        _log('${cfg.appName} ${latest!.version} is out, but its ${Platform.isAndroid ? 'Android' : 'Windows'} file isn\'t there yet.');
      }
    } catch (e) {
      checkError = e is SocketException ? 'No internet connection' : (e is TimeoutException ? 'GitHub didn\'t answer' : '$e');
    } finally {
      http.close(force: true);
      checking = false;
      notifyListeners();
    }
    return latest;
  }

  static Release parseRelease(Map j, String suffix) {
    final assets = (j['assets'] as List? ?? const []).cast<Map>();
    final a = assets.where((x) => '${x['name']}'.toLowerCase().endsWith(suffix)).firstOrNull;
    final digest = '${a?['digest'] ?? ''}';
    return Release(
      version: '${j['tag_name'] ?? ''}'.replaceFirst(RegExp('^[vV]'), ''),
      page: '${j['html_url'] ?? ''}',
      notes: '${j['body'] ?? ''}'.trim(),
      asset: a?['name'] as String?,
      size: (a?['size'] as num?)?.toInt() ?? 0,
      sha256: digest.startsWith('sha256:') ? digest.substring(7).toLowerCase() : null,
      published: DateTime.tryParse('${j['published_at'] ?? ''}'),
    )..url = a?['browser_download_url'] as String?;
  }

  /// Whether version [a] is newer than [b] ("1.10.0" > "1.9.3").
  static bool newer(String a, String b) {
    if (b == 'dev' || a.isEmpty) return false;
    List<int> parts(String v) => v.split(RegExp(r'[.+-]')).take(3).map((x) => int.tryParse(x) ?? 0).toList();
    final x = parts(a), y = parts(b);
    for (var i = 0; i < 3; i++) {
      final m = i < x.length ? x[i] : 0, n = i < y.length ? y[i] : 0;
      if (m != n) return m > n;
    }
    return false;
  }

  // ------------------------------------------------------------- download
  /// Downloads and checks the newest release. [onProgress] gets (bytes, total).
  /// Returns true when it's ready to install.
  Future<bool> download({void Function(int done, int total)? onProgress}) async {
    final r = latest;
    if (r == null || busy) return false;
    final why = cantUpdate;
    if (why != null) return _fail(why);
    if (r.url == null || r.asset == null) {
      return _fail('Release ${r.version} has no ${Platform.isAndroid ? 'Android' : 'Windows'} download.');
    }
    _cancel = false;
    error = null;
    phase = UpdatePhase.downloading;
    received = 0;
    total = r.size;
    started = DateTime.now();
    _speed.clear();
    step = 'Downloading ${r.asset}';
    notifyListeners();
    try {
      final dir = Platform.isAndroid ? p.join((await getTemporaryDirectory()).path, 'update') : workFolder;
      // A fresh start: whatever an earlier try left behind goes (the app's own files).
      final d = Directory(dir);
      if (d.existsSync()) d.deleteSync(recursive: true);
      d.createSync(recursive: true);
      final file = p.join(dir, r.asset!);
      await _fetch(r.url!, file, r.size, onProgress);
      if (_cancel) return _stopped();

      phase = UpdatePhase.checking;
      step = 'Checking the download';
      notifyListeners();
      final len = File(file).lengthSync();
      if (r.size > 0 && len != r.size) throw Exception('the download is ${_mb(len)} but should be ${_mb(r.size)}, so it\'s incomplete');
      if (r.sha256 != null) {
        final got = (await sha256.bind(File(file).openRead()).first).toString();
        if (got != r.sha256) throw Exception('the download doesn\'t match GitHub\'s fingerprint for it (it was damaged on the way)');
      }
      if (_windows) {
        step = 'Unpacking';
        notifyListeners();
        await _unpack(file, r.version);
        try {
          File(file).deleteSync();
        } catch (_) {}
      }
      _readyFile = file;
      _readyVersion = r.version;
      phase = UpdatePhase.ready;
      step = '${cfg.appName} ${r.version} is ready to install';
      _log('Downloaded and checked ${cfg.appName} ${r.version} (${_mb(len)}) in ${elapsed.inSeconds} s.');
      notifyListeners();
      return true;
    } catch (e) {
      if (_cancel) return _stopped();
      return _fail('The update couldn\'t be downloaded: ${_plain(e)}. Nothing was changed.');
    } finally {
      _http?.close(force: true);
      _http = null;
    }
  }

  void cancel() {
    if (phase != UpdatePhase.downloading && phase != UpdatePhase.checking) return;
    _cancel = true;
    _http?.close(force: true);
  }

  bool _stopped() {
    phase = UpdatePhase.idle;
    step = '';
    _log('Stopped downloading the update.');
    notifyListeners();
    return false;
  }

  bool _fail(String message) {
    phase = UpdatePhase.failed;
    error = message;
    _log(message, warn: true);
    notifyListeners();
    return false;
  }

  void _tick(int done, void Function(int, int)? onProgress) {
    received = done;
    final now = DateTime.now();
    _speed.add((now, done));
    while (_speed.length > 2 && now.difference(_speed.first.$1).inSeconds > 5) {
      _speed.removeAt(0);
    }
    onProgress?.call(done, total);
    notifyListeners();
  }

  Future<void> _fetch(String url, String file, int size, void Function(int, int)? onProgress) async {
    final part = File('$file.part');
    try {
      await _fetchDart(url, part, onProgress);
    } on HandshakeException catch (e) {
      // Windows can trust a certificate that this copy's list doesn't have yet
      // (Media Toolbox 2.4.2): let Windows' own curl.exe fetch it instead.
      if (!Platform.isWindows) rethrow;
      _log('The certificate check failed ($e); downloading with Windows instead.', warn: true);
      await _fetchCurl(url, part, onProgress);
    }
    if (_cancel) return;
    part.renameSync(file);
  }

  Future<void> _fetchDart(String url, File part, void Function(int, int)? onProgress) async {
    _http = HttpClient()
      ..connectionTimeout = const Duration(seconds: 20)
      ..idleTimeout = const Duration(seconds: 30);
    final req = await _http!.getUrl(Uri.parse(url));
    req.headers.set(HttpHeaders.userAgentHeader, '${cfg.appName}/${cfg.current}');
    req.headers.set(HttpHeaders.acceptHeader, 'application/octet-stream');
    final res = await req.close();
    if (res.statusCode != 200) throw HttpException('GitHub replied ${res.statusCode}');
    if (total <= 0 && res.contentLength > 0) total = res.contentLength;
    final sink = part.openWrite();
    var done = 0;
    var lastTick = DateTime.fromMillisecondsSinceEpoch(0);
    try {
      // Stops with an error if nothing arrives for 30 seconds.
      await for (final chunk in res.timeout(const Duration(seconds: 30), onTimeout: (s) {
        s.addError(TimeoutException('nothing has arrived for 30 seconds'));
        s.close();
      })) {
        if (_cancel) break;
        sink.add(chunk);
        done += chunk.length;
        final now = DateTime.now();
        if (now.difference(lastTick).inMilliseconds >= 200) {
          lastTick = now;
          _tick(done, onProgress);
        }
      }
      _tick(done, onProgress);
    } finally {
      await sink.close();
    }
  }

  Future<void> _fetchCurl(String url, File part, void Function(int, int)? onProgress) async {
    final proc = await Process.start('curl.exe', ['-L', '--fail', '--silent', '--show-error', '--ssl-revoke-best-effort', '-A', '${cfg.appName}/${cfg.current}', '-o', part.path, url]);
    final err = StringBuffer();
    proc.stderr.transform(utf8.decoder).listen(err.write);
    final timer = Timer.periodic(const Duration(milliseconds: 300), (_) {
      if (_cancel) proc.kill();
      try {
        _tick(part.existsSync() ? part.lengthSync() : 0, onProgress);
      } catch (_) {}
    });
    final code = await proc.exitCode;
    timer.cancel();
    if (_cancel) return;
    if (code != 0) throw Exception('curl.exe stopped (code $code): ${err.toString().trim()}');
    _tick(part.lengthSync(), onProgress);
  }

  /// Unzips the release into .update\App and checks it.
  Future<void> _unpack(String zipPath, String version) async {
    final out = p.join(workFolder, 'unzipped');
    final input = InputFileStream(zipPath);
    try {
      final zip = ZipDecoder().decodeStream(input);
      var n = 0;
      for (final f in zip.files) {
        if (_cancel) return;
        final name = f.name.replaceAll('\\', '/');
        final dest = p.normalize(p.join(out, name));
        if (!p.isWithin(out, dest)) throw Exception('the download has a file outside its folder ($name)');
        if (!f.isFile) {
          Directory(dest).createSync(recursive: true);
          continue;
        }
        final bytes = f.readBytes();
        if (bytes == null) throw Exception('$name couldn\'t be read from the download');
        if (f.crc32 != null && getCrc32(bytes) != f.crc32) throw Exception('$name is damaged in the download');
        File(dest)
          ..parent.createSync(recursive: true)
          ..writeAsBytesSync(bytes, flush: true);
        if (++n % 20 == 0) await Future<void>.delayed(Duration.zero);
      }
    } finally {
      await input.close();
    }
    // The folder holding app-info.json is the new App folder.
    final info = Directory(out).listSync(recursive: true).whereType<File>().where((f) => p.basename(f.path) == 'app-info.json').toList()
      ..sort((a, b) => a.path.length.compareTo(b.path.length));
    if (info.isEmpty) throw Exception('the download has no app-info.json, so it can\'t be installed from inside the app');
    final newApp = p.dirname(info.first.path);
    final j = jsonDecode(info.first.readAsStringSync()) as Map;
    if ('${j['version']}' != version) throw Exception('the download says it\'s version ${j['version']}, not $version');
    if (!File(p.join(newApp, exeName)).existsSync()) throw Exception('$exeName is missing from the download');
    if (!File(p.join(newApp, 'apply-update.ps1')).existsSync()) throw Exception('apply-update.ps1 is missing from the download');
    Directory(newApp).renameSync(p.join(workFolder, 'App'));
    try {
      Directory(out).deleteSync(recursive: true);
    } catch (_) {}
  }

  // -------------------------------------------------------------- install
  /// Windows: starts the swap and returns; the app must then quit (normally,
  /// so it saves everything) straight away. [restart]: start the new version
  /// afterwards. Android: opens the installer.
  Future<bool> install({bool restart = true, String restartArgs = ''}) async {
    if (!ready) return false;
    error = null;
    if (Platform.isAndroid) return _installApk(_readyFile!);
    try {
      phase = UpdatePhase.installing;
      step = 'Closing to finish the update';
      notifyListeners();
      final staged = p.join(workFolder, 'App');
      final script = p.join(workFolder, 'apply-update.ps1');
      // Run a copy from outside the new folder, which the script moves.
      File(p.join(staged, 'apply-update.ps1')).copySync(script);
      final result = File(p.join(workFolder, 'result.json'));
      if (result.existsSync()) result.deleteSync();
      await Process.start(
        'powershell.exe',
        [
          '-NoProfile', '-NonInteractive', '-ExecutionPolicy', 'Bypass', '-WindowStyle', 'Hidden',
          '-File', script,
          '-Target', appFolder,
          '-Staged', staged,
          '-WaitPid', '$pid',
          if (restart) ...['-Start', exeName],
          if (restart && restartArgs.isNotEmpty) ...['-StartArgs', restartArgs],
          '-Result', result.path,
        ],
        workingDirectory: appParent,
        // Not ProcessStartMode.detached: PowerShell started without a console silently doesn't run
        // (tested on GitHub's Windows machines). It keeps running after this app quits.
        mode: ProcessStartMode.normal,
      );
      _log('Installing ${cfg.appName} $_readyVersion: ${cfg.appName} closes now${restart ? ' and opens again' : ''}.');
      return true;
    } catch (e) {
      return _fail('The update couldn\'t be started: ${_plain(e)}. Nothing was changed.');
    }
  }

  static const _ch = MethodChannel('app_updater');

  Future<bool> _installApk(String file) async {
    try {
      final allowed = await _ch.invokeMethod<bool>('canInstall') ?? false;
      if (!allowed) {
        error = 'Android needs your permission first: turn on "Allow from this source" for ${cfg.appName}, then come back and press Install again.';
        notifyListeners();
        await _ch.invokeMethod('openInstallSettings');
        return false;
      }
      await _ch.invokeMethod('install', {'path': file});
      return true;
    } catch (e) {
      return _fail('Android\'s installer couldn\'t be opened: ${_plain(e)}');
    }
  }

  /// Call about a minute after start-up (Windows). Tidies what an update left behind and
  /// returns what happened to the last update started from this app (null
  /// when nothing happened). Leaves .update alone while an update is downloading
  /// or waiting to be installed: it's tidied next time instead.
  ({bool ok, String message})? finishOnStart() {
    if (!_windows) return null;
    try {
      for (final e in Directory(appParent).listSync()) {
        final n = p.basename(e.path);
        final app = p.basename(appFolder);
        if (e is Directory && (n == '$app.old' || n.startsWith('$app.old-') || n == '$app.failed')) {
          try {
            e.deleteSync(recursive: true); // the old program files, kept until now in case they were needed
          } catch (_) {}
        }
      }
      if (busy || phase == UpdatePhase.ready) return null;
      final work = Directory(workFolder);
      if (!work.existsSync()) return null;
      final res = File(p.join(workFolder, 'result.json'));
      ({bool ok, String message})? out;
      if (res.existsSync()) {
        final j = jsonDecode(res.readAsStringSync().replaceFirst('\uFEFF', '')) as Map;
        out = (ok: j['ok'] == true, message: '${j['message'] ?? ''}');
        _log(out.ok ? 'Update finished: ${out.message}' : 'The last update didn\'t finish: ${out.message}', warn: !out.ok);
      }
      for (final e in work.listSync()) {
        if (p.basename(e.path) == 'update.log') continue;
        try {
          e.deleteSync(recursive: true);
        } catch (_) {}
      }
      return out;
    } catch (e) {
      _log('Couldn\'t tidy up after the last update: $e', warn: true);
      return null;
    }
  }

  static bool _canWrite(String dir) {
    try {
      final f = File(p.join(dir, '.write-test-${DateTime.now().microsecondsSinceEpoch}'));
      f.writeAsStringSync('x');
      f.deleteSync();
      return true;
    } catch (_) {
      return false;
    }
  }

  static String _mb(int b) => '${(b / 1048576).toStringAsFixed(1)} MB';
  static String _plain(Object e) => '$e'.replaceFirst(RegExp(r'^(Exception|HttpException|FileSystemException|SocketException): '), '');
}
