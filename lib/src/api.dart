import 'dart:async';
import 'dart:convert';
import 'dart:io';

class ApiException implements Exception {
  const ApiException(this.message);
  final String message;

  @override
  String toString() => message;
}

/// What the server assigned to this device.
class Registration {
  const Registration({
    required this.serverName,
    required this.country,
    required this.endpoint,
    required this.serverPublicKey,
    required this.address,
    required this.dns,
    required this.allowedIps,
    required this.mtu,
  });

  final String serverName;
  final String? country;
  final String endpoint;
  final String serverPublicKey;
  final String address;
  final String dns;
  final String allowedIps;
  final int mtu;

  static Registration fromJson(Map<String, dynamic> j) {
    final server = j['server'];
    final mtu = j['mtu'];
    if (server is! Map<String, dynamic> || mtu is! int) throw const ApiException(_unexpected);
    final country = server['country'];
    return Registration(
      serverName: _line(server, 'name'),
      country: country is String ? country : null,
      endpoint: _line(server, 'endpoint'),
      serverPublicKey: _line(server, 'public_key'),
      address: _line(j, 'address'),
      dns: _line(j, 'dns'),
      allowedIps: _line(j, 'allowed_ips'),
      mtu: mtu,
    );
  }

  /// The private key is added here, on the phone; the server never sees it.
  String toConfig(String privateKey) => '[Interface]\n'
      'PrivateKey = $privateKey\n'
      'Address = $address\n'
      'DNS = $dns\n'
      'MTU = $mtu\n\n'
      '[Peer]\n'
      'PublicKey = $serverPublicKey\n'
      'Endpoint = $endpoint\n'
      'AllowedIPs = $allowedIps\n'
      'PersistentKeepalive = 25\n';

  static String _line(Map<String, dynamic> j, String key) {
    final v = j[key];
    // A line break would let a value add extra config lines.
    if (v is! String || v.isEmpty || v.contains(RegExp(r'[\r\n]'))) {
      throw const ApiException(_unexpected);
    }
    return v;
  }
}

const _unexpected = 'Unexpected answer. Is that a CyberVPN server?';

/// Client for the control API in server/backend.
class CyberApi {
  /// Turns "vpn.example.com" into an https address, or null if it isn't usable.
  /// Plain http is allowed only for this device itself (development).
  static Uri? parseUrl(String input) {
    final text = input.trim();
    final uri = Uri.tryParse(text.contains('://') ? text : 'https://$text');
    if (uri == null || uri.host.isEmpty || uri.userInfo.isNotEmpty) return null;
    final local = uri.host == 'localhost' || uri.host == '127.0.0.1';
    if (uri.scheme != 'https' && !(uri.scheme == 'http' && local)) return null;
    return Uri.parse(uri.origin);
  }

  /// Exchanges a Google ID token for an API token.
  Future<String> login(Uri base, String googleIdToken) async {
    final j = await _post(base, '/api/auth/google', {'id_token': googleIdToken});
    final token = j['token'];
    if (token is! String) throw const ApiException(_unexpected);
    return token;
  }

  Future<Registration> register(Uri base, String token, String publicKey) async =>
      Registration.fromJson(await _post(base, '/api/vpn/connect', {'public_key': publicKey}, token: token));

  Future<void> revoke(Uri base, String token, String publicKey) =>
      _post(base, '/api/vpn/disconnect', {'public_key': publicKey}, token: token);

  Future<Map<String, dynamic>> _post(Uri base, String path, Map<String, dynamic> body, {String? token}) async {
    final client = HttpClient()..connectionTimeout = const Duration(seconds: 8);
    try {
      return await _send(client, base.replace(path: path), body, token).timeout(const Duration(seconds: 15));
    } on HandshakeException {
      throw const ApiException("The server's HTTPS certificate isn't valid.");
    } on IOException {
      throw ApiException("Couldn't reach ${base.host}.");
    } on TimeoutException {
      throw ApiException("${base.host} didn't answer in time.");
    } finally {
      client.close(force: true);
    }
  }

  Future<Map<String, dynamic>> _send(HttpClient client, Uri url, Map<String, dynamic> body, String? token) async {
    final req = await client.postUrl(url);
    req.followRedirects = false;
    req.headers.contentType = ContentType.json;
    if (token != null) req.headers.set(HttpHeaders.authorizationHeader, 'Bearer $token');
    req.write(jsonEncode(body));
    final res = await req.close();
    Object? json;
    try {
      json = jsonDecode(await utf8.decodeStream(res));
    } on FormatException {
      json = null;
    }
    if (json is! Map<String, dynamic>) throw const ApiException(_unexpected);
    if (res.statusCode != 200) {
      final detail = json['detail'];
      throw ApiException(detail is String ? detail : 'The server refused the request (${res.statusCode}).');
    }
    return json;
  }
}
