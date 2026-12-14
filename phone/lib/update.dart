import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';

import 'pc.dart';

/// This build's version (1.0.n, n = the build's number), set when GitHub builds it.
const appVersion = String.fromEnvironment('GINKGO_VERSION', defaultValue: 'dev');
const _versionUrl = 'https://github.com/Sezekai/Ginkgo/releases/download/latest/version.json';
const downloadPage = 'https://github.com/Sezekai/Ginkgo/releases/tag/latest';

/// Whether a newer build is on the Releases page (looked at when the app starts, and on request). The update is installed
/// by hand: the button opens the download page.
class Updates extends ChangeNotifier {
  Updates._();
  static final Updates I = Updates._();

  String? newer;        // the newer build's version, if there is one
  String? notes;
  bool checking = false;
  bool? lastOk;         // null: not looked yet; false: couldn't reach GitHub
  DateTime? lastChecked;

  static List<int> _parts(String v) => v.split('.').map((x) => int.tryParse(x) ?? 0).toList();

  static bool isNewer(String latest, String current) {
    if (current == 'dev') return false;
    final a = _parts(latest), b = _parts(current);
    for (var i = 0; i < 4; i++) {
      final x = i < a.length ? a[i] : 0, y = i < b.length ? b[i] : 0;
      if (x != y) return x > y;
    }
    return false;
  }

  Future<void> check() async {
    if (checking) return;
    checking = true;
    notifyListeners();
    final http = HttpClient()..connectionTimeout = const Duration(seconds: 10);
    try {
      final req = await http.getUrl(Uri.parse('$_versionUrl?t=${DateTime.now().millisecondsSinceEpoch}')).timeout(const Duration(seconds: 15));
      final res = await req.close().timeout(const Duration(seconds: 15));
      if (res.statusCode != 200) throw Exception('${res.statusCode}');
      final m = jsonDecode((await utf8.decodeStream(res)).replaceFirst('﻿', '')) as Map;
      final v = m['version'] as String? ?? '';
      newer = isNewer(v, appVersion) ? v : null;
      notes = m['notes'] as String?;
      lastOk = true;
    } catch (_) {
      lastOk = false;
    } finally {
      http.close(force: true);
      checking = false;
      lastChecked = DateTime.now();
      notifyListeners();
    }
  }

  void openDownloadPage() => Native.openUrl(downloadPage);
}
