import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';

/// Thin bridge to the native WireGuard engine (GoBackend) in MainActivity.kt.
class Vpn {
  static const MethodChannel _ch = MethodChannel('cybervpn/wg');

  /// Ask Android for VPN permission (shows the system dialog the first time).
  static Future<bool> prepare() async =>
      (await _ch.invokeMethod<bool>('prepare')) ?? false;

  /// Bring the tunnel up with a wg-quick style config. Replaces any running
  /// one; if that fails the native side restores the previous server and
  /// throws a PlatformException with code ROLLED_BACK.
  static Future<void> connect(String config) =>
      _ch.invokeMethod<void>('connect', <String, dynamic>{'config': config});

  static Future<void> disconnect() => _ch.invokeMethod<void>('disconnect');

  /// Parse with the real WireGuard parser. Returns null when valid.
  static Future<String?> validate(String config) =>
      _ch.invokeMethod<String>('validate', <String, dynamic>{'config': config});

  static Future<WgStatus> status() async {
    final m = await _ch.invokeMapMethod<String, dynamic>('status') ??
        const <String, dynamic>{};
    return WgStatus(
      up: m['state'] == 'UP',
      rx: _int(m['rx']),
      tx: _int(m['tx']),
      handshakeMs: _int(m['handshake']),
      handshakeKnown: m['handshakeKnown'] != false,
      sinceMs: _int(m['since']),
      online: m['online'] != false,
    );
  }

  /// Opens the Android document picker; returns the file's text or null.
  static Future<String?> pickConfigFile() => _ch.invokeMethod<String>('pickConfig');

  /// Android's own VPN settings (Always-on VPN + "Block connections without VPN").
  static Future<void> openVpnSettings() => _ch.invokeMethod<void>('openVpnSettings');

  /// Asks for the phone's fingerprint, face, PIN or pattern.
  static Future<bool> confirmScreenLock() async =>
      (await _ch.invokeMethod<bool>('confirmScreenLock')) ?? false;

  /// Blocks screenshots and the recent-apps preview while a key is visible.
  static Future<void> hideFromScreenshots(bool on) =>
      _ch.invokeMethod<void>('hideFromScreenshots', <String, dynamic>{'on': on});

  /// Deletes the copy of the last tunnel that Always-on VPN reconnects with;
  /// with [privateKey], only if it uses that key.
  static Future<void> forgetLast({String? privateKey}) =>
      _ch.invokeMethod<void>('forgetLast', <String, dynamic>{'privateKey': privateKey});

  /// Encrypted (Android Keystore) app store.
  static Future<String?> loadStore() => _ch.invokeMethod<String>('loadStore');

  static Future<void> saveStore(String json) =>
      _ch.invokeMethod<void>('saveStore', <String, dynamic>{'json': json});

  static int _int(Object? v) => v is int ? v : (v is num ? v.toInt() : 0);
}

class WgStatus {
  const WgStatus({
    required this.up,
    this.rx = 0,
    this.tx = 0,
    this.handshakeMs = 0,
    this.handshakeKnown = true,
    this.sinceMs = 0,
    this.online = true,
  });
  const WgStatus.down() : this(up: false);

  final bool up;
  final int rx;
  final int tx;

  /// Epoch millis of the newest peer handshake, 0 when there has been none.
  final int handshakeMs;

  /// False when this WireGuard library build doesn't expose handshake times;
  /// the app then falls back to "bytes received from the server".
  final bool handshakeKnown;

  /// Epoch millis when the running tunnel came up, 0 when unknown.
  final int sinceMs;

  /// False while the phone has no internet underneath the tunnel.
  final bool online;
}

/// Regional-indicator flag for a 2-letter country code, or null.
String? flagEmoji(String? code) {
  final c = (code ?? '').trim().toUpperCase();
  if (!RegExp(r'^[A-Z]{2}$').hasMatch(c)) return null;
  return String.fromCharCodes(c.codeUnits.map((u) => 0x1F1E6 + u - 0x41));
}

/// Set on servers added through the CyberVPN backend, so that removing one
/// here can also revoke its key there.
class ServerAccount {
  const ServerAccount({required this.url, required this.token});
  final String url;
  final String token;

  Map<String, dynamic> toJson() => {'url': url, 'token': token};

  static ServerAccount? fromJson(Object? j) =>
      j is Map<String, dynamic> && j['url'] is String && j['token'] is String
          ? ServerAccount(url: j['url'] as String, token: j['token'] as String)
          : null;
}

/// One WireGuard server profile (e.g. your Oracle VM). Stored encrypted.
class Server {
  Server({required this.id, required this.name, required this.config, this.country, this.account});

  final String id;
  String name;
  String config;

  /// ISO 3166 alpha-2, e.g. "IN". Used for the flag only.
  String? country;

  ServerAccount? account;

  static final RegExp _endpoint =
      RegExp(r'^\s*Endpoint\s*=\s*(\S+)', multiLine: true, caseSensitive: false);

  String get endpoint => _endpoint.firstMatch(config)?.group(1) ?? 'no endpoint';

  String get host {
    final e = endpoint;
    if (e.startsWith('[')) {
      final close = e.indexOf(']');
      return close > 1 ? e.substring(1, close) : e;
    }
    final i = e.lastIndexOf(':');
    return i > 0 ? e.substring(0, i) : e;
  }

  String get initials {
    final words = name
        .replaceAll(RegExp(r'[^A-Za-z0-9 ]'), ' ')
        .split(' ')
        .where((w) => w.isNotEmpty)
        .toList();
    if (words.isEmpty) return 'WG';
    final last = words.length > 1 ? words.last : words.first;
    return (words.length > 1 ? words.first[0] + last[0] : last.substring(0, last.length > 1 ? 2 : 1))
        .toUpperCase();
  }

  Map<String, dynamic> toJson() => {
        'id': id,
        'name': name,
        'config': config,
        'country': country,
        if (account != null) 'account': account!.toJson(),
      };

  static Server fromJson(Map<String, dynamic> j) => Server(
        id: (j['id'] ?? '').toString(),
        name: (j['name'] ?? 'Server').toString(),
        config: (j['config'] ?? '').toString(),
        country: j['country'] is String ? j['country'] as String : null,
        account: ServerAccount.fromJson(j['account']),
      );

  /// Quick structural check before handing it to the native parser.
  static String? quickCheck(String text) {
    final t = text.trim();
    if (t.isEmpty) return 'Paste or import a WireGuard .conf first.';
    if (t.length > 32 * 1024) return 'That is too large to be a WireGuard config.';
    final need = <String, RegExp>{
      '[Interface] section': RegExp(r'^\s*\[Interface\]', multiLine: true, caseSensitive: false),
      'PrivateKey': RegExp(r'^\s*PrivateKey\s*=', multiLine: true, caseSensitive: false),
      'Address': RegExp(r'^\s*Address\s*=', multiLine: true, caseSensitive: false),
      '[Peer] section': RegExp(r'^\s*\[Peer\]', multiLine: true, caseSensitive: false),
      'PublicKey': RegExp(r'^\s*PublicKey\s*=', multiLine: true, caseSensitive: false),
      'Endpoint': RegExp(r'^\s*Endpoint\s*=', multiLine: true, caseSensitive: false),
      'AllowedIPs': RegExp(r'^\s*AllowedIPs\s*=', multiLine: true, caseSensitive: false),
    };
    final missing = need.entries.where((e) => !e.value.hasMatch(t)).map((e) => e.key).toList();
    if (missing.isNotEmpty) return 'This config is missing: ${missing.join(', ')}.';
    if (RegExp(r'^[ \t]*PrivateKey[ \t]*=[ \t]*(#.*)?$', multiLine: true, caseSensitive: false).hasMatch(t)) {
      return 'PrivateKey is empty. Paste your key or tap New key.';
    }
    return null;
  }
}

/// IPv6 leak block: when a peer routes all IPv4 (0.0.0.0/0) but not IPv6,
/// also route ::/0 into the tunnel. If the server has no IPv6, apps simply
/// get no IPv6 instead of leaking it around the VPN (the same trick the
/// official WireGuard app uses). The stored config is not modified.
String withIpv6LeakBlock(String config) {
  final allowed = RegExp(r'^(\s*AllowedIPs\s*=\s*)(.*)$', multiLine: true, caseSensitive: false);
  return config.replaceAllMapped(allowed, (m) {
    final value = m.group(2)!;
    final parts = value.split(',').map((s) => s.trim()).where((s) => s.isNotEmpty).toList();
    if (parts.contains('0.0.0.0/0') && !parts.contains('::/0')) parts.add('::/0');
    return '${m.group(1)}${parts.join(', ')}';
  });
}

/// DNS leak block: without a DNS line Android keeps using the DNS servers of
/// the Wi-Fi or mobile network. When all IPv4 goes through the tunnel, use
/// 1.1.1.1 through it instead. The stored config is not modified.
String withDnsLeakBlock(String config) {
  final full = RegExp(r'^\s*AllowedIPs\s*=.*\b0\.0\.0\.0/0', multiLine: true, caseSensitive: false);
  final dns = RegExp(r'^[ \t]*DNS[ \t]*=[ \t]*[^\s#]', multiLine: true, caseSensitive: false);
  if (!full.hasMatch(config) || dns.hasMatch(config)) return config;
  return config.replaceFirstMapped(
    RegExp(r'^[ \t]*\[Interface\].*$', multiLine: true, caseSensitive: false),
    (m) => '${m.group(0)}\nDNS = 1.1.1.1',
  );
}

class IpInfo {
  const IpInfo({required this.ip, this.city, this.country, this.countryCode, this.org});
  final String ip;
  final String? city;
  final String? country;
  final String? countryCode;
  final String? org;

  String get place => [city, country].where((s) => s != null && s.isNotEmpty).join(', ');
}

Future<Map<String, dynamic>?> _getJson(HttpClient client, String url) async {
  try {
    final req = await client.getUrl(Uri.parse(url));
    req.headers.set(HttpHeaders.acceptHeader, 'application/json');
    req.headers.set(HttpHeaders.userAgentHeader, 'curl/8 CyberVPN');
    final res = await req.close().timeout(const Duration(seconds: 10));
    if (res.statusCode != 200) return null;
    final body = await res.transform(utf8.decoder).join().timeout(const Duration(seconds: 10));
    final decoded = jsonDecode(body);
    return decoded is Map<String, dynamic> ? decoded : null;
  } catch (_) {
    return null;
  }
}

/// Ask independent services what the internet sees as our address.
Future<IpInfo?> lookupPublicIp() async {
  final client = HttpClient()..connectionTimeout = const Duration(seconds: 8);
  try {
    final geo = await _getJson(client, 'https://ifconfig.co/json');
    if (geo != null && geo['ip'] is String) {
      return IpInfo(
        ip: geo['ip'] as String,
        city: geo['city'] as String?,
        country: (geo['country'] ?? geo['country_name']) as String?,
        countryCode: geo['country_iso'] as String?,
        org: (geo['asn_org'] ?? geo['org']) as String?,
      );
    }
    final plain = await _getJson(client, 'https://api.ipify.org?format=json');
    if (plain != null && plain['ip'] is String) return IpInfo(ip: plain['ip'] as String);
    return null;
  } finally {
    client.close(force: true);
  }
}

/// Country of a server IP (for its flag). Best effort; null on any failure.
Future<String?> lookupCountry(String host) async {
  if (InternetAddress.tryParse(host) == null) return null;
  final client = HttpClient()..connectionTimeout = const Duration(seconds: 6);
  try {
    final j = await _getJson(client, 'https://ipwho.is/$host');
    final code = j?['country_code'];
    return code is String && code.length == 2 ? code.toUpperCase() : null;
  } finally {
    client.close(force: true);
  }
}

/// Round-trip time to the server, measured as a TCP connect to SSH (22),
/// which Oracle VMs keep open. WireGuard itself is silent to unknown
/// packets, so it can't be pinged directly. Null = unreachable/filtered.
Future<int?> measurePing(String host) async {
  final sw = Stopwatch()..start();
  try {
    final s = await Socket.connect(host, 22, timeout: const Duration(seconds: 3));
    sw.stop();
    s.destroy();
    return sw.elapsedMilliseconds;
  } catch (_) {
    return null;
  }
}
