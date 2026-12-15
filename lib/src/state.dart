import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import 'vpn.dart';

enum Phase { disconnected, busy, waiting, connected, stale }

/// Outcome of a user action, shown as a glass toast.
class Note {
  const Note(this.text, {this.kind = NoteKind.info});
  final String text;
  final NoteKind kind;
}

enum NoteKind { info, ok, warn, bad }

String errorText(Object e) {
  if (e is PlatformException) return e.message ?? e.code;
  if (e is StateError) return e.message;
  return e.toString();
}

/// Single source of truth for the UI. Honesty rule: we only say "Connected"
/// when WireGuard reports a recent handshake (or, on library builds that
/// don't expose handshakes, once the server has actually sent us data).
class AppState extends ChangeNotifier {
  static const int staleAfterMs = 180 * 1000;

  final List<Server> servers = <Server>[];
  String? selectedId;
  String? activeId;
  WgStatus status = const WgStatus.down();
  bool busy = false;
  bool loaded = false;
  DateTime? connectedAt;
  DateTime? waitingSince;
  IpInfo? ip;
  bool checkingIp = false;
  String? ipError;

  // Settings
  bool blockIpv6 = true;

  // Live speed (bytes/second), smoothed.
  double rxRate = 0;
  double txRate = 0;
  int _lastRx = 0;
  int _lastTx = 0;
  DateTime? _lastSample;

  /// Latest TCP ping per server id (ms), null = unreachable.
  final Map<String, int?> pings = <String, int?>{};
  bool pinging = false;

  Timer? _timer;
  bool _polling = false;
  bool _disposed = false;

  Server? find(String? id) {
    if (id == null) return null;
    for (final s in servers) {
      if (s.id == id) return s;
    }
    return null;
  }

  Server? get selected => find(selectedId) ?? (servers.isEmpty ? null : servers.first);
  Server? get active => find(activeId);

  Phase get phase {
    if (busy) return Phase.busy;
    if (!status.up) return Phase.disconnected;
    if (!status.handshakeKnown) {
      // Fallback evidence: bytes only arrive after a completed handshake.
      return status.rx > 0 ? Phase.connected : Phase.waiting;
    }
    if (status.handshakeMs <= 0) return Phase.waiting;
    final age = DateTime.now().millisecondsSinceEpoch - status.handshakeMs;
    return age <= staleAfterMs ? Phase.connected : Phase.stale;
  }

  /// Seconds since the last handshake, or null.
  int? get handshakeAgo {
    if (!status.up || !status.handshakeKnown || status.handshakeMs <= 0) return null;
    final s = (DateTime.now().millisecondsSinceEpoch - status.handshakeMs) ~/ 1000;
    return s < 0 ? 0 : s;
  }

  int get uptimeSeconds {
    final at = connectedAt;
    if (!status.up || at == null) return 0;
    final s = DateTime.now().difference(at).inSeconds;
    return s < 0 ? 0 : s;
  }

  /// True when the selected server differs from the live one (button = "Switch").
  bool get wouldSwitch =>
      status.up && selected != null && activeId != null && selected!.id != activeId;

  bool get waitingTooLong =>
      phase == Phase.waiting &&
      waitingSince != null &&
      DateTime.now().difference(waitingSince!).inSeconds > 15;

  // ------------------------------------------------------------- lifecycle
  Future<void> init() async {
    try {
      final raw = await Vpn.loadStore();
      if (raw != null && raw.isNotEmpty) {
        final j = jsonDecode(raw);
        if (j is Map<String, dynamic>) {
          final list = j['servers'];
          if (list is List) {
            for (final e in list) {
              if (e is Map<String, dynamic>) servers.add(Server.fromJson(e));
            }
          }
          selectedId = j['selected'] as String?;
          activeId = j['active'] as String?;
          final at = j['connectedAt'] as String?;
          connectedAt = at == null ? null : DateTime.tryParse(at);
          final settings = j['settings'];
          if (settings is Map<String, dynamic>) {
            blockIpv6 = settings['blockIpv6'] != false;
          }
        }
      }
    } catch (_) {
      // A corrupt store must never brick the app; start fresh.
    }
    loaded = true;
    await poll();
    _timer = Timer.periodic(const Duration(seconds: 1), (_) => poll());
    unawaited(pingAll());
  }

  @override
  void dispose() {
    _disposed = true;
    _timer?.cancel();
    super.dispose();
  }

  void _notify() {
    if (!_disposed) notifyListeners();
  }

  Future<void> _save() async {
    final data = <String, dynamic>{
      'version': 2,
      'servers': servers.map((s) => s.toJson()).toList(),
      'selected': selectedId,
      'active': activeId,
      'connectedAt': connectedAt?.toIso8601String(),
      'settings': {'blockIpv6': blockIpv6},
    };
    try {
      await Vpn.saveStore(jsonEncode(data));
    } catch (_) {}
  }

  Future<void> poll() async {
    if (_polling) return;
    _polling = true;
    try {
      status = await Vpn.status();
    } catch (_) {
      status = const WgStatus.down();
    } finally {
      _polling = false;
    }
    _updateRates();
    if (!busy) {
      if (!status.up && activeId != null) {
        // Tunnel went away (revoked by another VPN app, system, etc.).
        activeId = null;
        connectedAt = null;
        unawaited(_save());
      }
      if (status.up && connectedAt == null) connectedAt = DateTime.now();
    }
    if (phase == Phase.waiting) {
      waitingSince ??= DateTime.now();
    } else if (phase != Phase.busy) {
      waitingSince = null;
    }
    _notify();
  }

  void _updateRates() {
    final now = DateTime.now();
    if (!status.up) {
      rxRate = 0.0;
      txRate = 0.0;
      _lastRx = _lastTx = 0;
      _lastSample = null;
      return;
    }
    final last = _lastSample;
    if (last != null && status.rx >= _lastRx && status.tx >= _lastTx) {
      final dt = now.difference(last).inMilliseconds / 1000.0;
      if (dt > 0.2) {
        final r = (status.rx - _lastRx) / dt, t = (status.tx - _lastTx) / dt;
        rxRate = rxRate * .4 + r * .6;
        txRate = txRate * .4 + t * .6;
      }
    }
    _lastRx = status.rx;
    _lastTx = status.tx;
    _lastSample = now;
  }

  // --------------------------------------------------------------- actions
  void select(String id) {
    selectedId = id;
    unawaited(_save());
    _notify();
  }

  Future<void> setBlockIpv6(bool v) async {
    blockIpv6 = v;
    await _save();
    _notify();
  }

  /// The big button: connect, switch to the selected server, or disconnect.
  Future<Note?> primary() async {
    if (busy) return null;
    if (status.up && !wouldSwitch) return disconnect();
    final s = selected;
    if (s == null) return const Note('Add your server first.', kind: NoteKind.warn);
    return connect(s);
  }

  Future<Note> connect(Server s) async {
    busy = true;
    _notify();
    final switching = status.up && activeId != null && activeId != s.id;
    try {
      final allowed = await Vpn.prepare();
      if (!allowed) {
        return const Note('Android did not grant VPN permission.', kind: NoteKind.bad);
      }
      await Vpn.connect(blockIpv6 ? withIpv6LeakBlock(s.config) : s.config);
      activeId = s.id;
      selectedId = s.id;
      connectedAt = DateTime.now();
      waitingSince = DateTime.now();
      ip = null;
      await _save();
      return Note(
        switching ? 'Switched to ${s.name}.' : 'Tunnel up to ${s.host}. Verify your IP in Settings.',
        kind: NoteKind.ok,
      );
    } on PlatformException catch (e) {
      // ROLLED_BACK: still on the previous server — keep activeId as it was.
      return Note(errorText(e), kind: e.code == 'ROLLED_BACK' ? NoteKind.warn : NoteKind.bad);
    } catch (e) {
      return Note(errorText(e), kind: NoteKind.bad);
    } finally {
      busy = false;
      await poll();
    }
  }

  Future<Note> disconnect() async {
    busy = true;
    _notify();
    try {
      await Vpn.disconnect();
      activeId = null;
      connectedAt = null;
      ip = null;
      await _save();
      return const Note('Disconnected.');
    } catch (e) {
      return Note(errorText(e), kind: NoteKind.bad);
    } finally {
      busy = false;
      await poll();
    }
  }

  /// Validates with the native WireGuard parser, then stores the server.
  Future<String?> addServer(String name, String config, {String? country}) async {
    final text = config.replaceAll('\r\n', '\n').trim();
    final quick = Server.quickCheck(text);
    if (quick != null) return quick;
    try {
      final problem = await Vpn.validate(text);
      if (problem != null) return problem;
    } catch (e) {
      return errorText(e);
    }
    final cc = (country ?? '').trim().toUpperCase();
    final s = Server(
      id: DateTime.now().microsecondsSinceEpoch.toRadixString(36),
      name: name.trim().isEmpty ? 'Oracle Cloud' : name.trim(),
      config: '$text\n',
      country: cc.length == 2 ? cc : null,
    );
    servers.add(s);
    selectedId = s.id;
    await _save();
    _notify();
    unawaited(_enrich(s));
    return null;
  }

  /// Fill in the flag and ping in the background.
  Future<void> _enrich(Server s) async {
    if (s.country == null) {
      final cc = await lookupCountry(s.host);
      if (cc != null) {
        s.country = cc;
        await _save();
      }
    }
    pings[s.id] = await measurePing(s.host);
    _notify();
  }

  Future<void> pingAll() async {
    if (pinging || servers.isEmpty) return;
    pinging = true;
    _notify();
    try {
      final list = List<Server>.of(servers);
      final results = await Future.wait(list.map((s) => measurePing(s.host)));
      for (var i = 0; i < list.length; i++) {
        pings[list[i].id] = results[i];
      }
    } finally {
      pinging = false;
      _notify();
    }
  }

  /// Updates a server's metadata and optionally its WireGuard config.
  /// Returns null on success, or a validation error if [config] is invalid.
  Future<String?> editServer(
    String id, {
    required String name,
    String? country,
    String? config,
  }) async {
    final s = find(id);
    if (s == null) return 'Tunnel not found.';
    var hostChanged = false;
    if (config != null) {
      final text = config.replaceAll('\r\n', '\n').trim();
      final quick = Server.quickCheck(text);
      if (quick != null) return quick;
      try {
        final problem = await Vpn.validate(text);
        if (problem != null) return problem;
      } catch (e) {
        return errorText(e);
      }
      final oldHost = s.host;
      s.config = '$text\n';
      hostChanged = s.host != oldHost;
    }
    if (name.trim().isNotEmpty) s.name = name.trim();
    final cc = (country ?? '').trim().toUpperCase();
    s.country = cc.length == 2 ? cc : null;
    if (hostChanged) pings.remove(s.id);
    await _save();
    _notify();
    if (hostChanged) unawaited(_enrich(s));
    return null;
  }

  Future<Note?> removeServer(String id) async {
    if (id == activeId && status.up) {
      return const Note('Disconnect before removing the live server.', kind: NoteKind.warn);
    }
    servers.removeWhere((s) => s.id == id);
    pings.remove(id);
    if (selectedId == id) selectedId = servers.isEmpty ? null : servers.first.id;
    await _save();
    _notify();
    return null;
  }

  Future<void> checkIp() async {
    if (checkingIp) return;
    checkingIp = true;
    ipError = null;
    _notify();
    try {
      ip = await lookupPublicIp();
      if (ip == null) ipError = 'No IP service answered. Are you online?';
    } catch (e) {
      ipError = errorText(e);
    } finally {
      checkingIp = false;
      _notify();
    }
  }
}
