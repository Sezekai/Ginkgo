import 'package:material_ui/material_ui.dart';

import 'pc.dart';
import 'theme.dart';

/// Pairing with Ginkgo on the PC: find it on the WiFi (or type its address), then type the code it shows.
class ConnectPage extends StatefulWidget {
  const ConnectPage({super.key, this.first = false});
  final bool first;
  @override
  State<ConnectPage> createState() => _ConnectPageState();
}

class _ConnectPageState extends State<ConnectPage> {
  List<FoundPc> _found = [];
  bool _looking = false;
  FoundPc? _target;
  final _addr = TextEditingController();
  final _code = TextEditingController();
  String? _error;
  bool _pairing = false;

  @override
  void initState() {
    super.initState();
    _look();
  }

  Future<void> _look() async {
    setState(() {
      _looking = true;
      _error = null;
    });
    final f = await Pc.I.discover(wait: const Duration(seconds: 3));
    if (!mounted) return;
    setState(() {
      _found = f;
      _looking = false;
      if (f.length == 1) _target = f.first;
    });
  }

  void _typed() {
    final t = _addr.text.trim();
    if (t.isEmpty) return;
    final parts = t.split(':');
    final port = parts.length > 1 ? int.tryParse(parts[1]) ?? kServerPort : kServerPort;
    setState(() => _target = FoundPc(parts[0], parts[0], port));
  }

  Future<void> _pair() async {
    final t = _target;
    if (t == null) return;
    setState(() {
      _pairing = true;
      _error = null;
    });
    final err = await Pc.I.pair(t.host, t.port, _code.text.replaceAll(RegExp(r'\s'), ''), await Native.deviceName());
    if (!mounted) return;
    setState(() {
      _pairing = false;
      _error = err;
    });
    if (err == null && !widget.first && mounted) Navigator.pop(context);
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        leading: widget.first ? Padding(padding: const EdgeInsets.all(12), child: Image.asset('assets/ginkgo.png')) : null,
        title: const Text('Connect to your PC'),
      ),
      body: ListView(padding: const EdgeInsets.all(16), children: [
        Text('On the PC, open Ginkgo, then Settings › Phone: switch on "Let the Ginkgo phone app connect" and press "Pair a phone". '
            'This phone has to be on the same WiFi (with any VPN off).', style: TextStyle(color: tk.dim)),
        const SizedBox(height: 16),
        Row(children: [
          const Text('PCs on this WiFi', style: TextStyle(fontWeight: FontWeight.w600)),
          const Spacer(),
          if (_looking) const SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2)) else TextButton(onPressed: _look, child: const Text('Look again')),
        ]),
        if (_found.isEmpty && !_looking) Text('None found. Is the phone connection switched on in Ginkgo? You can also type the PC\'s address below.', style: TextStyle(color: tk.dim)),
        for (final f in _found)
          Card(
            color: _target?.host == f.host ? tk.accent.withValues(alpha: 0.25) : tk.field,
            child: ListTile(
              leading: const Icon(Icons.computer),
              title: Text(f.name),
              subtitle: Text('${f.host}:${f.port}'),
              onTap: () => setState(() => _target = f),
            ),
          ),
        const SizedBox(height: 12),
        TextField(
          controller: _addr,
          decoration: const InputDecoration(labelText: 'Or the PC\'s address (shown in Settings › Phone)', hintText: '192.168.0.10'),
          keyboardType: TextInputType.url,
          onSubmitted: (_) => _typed(),
          onChanged: (_) => _typed(),
        ),
        const SizedBox(height: 20),
        if (_target != null) ...[
          Text('Pair with ${_target!.name}', style: const TextStyle(fontWeight: FontWeight.w600)),
          const SizedBox(height: 8),
          TextField(
            controller: _code,
            decoration: const InputDecoration(labelText: 'The 6-digit code on the PC'),
            keyboardType: TextInputType.number,
            style: const TextStyle(fontSize: 22, letterSpacing: 4),
            onSubmitted: (_) => _pair(),
          ),
          const SizedBox(height: 12),
          FilledButton(onPressed: _pairing ? null : _pair, child: Text(_pairing ? 'Pairing…' : 'Pair')),
        ],
        if (_error != null) Padding(padding: const EdgeInsets.only(top: 12), child: Text(_error!, style: const TextStyle(color: Color(0xFFFF8A80)))),
      ]),
    );
  }
}
