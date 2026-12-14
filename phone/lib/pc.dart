import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import 'prefs.dart';

const kServerPort = 47831;
const kDiscoveryPort = 47832;
const kDiscoverMessage = 'GINKGO_DISCOVER';

enum PcState { unpaired, offline, connecting, online }

class FoundPc {
  FoundPc(this.name, this.host, this.port);
  final String name, host;
  final int port;
}

class PcError implements Exception {
  PcError(this.message, {this.status});
  final String message;
  final int? status;
  @override
  String toString() => message;
}

/// The phone's link to Ginkgo on the PC: finding it on the WiFi, pairing, and every request.
class Pc extends ChangeNotifier {
  Pc._();
  static final Pc I = Pc._();

  PcState state = PcState.unpaired;
  String? get host => Prefs.I.get<String?>('pc.host', null);
  int get port => Prefs.I.get<int>('pc.port', kServerPort);
  String? get token => Prefs.I.get<String?>('pc.token', null);
  String get pcName => Prefs.I.get<String>('pc.name', 'your PC');
  bool get paired => token != null && host != null;
  bool get online => state == PcState.online;
  String? lastError;

  /// The library's version on the PC: it goes up when files change there (lists are read again).
  final ValueNotifier<int> version = ValueNotifier(0);

  final HttpClient _http = HttpClient()
    ..connectionTimeout = const Duration(seconds: 5)
    ..idleTimeout = const Duration(seconds: 30)
    ..maxConnectionsPerHost = 8;
  Timer? _timer;
  bool _checking = false;

  void start() {
    state = paired ? PcState.offline : PcState.unpaired;
    _timer?.cancel();
    _timer = Timer.periodic(const Duration(seconds: 15), (_) => check());
    check();
  }

  void _set(PcState s) {
    if (s == state) return;
    state = s;
    notifyListeners();
  }

  /// Is the PC there? The remembered address first, then a look on the WiFi in case it changed.
  Future<bool> check() async {
    if (!paired || _checking) return online;
    _checking = true;
    if (state != PcState.online) _set(PcState.connecting);
    try {
      if (await _hello(host!, port)) {
        _set(PcState.online);
        await _status();
        return true;
      }
      for (final f in await discover(wait: const Duration(milliseconds: 1500))) {
        if (await _hello(f.host, f.port)) {
          Prefs.I.put('pc.host', f.host);
          Prefs.I.put('pc.port', f.port);
          _set(PcState.online);
          return true;
        }
      }
      _set(PcState.offline);
      return false;
    } finally {
      _checking = false;
    }
  }

  Future<bool> _hello(String h, int pt) async {
    try {
      final m = await _json('GET', '/api/hello', host: h, port: pt, auth: true, timeout: const Duration(seconds: 4));
      if (m['app'] != 'ginkgo') return false;
      if (m['paired'] == true) {
        lastError = null;
        return true;
      }
      if (h == host) lastError = 'Ginkgo on the PC doesn\'t know this phone any more. Pair again.';
      return false;
    } catch (_) {
      return false;
    }
  }

  Future<void> _status() async {
    try {
      final s = await getJson('/api/status');
      final v = (s['version'] as num?)?.toInt() ?? 0;
      if (v != version.value) version.value = v;
    } catch (_) {}
  }

  /// Asks the WiFi for PCs running Ginkgo with the phone connection on.
  Future<List<FoundPc>> discover({Duration wait = const Duration(seconds: 2)}) async {
    final found = <String, FoundPc>{};
    RawDatagramSocket? sock;
    try {
      sock = await RawDatagramSocket.bind(InternetAddress.anyIPv4, 0);
      sock.broadcastEnabled = true;
      sock.listen((ev) {
        if (ev != RawSocketEvent.read) return;
        final d = sock!.receive();
        if (d == null) return;
        try {
          final m = jsonDecode(utf8.decode(d.data)) as Map;
          if (m['app'] != 'ginkgo') return;
          found[d.address.address] = FoundPc(m['name'] as String? ?? d.address.address, d.address.address, (m['port'] as num).toInt());
        } catch (_) {}
      });
      final msg = utf8.encode(kDiscoverMessage);
      for (var i = 0; i < 3; i++) {
        sock.send(msg, InternetAddress('255.255.255.255'), kDiscoveryPort);
        await Future<void>.delayed(wait ~/ 3);
      }
    } catch (_) {
    } finally {
      sock?.close();
    }
    return found.values.toList();
  }

  /// Returns an error message, or null when paired.
  Future<String?> pair(String h, int pt, String code, String deviceName) async {
    try {
      final m = await _json('POST', '/api/pair', host: h, port: pt, body: {'code': code, 'device': deviceName}, auth: false);
      Prefs.I.put('pc.host', h);
      Prefs.I.put('pc.port', pt);
      Prefs.I.put('pc.token', m['token']);
      Prefs.I.put('pc.name', m['name']);
      lastError = null;
      _set(PcState.online);
      unawaited(_status());
      return null;
    } on PcError catch (e) {
      return e.message;
    } catch (e) {
      return 'Couldn\'t reach Ginkgo at $h:$pt. Is it open on the PC with the phone connection on, and is this phone on the same WiFi (with any VPN off)?';
    }
  }

  void forget() {
    for (final k in ['pc.host', 'pc.port', 'pc.token', 'pc.name']) {
      Prefs.I.put(k, null);
    }
    _set(PcState.unpaired);
  }

  // ------------------------------------------------------------ requests

  Uri uri(String path, {String? host, int? port}) => Uri.parse('http://${host ?? this.host}:${port ?? this.port}$path');
  Map<String, String> get authHeaders => {if (token != null) 'Authorization': 'Bearer $token'};

  Future<HttpClientResponse> _open(String method, String path,
      {Object? body, String? host, int? port, bool auth = true, Duration? timeout}) async {
    final req = await _http.openUrl(method, uri(path, host: host, port: port)).timeout(timeout ?? const Duration(seconds: 8));
    if (auth && token != null) req.headers.set(HttpHeaders.authorizationHeader, 'Bearer $token');
    if (body != null) {
      req.headers.contentType = ContentType.json;
      req.write(jsonEncode(body));
    }
    final res = await req.close().timeout(timeout ?? const Duration(seconds: 60));
    if (res.statusCode == 401 && auth && path != '/api/hello') {
      lastError = 'Ginkgo on the PC doesn\'t know this phone any more. Pair again.';
      _set(PcState.offline);
    }
    return res;
  }

  Future<Map<String, dynamic>> _json(String method, String path,
      {Object? body, String? host, int? port, bool auth = true, Duration? timeout}) async {
    final res = await _open(method, path, body: body, host: host, port: port, auth: auth, timeout: timeout);
    final text = await utf8.decodeStream(res);
    final m = text.isEmpty ? <String, dynamic>{} : (jsonDecode(text) as Map).cast<String, dynamic>();
    if (res.statusCode >= 400) throw PcError(m['error'] as String? ?? 'The PC said ${res.statusCode}', status: res.statusCode);
    return m;
  }

  Future<Map<String, dynamic>> getJson(String path, {Duration? timeout}) => _guard(() => _json('GET', path, timeout: timeout));
  Future<Map<String, dynamic>> postJson(String path, Object body, {Duration? timeout}) =>
      _guard(() => _json('POST', path, body: body, timeout: timeout));

  Future<Uint8List> getBytes(String path, {Duration? timeout}) => _guard(() async {
        final res = await _open('GET', path, timeout: timeout);
        if (res.statusCode >= 400) {
          await res.drain<void>();
          throw PcError('The PC said ${res.statusCode}', status: res.statusCode);
        }
        final b = BytesBuilder(copy: false);
        await for (final c in res) {
          b.add(c);
        }
        return b.takeBytes();
      });

  /// A streamed response, for downloads (the caller reads it and shows the progress).
  Future<HttpClientResponse> stream(String path) => _guard(() => _open('GET', path, timeout: const Duration(seconds: 20)));

  Future<T> _guard<T>(Future<T> Function() f) async {
    if (!paired) throw PcError('Not connected to a PC yet.');
    try {
      return await f();
    } on PcError {
      rethrow;
    } on SocketException {
      _set(PcState.offline);
      throw PcError('Can\'t reach $pcName right now.');
    } on TimeoutException {
      _set(PcState.offline);
      throw PcError('$pcName didn\'t answer in time.');
    } on HttpException {
      _set(PcState.offline);
      throw PcError('The connection to $pcName dropped.');
    }
  }

  /// Polled while the app is open: picks up changes made on the PC.
  Future<void> poll() async {
    if (online) await _status();
  }
}

/// The Android side: the phone's name, and saving into Downloads.
class Native {
  static const channel = MethodChannel('ginkgo/native');

  static Future<String> deviceName() async {
    if (!Platform.isAndroid) return Platform.localHostname;
    try {
      return await channel.invokeMethod<String>('deviceName') ?? 'Android phone';
    } catch (_) {
      return 'Android phone';
    }
  }

  static Future<void> openUrl(String url) async {
    try {
      await channel.invokeMethod<bool>('openUrl', {'url': url});
    } catch (_) {}
  }

  /// Copies a finished download into the phone's Downloads (Download/Ginkgo). Returns where it went.
  static Future<String> saveToDownloads(String path, String name, String mime) async {
    if (!Platform.isAndroid) return path;
    return await channel.invokeMethod<String>('saveToDownloads', {'path': path, 'name': name, 'mime': mime}) ?? 'Downloads';
  }
}
