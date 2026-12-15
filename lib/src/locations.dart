import 'package:flutter/material.dart';

import 'background.dart';
import 'glass.dart';
import 'servers.dart';
import 'state.dart';
import 'tunnel_editor.dart';
import 'vpn.dart';

void openLocations(BuildContext context, AppState app) {
  Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => LocationsScreen(app: app)));
  app.pingAll();
}

/// "Select location": your servers with flags, ping and signal bars.
class LocationsScreen extends StatefulWidget {
  const LocationsScreen({super.key, required this.app});
  final AppState app;

  @override
  State<LocationsScreen> createState() => _LocationsScreenState();
}

class _LocationsScreenState extends State<LocationsScreen> {
  final _search = TextEditingController();

  @override
  void dispose() {
    _search.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final app = widget.app;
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
                  builder: (context, _) {
                    final q = _search.text.trim().toLowerCase();
                    final list = app.servers
                        .where((s) => q.isEmpty || s.name.toLowerCase().contains(q) || s.host.contains(q))
                        .toList();
                    return Column(
                      children: [
                        Padding(
                          padding: const EdgeInsets.fromLTRB(16, 8, 16, 0),
                          child: Row(
                            children: [
                              GlassIconButton(
                                icon: Icons.arrow_back_rounded,
                                tooltip: 'Back',
                                onTap: () => Navigator.of(context).maybePop(),
                              ),
                              const Expanded(
                                child: Text(
                                  'Select location',
                                  textAlign: TextAlign.center,
                                  style: TextStyle(fontSize: 19, fontWeight: FontWeight.w800, color: Palette.ink),
                                ),
                              ),
                              GlassIconButton(
                                icon: app.pinging ? Icons.hourglass_top_rounded : Icons.refresh_rounded,
                                tooltip: 'Measure ping',
                                onTap: app.pinging ? null : app.pingAll,
                              ),
                            ],
                          ),
                        ),
                        Padding(
                          padding: const EdgeInsets.fromLTRB(16, 16, 16, 6),
                          child: Glass(
                            radius: 999,
                            shadow: false,
                            padding: const EdgeInsets.symmetric(horizontal: 14),
                            child: Row(
                              children: [
                                const Icon(Icons.search_rounded, color: Palette.ink2, size: 20),
                                const SizedBox(width: 8),
                                Expanded(
                                  child: TextField(
                                    controller: _search,
                                    onChanged: (_) => setState(() {}),
                                    style: const TextStyle(color: Palette.ink, fontSize: 15),
                                    cursorColor: Palette.cyan,
                                    decoration: InputDecoration(
                                      border: InputBorder.none,
                                      hintText: 'Search your servers',
                                      hintStyle: TextStyle(color: fade(Palette.ink, .5)),
                                    ),
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ),
                        Padding(
                          padding: const EdgeInsets.fromLTRB(22, 10, 22, 8),
                          child: Row(
                            children: [
                              Text('YOUR SERVERS · ${app.servers.length}',
                                  style: const TextStyle(fontSize: 11.5, letterSpacing: 1.1, color: Palette.ink3, fontWeight: FontWeight.w700)),
                              const Spacer(),
                              const Text('Ping via SSH port', style: TextStyle(fontSize: 11.5, color: Palette.ink3)),
                            ],
                          ),
                        ),
                        Expanded(
                          child: list.isEmpty
                              ? _Empty(hasServers: app.servers.isNotEmpty)
                              : ListView.separated(
                                  padding: const EdgeInsets.fromLTRB(16, 2, 16, 16),
                                  itemCount: list.length,
                                  separatorBuilder: (_, __) => const SizedBox(height: 10),
                                  itemBuilder: (context, i) => _Row(app: app, server: list[i]),
                                ),
                        ),
                        Padding(
                          padding: const EdgeInsets.fromLTRB(16, 0, 16, 14),
                          child: Wrap(
                            alignment: WrapAlignment.center,
                            spacing: 10,
                            runSpacing: 8,
                            children: [
                              GlassButton(
                                label: 'Add server',
                                icon: Icons.add_rounded,
                                tint: Palette.blue,
                                onTap: () => showAddServerSheet(context, app),
                              ),
                              GlassButton(
                                label: 'New tunnel',
                                icon: Icons.vpn_key_outlined,
                                onTap: () => openTunnelEditor(context, app),
                              ),
                            ],
                          ),
                        ),
                      ],
                    );
                  },
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _Row extends StatelessWidget {
  const _Row({required this.app, required this.server});
  final AppState app;
  final Server server;

  @override
  Widget build(BuildContext context) {
    final s = server;
    final live = s.id == app.activeId && app.status.up;
    final chosen = s.id == app.selected?.id;
    final hasPing = app.pings.containsKey(s.id);
    final ping = app.pings[s.id];
    return Pressable(
      onTap: () {
        app.select(s.id);
        Navigator.of(context).maybePop();
      },
      onLongPress: () => showServerEditor(context, app, s),
      child: Glass(
        radius: 24,
        shadow: false,
        strength: chosen ? 1.25 : .8,
        tint: chosen ? Palette.blue : null,
        padding: const EdgeInsets.fromLTRB(12, 11, 6, 11),
        child: Row(
          children: [
            FlagBadge(flag: flagEmoji(s.country), initials: s.initials, live: live, size: 42),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Flexible(
                        child: Text(s.name,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(fontSize: 15.5, fontWeight: FontWeight.w700, color: Palette.ink)),
                      ),
                      if (live) ...[
                        const SizedBox(width: 8),
                        Container(
                          padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
                          decoration: BoxDecoration(color: fade(Palette.ok, .25), borderRadius: BorderRadius.circular(99)),
                          child: const Text('LIVE',
                              style: TextStyle(fontSize: 10, fontWeight: FontWeight.w800, color: Color(0xFFB9FFE6), letterSpacing: .6)),
                        ),
                      ],
                    ],
                  ),
                  const SizedBox(height: 2),
                  Text(
                    '${s.endpoint}  ·  ${!hasPing ? 'measuring…' : ping == null ? 'no ping' : '$ping ms'}',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(fontSize: 12, color: Palette.ink3),
                  ),
                ],
              ),
            ),
            SignalBars(ms: ping),
            const SizedBox(width: 6),
            Icon(
              chosen ? Icons.radio_button_checked_rounded : Icons.radio_button_off_rounded,
              color: chosen ? Palette.ok : Palette.ink3,
              size: 22,
            ),
            IconButton(
              tooltip: 'Edit',
              visualDensity: VisualDensity.compact,
              icon: const Icon(Icons.more_vert_rounded, color: Palette.ink2),
              onPressed: () => showServerEditor(context, app, s),
            ),
          ],
        ),
      ),
    );
  }
}

class _Empty extends StatelessWidget {
  const _Empty({required this.hasServers});
  final bool hasServers;

  @override
  Widget build(BuildContext context) {
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(30),
        child: Text(
          hasServers
              ? 'No server matches your search.'
              : 'No locations yet.\nEach Oracle Cloud or Azure VM you set up becomes a location here.',
          textAlign: TextAlign.center,
          style: const TextStyle(color: Palette.ink2, fontSize: 14, height: 1.5),
        ),
      ),
    );
  }
}
