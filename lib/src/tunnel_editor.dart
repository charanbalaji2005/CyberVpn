import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'background.dart';
import 'glass.dart';
import 'servers.dart' show clearCopiedKey;
import 'sign_in.dart' show HideFromScreenshots;
import 'state.dart';
import 'vpn.dart';
import 'wg_crypto.dart';

/// Opens the full "Edit tunnel" screen for an existing [server], or creates a
/// new tunnel (seeded with a fresh Curve25519 keypair when [server] is null).
Future<void> openTunnelEditor(
  BuildContext context,
  AppState app, {
  Server? server,
  Server? preset,
}) {
  return Navigator.of(context).push(
    MaterialPageRoute<void>(
      builder: (_) => HideFromScreenshots(
        child: TunnelEditorScreen(app: app, server: server, preset: preset),
      ),
    ),
  );
}

/// TextEditingController with live WireGuard INI syntax highlighting.
class WireGuardConfigController extends TextEditingController {
  WireGuardConfigController({super.text});

  static const _sectionStyle = TextStyle(
    color: Palette.cyan,
    fontWeight: FontWeight.w700,
  );
  static const _keyStyle = TextStyle(
    color: Color(0xFFD09CFF),
    fontWeight: FontWeight.w700,
  );
  static const _opStyle = TextStyle(color: Palette.ink2);
  static const _valueStyle = TextStyle(color: Color(0xFFFFDDA1));
  static const _commentStyle = TextStyle(
    color: Palette.ink3,
    fontStyle: FontStyle.italic,
  );

  @override
  TextSpan buildTextSpan({
    required BuildContext context,
    TextStyle? style,
    required bool withComposing,
  }) {
    final segments = tokenize(text, baseStyle: style);
    final composing = value.composing;
    if (!withComposing || !composing.isValid) {
      return TextSpan(style: style, children: segments);
    }
    return TextSpan(
      style: style,
      children: _applyComposingUnderline(segments, composing),
    );
  }

  /// Splits WireGuard INI [source] into styled [TextSpan] segments while
  /// preserving every character verbatim (`span.toPlainText() == source`).
  static List<TextSpan> tokenize(String source, {TextStyle? baseStyle}) {
    if (source.isEmpty) return const <TextSpan>[];
    final out = <TextSpan>[];
    var pos = 0;

    while (pos < source.length) {
      final nl = source.indexOf('\n', pos);
      final lineEnd = nl < 0 ? source.length : nl;
      final line = source.substring(pos, lineEnd);

      _tokenizeLine(line, out, baseStyle);
      if (nl >= 0) {
        out.add(TextSpan(text: '\n', style: baseStyle));
        pos = nl + 1;
      } else {
        break;
      }
    }
    return out;
  }

  static void _tokenizeLine(String line, List<TextSpan> out, TextStyle? base) {
    if (line.isEmpty) return;
    final hash = line.indexOf('#');
    final code = hash < 0 ? line : line.substring(0, hash);
    final comment = hash < 0 ? '' : line.substring(hash);

    final trimmed = code.trim();
    if (trimmed.startsWith('[') && trimmed.endsWith(']')) {
      out.add(TextSpan(text: code, style: _merge(base, _sectionStyle)));
    } else {
      final eq = code.indexOf('=');
      if (eq >= 0) {
        if (eq > 0) {
          out.add(TextSpan(text: code.substring(0, eq), style: _merge(base, _keyStyle)));
        }
        out.add(TextSpan(text: '=', style: _merge(base, _opStyle)));
        if (eq + 1 < code.length) {
          out.add(TextSpan(text: code.substring(eq + 1), style: _merge(base, _valueStyle)));
        }
      } else if (code.isNotEmpty) {
        out.add(TextSpan(text: code, style: base));
      }
    }

    if (comment.isNotEmpty) {
      out.add(TextSpan(text: comment, style: _merge(base, _commentStyle)));
    }
  }

  static TextStyle _merge(TextStyle? base, TextStyle overlay) =>
      base == null ? overlay : base.merge(overlay);

  static List<TextSpan> _applyComposingUnderline(
    List<TextSpan> segments,
    TextRange composing,
  ) {
    final out = <TextSpan>[];
    var offset = 0;
    for (final span in segments) {
      final segText = span.text ?? '';
      final segStart = offset;
      final segEnd = offset + segText.length;
      offset = segEnd;

      if (segEnd <= composing.start || segStart >= composing.end) {
        out.add(span);
        continue;
      }
      final localStart = (composing.start - segStart).clamp(0, segText.length);
      final localEnd = (composing.end - segStart).clamp(0, segText.length);

      if (localStart > 0) {
        out.add(TextSpan(text: segText.substring(0, localStart), style: span.style));
      }
      if (localEnd > localStart) {
        final composedStyle = (span.style ?? const TextStyle())
            .merge(const TextStyle(decoration: TextDecoration.underline));
        out.add(TextSpan(text: segText.substring(localStart, localEnd), style: composedStyle));
      }
      if (localEnd < segText.length) {
        out.add(TextSpan(text: segText.substring(localEnd), style: span.style));
      }
    }
    return out;
  }
}

/// WireGuard-style tunnel editor: Name, live derived Public key, keypair
/// generator, and syntax-highlighted `[Interface]` / `[Peer]` config editor.
class TunnelEditorScreen extends StatefulWidget {
  const TunnelEditorScreen({super.key, required this.app, this.server, this.preset});

  final AppState app;
  final Server? server;

  /// Starting values for a new tunnel. Ignored when editing [server].
  final Server? preset;

  @override
  State<TunnelEditorScreen> createState() => _TunnelEditorScreenState();
}

class _TunnelEditorScreenState extends State<TunnelEditorScreen> {
  late final TextEditingController _name;
  late final TextEditingController _country;
  late final WireGuardConfigController _conf;

  String? _lastPrivateKey;
  String? _publicKey;
  String? _error;
  bool _saving = false;

  bool get _isEditing => widget.server != null;

  @override
  void initState() {
    super.initState();
    final s = widget.server ?? widget.preset;
    _name = TextEditingController(text: s?.name ?? '');
    _country = TextEditingController(text: s?.country ?? '');

    final initialText = s != null
        ? s.config.trimRight()
        : '[Interface]\nPrivateKey = ${WgCrypto.generateKeyPair().privateKey}\n';

    _conf = WireGuardConfigController(text: initialText);
    _lastPrivateKey = WgCrypto.extractPrivateKey(initialText);
    _publicKey = _lastPrivateKey == null ? null : WgCrypto.publicKeyFromPrivate(_lastPrivateKey!);
    _conf.addListener(_onConfigChanged);
  }

  @override
  void dispose() {
    _conf.removeListener(_onConfigChanged);
    _name.dispose();
    _country.dispose();
    _conf.dispose();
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

  void _generateKeyPair() {
    final pair = WgCrypto.generateKeyPair();
    final updated = WgCrypto.withPrivateKey(_conf.text, pair.privateKey);
    _conf.value = TextEditingValue(
      text: updated,
      selection: TextSelection.collapsed(offset: updated.length),
    );
    showGlassToast(context, 'Generated new Curve25519 keypair.', tint: Palette.ok);
  }

  void _insertTemplate() {
    final updated = WgCrypto.insertMissingTemplate(_conf.text);
    _conf.value = TextEditingValue(
      text: updated,
      selection: TextSelection.collapsed(offset: updated.length),
    );
  }

  Future<void> _copyPublicKey() async {
    final pub = _publicKey;
    if (pub == null) return;
    await Clipboard.setData(ClipboardData(text: pub));
    if (mounted) showGlassToast(context, 'Public key copied.', tint: Palette.ok);
  }

  Future<void> _pasteConfig() async {
    final data = await Clipboard.getData(Clipboard.kTextPlain);
    final t = data?.text ?? '';
    if (t.trim().isEmpty) {
      setState(() => _error = 'The clipboard is empty.');
      return;
    }
    final trimmed = t.trim();
    _conf.value = TextEditingValue(
      text: trimmed,
      selection: TextSelection.collapsed(offset: trimmed.length),
    );
    await clearCopiedKey(trimmed);
  }

  Future<void> _pickFile() async {
    try {
      final t = await Vpn.pickConfigFile();
      if (t != null) {
        final trimmed = t.trim();
        _conf.value = TextEditingValue(
          text: trimmed,
          selection: TextSelection.collapsed(offset: trimmed.length),
        );
      }
    } catch (e) {
      setState(() => _error = errorText(e));
    }
  }

  Future<void> _save() async {
    final name = _name.text.trim();
    if (_isEditing && name.isEmpty) {
      setState(() => _error = 'Enter a tunnel name.');
      return;
    }

    setState(() {
      _saving = true;
      _error = null;
    });

    final s = widget.server;
    if (s == null) {
      final effectiveName = name.isEmpty ? 'CyberVpn' : name;
      final err = await widget.app.addServer(
        effectiveName,
        _conf.text,
        country: _country.text,
      );
      if (!mounted) return;
      if (err != null) {
        setState(() {
          _saving = false;
          _error = err;
        });
        return;
      }
      showGlassToast(context, 'Tunnel added. Tap the orb to connect.', tint: Palette.ok);
      Navigator.of(context).pop();
      return;
    }

    final configChanged = _conf.text.replaceAll('\r\n', '\n').trim() != s.config.trim();
    final err = await widget.app.editServer(
      s.id,
      name: name,
      country: _country.text,
      config: _conf.text,
    );
    if (!mounted) return;
    if (err != null) {
      setState(() {
        _saving = false;
        _error = err;
      });
      return;
    }

    final isLive = s.id == widget.app.activeId && widget.app.status.up;
    showGlassToast(
      context,
      isLive && configChanged
          ? 'Tunnel saved. Reconnect to apply config changes.'
          : 'Tunnel saved.',
      tint: isLive && configChanged ? Palette.warn : Palette.ok,
    );
    Navigator.of(context).pop();
  }

  Future<void> _remove() async {
    final s = widget.server;
    if (s == null) return;
    final note = await widget.app.removeServer(s.id);
    if (!mounted) return;
    if (note != null) showGlassToast(context, note.text, tint: Palette.warn);
    if (widget.app.find(s.id) != null) return;
    if (note == null) showGlassToast(context, 'Tunnel removed.');
    Navigator.of(context).pop();
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: Palette.night,
      body: Stack(
        children: [
          const Positioned.fill(child: LiquidBackground()),
          SafeArea(
            child: Center(
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 620),
                child: Column(
                  children: [
                    Padding(
                      padding: const EdgeInsets.fromLTRB(16, 8, 16, 4),
                      child: Row(
                        children: [
                          GlassIconButton(
                            icon: Icons.arrow_back_rounded,
                            tooltip: 'Back',
                            onTap: () => Navigator.of(context).maybePop(),
                          ),
                          Expanded(
                            child: Text(
                              _isEditing ? 'Edit tunnel' : 'New tunnel',
                              textAlign: TextAlign.center,
                              style: const TextStyle(
                                fontSize: 19,
                                fontWeight: FontWeight.w800,
                                color: Palette.ink,
                              ),
                            ),
                          ),
                          const SizedBox(width: 42),
                        ],
                      ),
                    ),
                    Expanded(
                      child: ListView(
                        padding: const EdgeInsets.fromLTRB(16, 10, 16, 12),
                        children: [
                          Glass(
                            radius: 26,
                            padding: const EdgeInsets.all(16),
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.stretch,
                              children: [
                                Row(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    Expanded(
                                      flex: 3,
                                      child: GlassField(
                                        controller: _name,
                                        label: 'Name',
                                        hint: 'CyberVpn',
                                      ),
                                    ),
                                    const SizedBox(width: 10),
                                    Expanded(
                                      flex: 2,
                                      child: GlassField(
                                        controller: _country,
                                        label: 'Country',
                                        hint: 'IN',
                                      ),
                                    ),
                                  ],
                                ),
                                const SizedBox(height: 12),
                                _PublicKeyBox(
                                  publicKey: _publicKey,
                                  onCopy: _copyPublicKey,
                                  onGenerate: _generateKeyPair,
                                ),
                                const SizedBox(height: 14),
                                Wrap(
                                  spacing: 8,
                                  runSpacing: 8,
                                  children: [
                                    GlassButton(
                                      label: 'New key',
                                      icon: Icons.vpn_key_outlined,
                                      dense: true,
                                      onTap: _generateKeyPair,
                                    ),
                                    GlassButton(
                                      label: 'Template',
                                      icon: Icons.auto_fix_high_outlined,
                                      dense: true,
                                      onTap: _insertTemplate,
                                    ),
                                    GlassButton(
                                      label: 'Import .conf',
                                      icon: Icons.file_open_outlined,
                                      dense: true,
                                      onTap: _pickFile,
                                    ),
                                    GlassButton(
                                      label: 'Paste',
                                      icon: Icons.content_paste_rounded,
                                      dense: true,
                                      onTap: _pasteConfig,
                                    ),
                                  ],
                                ),
                                const SizedBox(height: 12),
                                GlassField(
                                  controller: _conf,
                                  label: 'Tunnel config',
                                  hint: '[Interface]\nPrivateKey = …\nAddress = 10.8.0.2/32\n\n[Peer]\nPublicKey = …\nEndpoint = 152.67.x.x:51820\nAllowedIPs = 0.0.0.0/0, ::/0',
                                  minLines: 7,
                                  maxLines: 16,
                                  mono: true,
                                ),
                              ],
                            ),
                          ),
                        ],
                      ),
                    ),
                    Padding(
                      padding: const EdgeInsets.fromLTRB(16, 4, 16, 14),
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          if (_error != null) ...[
                            Padding(
                              padding: const EdgeInsets.only(left: 4, bottom: 8),
                              child: Text(
                                _error!,
                                style: const TextStyle(
                                  color: Color(0xFFFFB3C4),
                                  fontSize: 13,
                                  height: 1.4,
                                ),
                              ),
                            ),
                          ],
                          Row(
                            children: [
                              if (_isEditing)
                                GlassButton(
                                  label: 'Remove',
                                  icon: Icons.delete_outline_rounded,
                                  dense: true,
                                  tint: Palette.bad,
                                  onTap: _saving ? null : _remove,
                                ),
                              const Spacer(),
                              GlassButton(
                                label: _saving ? 'Checking…' : 'Save',
                                icon: Icons.check_rounded,
                                tint: Palette.blue,
                                onTap: _saving ? null : _save,
                              ),
                            ],
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _PublicKeyBox extends StatelessWidget {
  const _PublicKeyBox({
    required this.publicKey,
    required this.onCopy,
    required this.onGenerate,
  });

  final String? publicKey;
  final VoidCallback onCopy;
  final VoidCallback onGenerate;

  @override
  Widget build(BuildContext context) {
    final key = publicKey;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const Padding(
          padding: EdgeInsets.only(left: 4, bottom: 6),
          child: Text(
            'Public key',
            style: TextStyle(fontSize: 12, color: Palette.ink3, fontWeight: FontWeight.w600),
          ),
        ),
        Container(
          padding: const EdgeInsets.fromLTRB(14, 6, 6, 6),
          decoration: BoxDecoration(
            color: fade(Colors.black, .24),
            borderRadius: BorderRadius.circular(16),
            border: Border.all(color: fade(Colors.white, .12)),
          ),
          child: Row(
            children: [
              Expanded(
                child: key != null
                    ? SelectableText(
                        key,
                        style: const TextStyle(
                          fontFamily: 'monospace',
                          fontSize: 12.5,
                          color: Palette.ink,
                        ),
                      )
                    : Text(
                        'Enter or generate a valid PrivateKey',
                        style: TextStyle(
                          fontSize: 12.5,
                          color: fade(Palette.ink, .42),
                          fontStyle: FontStyle.italic,
                        ),
                      ),
              ),
              IconButton(
                tooltip: 'Generate new keypair',
                visualDensity: VisualDensity.compact,
                icon: const Icon(Icons.autorenew_rounded, size: 18, color: Palette.cyan),
                onPressed: onGenerate,
              ),
              IconButton(
                tooltip: 'Copy public key',
                visualDensity: VisualDensity.compact,
                icon: Icon(
                  Icons.copy_rounded,
                  size: 18,
                  color: key != null ? Palette.ink2 : fade(Palette.ink, .25),
                ),
                onPressed: key != null ? onCopy : null,
              ),
            ],
          ),
        ),
      ],
    );
  }
}
