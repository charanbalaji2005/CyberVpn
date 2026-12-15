import 'dart:math' as math;
import 'dart:ui' show FontFeature;

import 'package:flutter/material.dart';

import 'background.dart';
import 'glass.dart';
import 'locations.dart';
import 'oracle_guide.dart';
import 'orb.dart';
import 'servers.dart';
import 'settings.dart';
import 'state.dart';
import 'vpn.dart';

const _tabular = [FontFeature.tabularFigures()];

String fmtBytes(int n) {
  const units = ['B', 'KB', 'MB', 'GB', 'TB'];
  double v = n.toDouble();
  var i = 0;
  while (v >= 1024 && i < units.length - 1) {
    v /= 1024;
    i++;
  }
  return '${v.toStringAsFixed(v < 10 && i > 0 ? 1 : 0)} ${units[i]}';
}

String fmtRate(double bytesPerSecond) => '${fmtBytes(bytesPerSecond.round())}/s';

String fmtDur(int s) {
  final h = s ~/ 3600, m = (s % 3600) ~/ 60, sec = s % 60;
  final mm = h > 0 ? m.toString().padLeft(2, '0') : '$m';
  return '${h > 0 ? '$h:' : ''}$mm:${sec.toString().padLeft(2, '0')}';
}

/// Always HH:MM:SS, like a VPN session timer.
String fmtClock(int s) {
  String two(int v) => v.toString().padLeft(2, '0');
  return '${two(s ~/ 3600)}:${two((s % 3600) ~/ 60)}:${two(s % 60)}';
}

void showNote(BuildContext context, Note? n) {
  if (n == null) return;
  final tint = switch (n.kind) {
    NoteKind.ok => Palette.ok,
    NoteKind.warn => Palette.warn,
    NoteKind.bad => Palette.bad,
    NoteKind.info => null,
  };
  showGlassToast(context, n.text, tint: tint, duration: Duration(seconds: n.kind == NoteKind.bad ? 7 : 4));
}

class HomeScreen extends StatelessWidget {
  const HomeScreen({super.key, required this.app});
  final AppState app;

  Future<void> _onButton(BuildContext context) async {
    if (app.selected == null && !app.status.up) {
      await showAddServerSheet(context, app);
      return;
    }
    final note = await app.primary();
    if (context.mounted) showNote(context, note);
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: Palette.night,
      body: AnimatedBuilder(
        animation: app,
        builder: (context, _) {
          final phase = app.phase;
          return Stack(
            children: [
              const Positioned.fill(child: LiquidBackground()),
              SafeArea(
                child: LayoutBuilder(
                  builder: (context, c) {
                    final btn = math.min(230.0, c.maxWidth * .56);
                    return SingleChildScrollView(
                      child: Center(
                        child: ConstrainedBox(
                          constraints: const BoxConstraints(maxWidth: 520),
                          child: SizedBox(
                            height: math.max(c.maxHeight, 760),
                            child: Padding(
                              padding: const EdgeInsets.fromLTRB(18, 8, 18, 16),
                              child: Column(
                                children: [
                                  _TopBar(app: app),
                                  const SizedBox(height: 18),
                                  _StatusPill(phase: phase),
                                  const SizedBox(height: 14),
                                  _Timer(app: app),
                                  const Spacer(flex: 2),
                                  ConnectButton(
                                    phase: phase,
                                    size: btn,
                                    onTap: app.busy ? null : () => _onButton(context),
                                  ),
                                  _TapLabel(app: app),
                                  _Hint(app: app),
                                  const Spacer(flex: 3),
                                  _SpeedCard(app: app),
                                  const SizedBox(height: 12),
                                  _LocationCard(app: app),
                                ],
                              ),
                            ),
                          ),
                        ),
                      ),
                    );
                  },
                ),
              ),
            ],
          );
        },
      ),
    );
  }
}

// --------------------------------------------------------------------------
class _TopBar extends StatelessWidget {
  const _TopBar({required this.app});
  final AppState app;

  @override
  Widget build(BuildContext context) {
    return Row(
      children: [
        GlassIconButton(
          icon: Icons.menu_rounded,
          tooltip: 'Settings',
          onTap: () => openSettings(context, app),
        ),
        const Expanded(
          child: Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              Icon(Icons.shield_rounded, color: Colors.white, size: 20),
              SizedBox(width: 7),
              Text(
                'CyberVPN',
                style: TextStyle(fontSize: 20, fontWeight: FontWeight.w800, letterSpacing: -.3, color: Palette.ink),
              ),
            ],
          ),
        ),
        GlassIconButton(
          icon: Icons.cloud_outlined,
          tooltip: 'Cloud server setup',
          onTap: () => openOracleGuide(context),
        ),
      ],
    );
  }
}

class _StatusPill extends StatelessWidget {
  const _StatusPill({required this.phase});
  final Phase phase;

  @override
  Widget build(BuildContext context) {
    final (text, color) = switch (phase) {
      Phase.disconnected => ('Not connected', Palette.bad),
      Phase.busy => ('Working…', Palette.cyan),
      Phase.waiting => ('Connecting…', Palette.warn),
      Phase.connected => ('Connected', Palette.ok),
      Phase.stale => ('Connection stale', Palette.warn),
    };
    return Glass(
      radius: 999,
      blur: 14,
      shadow: false,
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 7),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          AnimatedContainer(
            duration: const Duration(milliseconds: 400),
            width: 8,
            height: 8,
            decoration: BoxDecoration(
              shape: BoxShape.circle,
              color: color,
              boxShadow: [BoxShadow(color: fade(color, .8), blurRadius: 8)],
            ),
          ),
          const SizedBox(width: 8),
          AnimatedSwitcher(
            duration: const Duration(milliseconds: 300),
            child: Text(
              text,
              key: ValueKey(text),
              style: const TextStyle(fontSize: 13.5, fontWeight: FontWeight.w600, color: Palette.ink),
            ),
          ),
        ],
      ),
    );
  }
}

class _Timer extends StatelessWidget {
  const _Timer({required this.app});
  final AppState app;

  @override
  Widget build(BuildContext context) {
    final up = app.status.up;
    final ip = app.ip;
    final live = app.active;
    String sub;
    if (up && ip != null) {
      sub = 'IP ${ip.ip}${ip.place.isNotEmpty ? ' · ${ip.place}' : ''}';
    } else if (up && live != null) {
      sub = app.phase == Phase.connected ? 'Secured via ${live.name}' : 'Waiting for ${live.name}';
    } else if (up) {
      sub = 'Tunnel up';
    } else {
      sub = 'Your connection is not protected';
    }
    return Column(
      children: [
        AnimatedOpacity(
          opacity: up ? 1 : .55,
          duration: const Duration(milliseconds: 400),
          child: Text(
            fmtClock(app.uptimeSeconds),
            style: const TextStyle(
              fontSize: 44,
              fontWeight: FontWeight.w700,
              letterSpacing: 1,
              color: Palette.ink,
              fontFeatures: _tabular,
            ),
          ),
        ),
        const SizedBox(height: 4),
        Text(
          sub,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: const TextStyle(fontSize: 14, color: Palette.ink2),
        ),
      ],
    );
  }
}

class _TapLabel extends StatelessWidget {
  const _TapLabel({required this.app});
  final AppState app;

  @override
  Widget build(BuildContext context) {
    final p = app.phase;
    final String text;
    if (p == Phase.busy) {
      text = 'Please wait…';
    } else if (app.wouldSwitch) {
      text = 'Tap to switch to ${app.selected!.name}';
    } else if (app.status.up) {
      text = 'Tap to disconnect';
    } else if (app.servers.isEmpty) {
      text = 'Tap to add your server';
    } else {
      text = 'Tap to connect';
    }
    return Text(
      text,
      maxLines: 1,
      overflow: TextOverflow.ellipsis,
      style: const TextStyle(fontSize: 15, fontWeight: FontWeight.w600, color: Palette.ink),
    );
  }
}

class _Hint extends StatelessWidget {
  const _Hint({required this.app});
  final AppState app;

  @override
  Widget build(BuildContext context) {
    String? hint;
    if (app.status.up && !app.status.online) {
      hint = 'No internet connection. The tunnel resumes by itself when you’re back online.';
    } else if (app.waitingTooLong) {
      final ep = app.active?.endpoint ?? '';
      final i = ep.lastIndexOf(':');
      final port = i > 0 ? ep.substring(i + 1) : '51820';
      hint = 'No handshake yet. This usually means UDP $port isn’t open in your cloud firewall '
          '(Oracle Security List or Azure NSG), or the server isn’t running '
          '(run --check on the VM).';
    } else if (app.phase == Phase.stale) {
      hint = 'The last handshake is old — the server may be down or unreachable.';
    }
    if (hint == null) return const SizedBox.shrink();
    return Padding(
      padding: const EdgeInsets.only(top: 12),
      child: Glass(
        radius: 18,
        tint: Palette.warn,
        shadow: false,
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
        child: Text(hint, style: const TextStyle(color: Palette.ink, fontSize: 12.5, height: 1.4)),
      ),
    );
  }
}

class _SpeedCard extends StatelessWidget {
  const _SpeedCard({required this.app});
  final AppState app;

  @override
  Widget build(BuildContext context) {
    final up = app.status.up;
    return Glass(
      radius: 26,
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 14),
      child: IntrinsicHeight(
        child: Row(
          children: [
            Expanded(
              child: _Speed(
                icon: Icons.arrow_downward_rounded,
                color: Palette.ok,
                label: 'Download',
                rate: up ? fmtRate(app.rxRate) : '—',
                total: up ? fmtBytes(app.status.rx) : '',
              ),
            ),
            VerticalDivider(width: 1, thickness: 1, color: fade(Colors.white, .18)),
            Expanded(
              child: _Speed(
                icon: Icons.arrow_upward_rounded,
                color: Palette.cyan,
                label: 'Upload',
                rate: up ? fmtRate(app.txRate) : '—',
                total: up ? fmtBytes(app.status.tx) : '',
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _Speed extends StatelessWidget {
  const _Speed({required this.icon, required this.color, required this.label, required this.rate, required this.total});
  final IconData icon;
  final Color color;
  final String label;
  final String rate;
  final String total;

  @override
  Widget build(BuildContext context) {
    return Row(
      mainAxisAlignment: MainAxisAlignment.center,
      children: [
        Container(
          width: 34,
          height: 34,
          decoration: BoxDecoration(
            shape: BoxShape.circle,
            color: fade(color, .20),
            border: Border.all(color: fade(color, .55)),
          ),
          child: Icon(icon, size: 18, color: color),
        ),
        const SizedBox(width: 10),
        Flexible(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(label, style: const TextStyle(fontSize: 12, color: Palette.ink3, fontWeight: FontWeight.w600)),
              Text(
                rate,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w700, color: Palette.ink, fontFeatures: _tabular),
              ),
              if (total.isNotEmpty)
                Text('Total $total', style: const TextStyle(fontSize: 11, color: Palette.ink3, fontFeatures: _tabular)),
            ],
          ),
        ),
      ],
    );
  }
}

class _LocationCard extends StatelessWidget {
  const _LocationCard({required this.app});
  final AppState app;

  @override
  Widget build(BuildContext context) {
    final s = app.selected;
    final live = s != null && s.id == app.activeId && app.status.up;
    final ping = s == null ? null : app.pings[s.id];
    return Pressable(
      onTap: () => openLocations(context, app),
      child: Glass(
        radius: 26,
        padding: const EdgeInsets.fromLTRB(12, 12, 10, 12),
        child: Row(
          children: [
            FlagBadge(flag: flagEmoji(s?.country), initials: s?.initials ?? '+', live: live),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    s?.name ?? 'Add a location',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w700, color: Palette.ink),
                  ),
                  const SizedBox(height: 2),
                  Text(
                    s == null
                        ? 'Your own Oracle or Azure server'
                        : '${s.host}${ping != null ? ' · $ping ms' : ''}',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(fontSize: 12.5, color: Palette.ink3),
                  ),
                ],
              ),
            ),
            if (s != null) ...[
              SignalBars(ms: ping),
              const SizedBox(width: 8),
            ],
            const Icon(Icons.chevron_right_rounded, color: Palette.ink2),
          ],
        ),
      ),
    );
  }
}
