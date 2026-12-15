import 'package:flutter/material.dart';

import 'background.dart';
import 'glass.dart';
import 'home.dart' show fmtDur;
import 'locations.dart';
import 'oracle_guide.dart';
import 'state.dart';
import 'vpn.dart';

void openSettings(BuildContext context, AppState app) {
  Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => SettingsScreen(app: app)));
}

class SettingsScreen extends StatelessWidget {
  const SettingsScreen({super.key, required this.app});
  final AppState app;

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
                constraints: const BoxConstraints(maxWidth: 560),
                child: AnimatedBuilder(
                  animation: app,
                  builder: (context, _) => ListView(
                    padding: const EdgeInsets.fromLTRB(16, 8, 16, 28),
                    children: [
                      Row(
                        children: [
                          GlassIconButton(
                            icon: Icons.arrow_back_rounded,
                            tooltip: 'Back',
                            onTap: () => Navigator.of(context).maybePop(),
                          ),
                          const Expanded(
                            child: Text('Settings',
                                textAlign: TextAlign.center,
                                style: TextStyle(fontSize: 19, fontWeight: FontWeight.w800, color: Palette.ink)),
                          ),
                          const SizedBox(width: 42),
                        ],
                      ),
                      const SizedBox(height: 18),
                      const _Header('Account'),
                      _Group(children: [
                        _Tile(
                          icon: Icons.person_outline_rounded,
                          title: app.userEmail ?? 'Not signed in',
                          subtitle: 'Signing out disconnects the VPN. Turn off “Block connections without VPN” '
                              'first, or Google sign-in will have no internet.',
                          trailing: GlassButton(
                            label: 'Sign out',
                            dense: true,
                            onTap: () async {
                              final note = await app.signOut();
                              if (!context.mounted) return;
                              if (note != null) {
                                showGlassToast(context, note.text, tint: Palette.warn);
                                return;
                              }
                              Navigator.of(context).popUntil((r) => r.isFirst);
                            },
                          ),
                        ),
                      ]),
                      const _Header('Protection'),
                      _Group(children: [
                        _Tile(
                          icon: Icons.fingerprint_rounded,
                          title: 'App lock',
                          subtitle: 'Asks for your fingerprint or PIN when you open CyberVPN. '
                              'Needs a screen lock on this phone.',
                          trailing: LiquidSwitch(
                            value: app.appLock,
                            onChanged: (v) async {
                              final error = await app.setAppLock(v);
                              if (error != null && context.mounted) {
                                showGlassToast(context, error, tint: Palette.warn);
                              }
                            },
                          ),
                        ),
                        _Tile(
                          icon: Icons.block_rounded,
                          title: 'Block IPv6 leaks',
                          subtitle: 'Routes all IPv6 into the tunnel so it can’t bypass the VPN. '
                              'Applies from your next connection.',
                          trailing: LiquidSwitch(value: app.blockIpv6, onChanged: (v) => app.setBlockIpv6(v)),
                        ),
                        _Tile(
                          icon: Icons.lock_outline_rounded,
                          title: 'Kill switch & auto-reconnect',
                          subtitle: 'In Android settings, pick CyberVPN as Always-on VPN and turn on '
                              '“Block connections without VPN”. CyberVPN then reconnects your last '
                              'server by itself after reboots or if Android closes the app.',
                          trailing: GlassButton(
                            label: 'Open',
                            dense: true,
                            onTap: () async {
                              try {
                                await Vpn.openVpnSettings();
                              } catch (_) {
                                if (context.mounted) {
                                  showGlassToast(context, 'Open Settings → Connections → More → VPN manually.',
                                      tint: Palette.warn);
                                }
                              }
                            },
                          ),
                        ),
                      ]),
                      const _Header('Check'),
                      _Group(children: [
                        _Tile(
                          icon: Icons.public_rounded,
                          title: app.checkingIp
                              ? 'Checking exit IP…'
                              : app.ip != null
                                  ? 'Exit IP ${app.ip!.ip}'
                                  : 'Verify exit IP',
                          subtitle: _ipLine(app),
                          trailing: GlassButton(
                            label: 'Verify',
                            dense: true,
                            onTap: app.checkingIp ? null : app.checkIp,
                          ),
                        ),
                        _Tile(
                          icon: Icons.handshake_outlined,
                          title: 'Handshake',
                          subtitle: _handshakeLine(app),
                        ),
                      ]),
                      const _Header('Servers'),
                      _Group(children: [
                        _Tile(
                          icon: Icons.place_outlined,
                          title: 'Locations',
                          subtitle: '${app.servers.length} saved · tap to manage',
                          onTap: () => openLocations(context, app),
                          trailing: const Icon(Icons.chevron_right_rounded, color: Palette.ink2),
                        ),
                        _Tile(
                          icon: Icons.cloud_outlined,
                          title: 'Set up a cloud server',
                          subtitle: 'Oracle Cloud & Azure VM step-by-step guide',
                          onTap: () => openOracleGuide(context),
                          trailing: const Icon(Icons.chevron_right_rounded, color: Palette.ink2),
                        ),
                      ]),
                      const _Header('Privacy'),
                      const _Group(children: [
                        _Tile(
                          icon: Icons.enhanced_encryption_outlined,
                          title: 'Encrypted on this phone',
                          subtitle: 'Server configs (with your private keys) are encrypted with a key '
                              'held in the Android Keystore and excluded from backups.',
                        ),
                        _Tile(
                          icon: Icons.visibility_off_outlined,
                          title: 'No tracking',
                          subtitle: 'Traffic goes only to your own server. Google is used to sign you in. Verify contacts ifconfig.co; '
                              'adding a server looks up its flag at ipwho.is.',
                        ),
                      ]),
                      const SizedBox(height: 18),
                      const Text('CyberVPN 2.0 · WireGuard',
                          textAlign: TextAlign.center, style: TextStyle(color: Palette.ink3, fontSize: 12)),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }

  static String _ipLine(AppState app) {
    if (app.ipError != null) return app.ipError!;
    final ip = app.ip;
    if (ip == null) return 'See the IP websites see. A server’s name is not proof of location.';
    final parts = <String>[
      if (ip.place.isNotEmpty) ip.place,
      if (ip.org != null && ip.org!.isNotEmpty) ip.org!,
    ];
    final live = app.active;
    if (app.status.up && live != null) {
      parts.add(live.host == ip.ip ? '✓ matches ${live.name}' : 'differs from ${live.host}');
    }
    return parts.isEmpty ? 'Location unknown' : parts.join(' · ');
  }

  static String _handshakeLine(AppState app) {
    if (!app.status.up) return 'Not connected';
    if (!app.status.handshakeKnown) {
      return app.status.rx > 0
          ? 'Server is answering (handshake time not exposed by this engine build)'
          : 'Waiting for the server to answer';
    }
    final hs = app.handshakeAgo;
    return hs == null ? 'No handshake yet' : 'Last handshake ${fmtDur(hs)} ago';
  }
}

class _Header extends StatelessWidget {
  const _Header(this.text);
  final String text;

  @override
  Widget build(BuildContext context) => Padding(
        padding: const EdgeInsets.fromLTRB(8, 14, 8, 8),
        child: Text(text.toUpperCase(),
            style: const TextStyle(fontSize: 11.5, letterSpacing: 1.2, color: Palette.ink3, fontWeight: FontWeight.w700)),
      );
}

class _Group extends StatelessWidget {
  const _Group({required this.children});
  final List<Widget> children;

  @override
  Widget build(BuildContext context) {
    final items = <Widget>[];
    for (var i = 0; i < children.length; i++) {
      if (i > 0) items.add(Divider(height: 1, thickness: 1, indent: 52, color: fade(Colors.white, .12)));
      items.add(children[i]);
    }
    return Glass(
      radius: 26,
      padding: const EdgeInsets.symmetric(vertical: 4),
      child: Column(children: items),
    );
  }
}

class _Tile extends StatelessWidget {
  const _Tile({required this.icon, required this.title, this.subtitle, this.trailing, this.onTap});
  final IconData icon;
  final String title;
  final String? subtitle;
  final Widget? trailing;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final row = Padding(
      padding: const EdgeInsets.fromLTRB(14, 12, 12, 12),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.center,
        children: [
          Container(
            width: 30,
            height: 30,
            decoration: BoxDecoration(
              shape: BoxShape.circle,
              color: fade(Colors.white, .14),
              border: Border.all(color: fade(Colors.white, .25)),
            ),
            child: Icon(icon, size: 17, color: Palette.ink),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(title, style: const TextStyle(fontSize: 15, fontWeight: FontWeight.w700, color: Palette.ink)),
                if (subtitle != null) ...[
                  const SizedBox(height: 3),
                  Text(subtitle!, style: const TextStyle(fontSize: 12.5, color: Palette.ink2, height: 1.35)),
                ],
              ],
            ),
          ),
          if (trailing != null) ...[const SizedBox(width: 10), trailing!],
        ],
      ),
    );
    return onTap == null ? row : Pressable(onTap: onTap, scale: .98, child: row);
  }
}

