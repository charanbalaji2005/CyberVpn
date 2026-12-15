import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'azure_server.dart';
import 'glass.dart';
import 'oracle_guide.dart';
import 'sign_in.dart';
import 'state.dart';
import 'tunnel_editor.dart';
import 'vpn.dart';
import 'wg_crypto.dart';

export 'glass.dart' show GlassField;

/// A glass bottom sheet shell shared by the sheets below.
Future<T?> showGlassSheet<T>(BuildContext context, WidgetBuilder builder) {
  return showModalBottomSheet<T>(
    context: context,
    isScrollControlled: true,
    useSafeArea: true,
    backgroundColor: Colors.transparent,
    barrierColor: fade(const Color(0xFF040612), .45),
    elevation: 0,
    builder: (ctx) => Padding(
      padding: EdgeInsets.only(bottom: MediaQuery.of(ctx).viewInsets.bottom),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(10, 0, 10, 10),
        child: Center(
          heightFactor: 1,
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 560),
            child: Glass(
              radius: 34,
              blur: 30,
              strength: 1.1,
              tint: Palette.deep,
              padding: const EdgeInsets.fromLTRB(18, 10, 18, 18),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Center(
                    child: Container(
                      width: 40,
                      height: 5,
                      margin: const EdgeInsets.only(bottom: 14),
                      decoration: BoxDecoration(
                        color: fade(Colors.white, .35),
                        borderRadius: BorderRadius.circular(3),
                      ),
                    ),
                  ),
                  Builder(builder: builder),
                ],
              ),
            ),
          ),
        ),
      ),
    ),
  );
}

/// After a config is pasted, don't leave its private key on the clipboard for
/// other apps to read.
Future<void> clearCopiedKey(String pasted) async {
  if (WgCrypto.extractPrivateKey(pasted) == null) return;
  await Clipboard.setData(const ClipboardData(text: ''));
}

const _h2 = TextStyle(fontSize: 21, fontWeight: FontWeight.w700, letterSpacing: -.5, color: Palette.ink);
const _lead = TextStyle(fontSize: 13.5, color: Palette.ink2, height: 1.45);

/// Opens the full WireGuard-style Edit tunnel screen for [s].
Future<void> showServerEditor(BuildContext context, AppState app, Server s) {
  return openTunnelEditor(context, app, server: s);
}

// --------------------------------------------------------------- add server
Future<void> showAddServerSheet(BuildContext context, AppState app) {
  return showGlassSheet<void>(context, (ctx) => HideFromScreenshots(child: _AddServer(app: app)));
}

class _AddServer extends StatefulWidget {
  const _AddServer({required this.app});
  final AppState app;

  @override
  State<_AddServer> createState() => _AddServerState();
}

class _AddServerState extends State<_AddServer> {
  final _conf = WireGuardConfigController();
  final _name = TextEditingController();
  final _country = TextEditingController();
  String? _lastPrivateKey;
  String? _publicKey;
  String? _error;
  bool _saving = false;

  @override
  void initState() {
    super.initState();
    _conf.addListener(_onConfigChanged);
  }

  @override
  void dispose() {
    _conf.removeListener(_onConfigChanged);
    _conf.dispose();
    _name.dispose();
    _country.dispose();
    super.dispose();
  }

  void _onConfigChanged() {
    final priv = WgCrypto.extractPrivateKey(_conf.text);
    final pubChanged = priv != _lastPrivateKey;
    final derived = pubChanged
        ? (priv == null ? null : WgCrypto.publicKeyFromPrivate(priv))
        : _publicKey;
    _lastPrivateKey = priv;
    if (derived != _publicKey || _error != null) {
      setState(() {
        _publicKey = derived;
        _error = null;
      });
    }
  }

  void _took(String text) {
    final trimmed = text.trim();
    _conf.value = TextEditingValue(
      text: trimmed,
      selection: TextSelection.collapsed(offset: trimmed.length),
    );
    setState(() {
      _error = null;
      final korea = AzureServer.matches(trimmed);
      if (_name.text.trim().isEmpty) _name.text = korea ? AzureServer.name : 'Oracle Cloud';
      if (korea && _country.text.trim().isEmpty) _country.text = AzureServer.country;
    });
  }

  Future<void> _paste() async {
    final data = await Clipboard.getData(Clipboard.kTextPlain);
    final t = data?.text ?? '';
    if (t.trim().isEmpty) {
      setState(() => _error = 'The clipboard is empty.');
      return;
    }
    _took(t);
    await clearCopiedKey(t);
  }

  Future<void> _file() async {
    try {
      final t = await Vpn.pickConfigFile();
      if (t != null) _took(t);
    } catch (e) {
      setState(() => _error = errorText(e));
    }
  }

  void _openServerSignIn() {
    final nav = Navigator.of(context);
    nav.pop();
    showServerSignIn(nav.context, widget.app);
  }

  void _openKorea() {
    final nav = Navigator.of(context);
    nav.pop();
    openTunnelEditor(
      nav.context,
      widget.app,
      preset: Server(
        id: '',
        name: AzureServer.name,
        country: AzureServer.country,
        config: AzureServer.template,
      ),
    );
  }

  void _openNewTunnel() {
    final nav = Navigator.of(context);
    nav.pop();
    openTunnelEditor(nav.context, widget.app);
  }

  Future<void> _save() async {
    setState(() {
      _saving = true;
      _error = null;
    });
    final err = await widget.app.addServer(_name.text, _conf.text, country: _country.text);
    if (!mounted) return;
    if (err != null) {
      setState(() {
        _saving = false;
        _error = err;
      });
      return;
    }
    showGlassToast(context, 'Server added. Tap the orb to connect.', tint: Palette.ok);
    Navigator.of(context).pop();
  }

  @override
  Widget build(BuildContext context) {
    return SingleChildScrollView(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          const Text('Add a server', style: _h2),
          const SizedBox(height: 6),
          const Text(
            'Use the client .conf from your VM (generate_server_config.sh), '
            'or create a tunnel with a new Curve25519 keypair.',
            style: _lead,
          ),
          const SizedBox(height: 14),
          Wrap(
            alignment: WrapAlignment.center,
            spacing: 8,
            runSpacing: 8,
            children: [
              GlassButton(label: 'Connect with Google', icon: Icons.login_rounded, dense: true, onTap: _openServerSignIn),
              GlassButton(label: AzureServer.name, icon: Icons.dns_outlined, dense: true, onTap: _openKorea),
              GlassButton(label: 'Import .conf', icon: Icons.file_open_outlined, dense: true, onTap: _file),
              GlassButton(label: 'Paste', icon: Icons.content_paste_rounded, dense: true, onTap: _paste),
              GlassButton(label: 'New tunnel', icon: Icons.vpn_key_outlined, dense: true, onTap: _openNewTunnel),
            ],
          ),
          const SizedBox(height: 12),
          GlassField(
            controller: _conf,
            label: 'WireGuard config',
            hint: '[Interface]\nPrivateKey = …\nAddress = 10.8.0.2/32\n\n[Peer]\nPublicKey = …\nEndpoint = 152.67.x.x:51820\nAllowedIPs = 0.0.0.0/0',
            minLines: 5,
            maxLines: 9,
            mono: true,
          ),
          if (_publicKey != null) ...[
            const SizedBox(height: 10),
            Container(
              padding: const EdgeInsets.fromLTRB(12, 6, 4, 6),
              decoration: BoxDecoration(
                color: fade(Colors.black, .22),
                borderRadius: BorderRadius.circular(14),
                border: Border.all(color: fade(Colors.white, .10)),
              ),
              child: Row(
                children: [
                  const Text('Public key: ', style: TextStyle(fontSize: 12, color: Palette.ink3, fontWeight: FontWeight.w600)),
                  Expanded(
                    child: Text(
                      _publicKey!,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(fontFamily: 'monospace', fontSize: 12, color: Palette.ink),
                    ),
                  ),
                  IconButton(
                    tooltip: 'Copy public key',
                    visualDensity: VisualDensity.compact,
                    icon: const Icon(Icons.copy_rounded, size: 16, color: Palette.ink2),
                    onPressed: () async {
                      await Clipboard.setData(ClipboardData(text: _publicKey!));
                      if (context.mounted) showGlassToast(context, 'Public key copied.', tint: Palette.ok);
                    },
                  ),
                ],
              ),
            ),
          ],
          const SizedBox(height: 10),
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Expanded(flex: 3, child: GlassField(controller: _name, label: 'Name', hint: 'Oracle · Mumbai')),
              const SizedBox(width: 10),
              Expanded(flex: 2, child: GlassField(controller: _country, label: 'Country (auto)', hint: 'IN')),
            ],
          ),
          if (_error != null) ...[
            const SizedBox(height: 10),
            Text(_error!, style: const TextStyle(color: Color(0xFFFFB3C4), fontSize: 13, height: 1.4)),
          ],
          const SizedBox(height: 14),
          Row(
            children: [
              Expanded(
                child: Pressable(
                  onTap: () {
                    final nav = Navigator.of(context);
                    nav.pop();
                    nav.push(MaterialPageRoute<void>(builder: (_) => const OracleGuideScreen()));
                  },
                  child: const Text('No server yet? Cloud setup →',
                      style: TextStyle(color: Palette.cyan, fontSize: 13, fontWeight: FontWeight.w600)),
                ),
              ),
              GlassButton(
                label: _saving ? 'Checking…' : 'Add server',
                tint: Palette.blue,
                onTap: _saving ? null : _save,
              ),
            ],
          ),
        ],
      ),
    );
  }
}
