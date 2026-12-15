import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';

/// Pure-Dart WireGuard Curve25519 (X25519, RFC 7748) keypair and INI helpers.
///
/// Kept dependency-free to match `pubspec.yaml` and run identically on Android
/// and host unit tests without needing a platform channel round-trip.
class WgCrypto {
  static final BigInt _p = (BigInt.one << 255) - BigInt.from(19);
  static final BigInt _a24 = BigInt.from(121665);
  static final Uint8List _basePoint = Uint8List(32)..[0] = 9;

  /// Generates a clamped Curve25519 private key and its derived public key,
  /// both encoded as 44-character standard Base64 WireGuard strings.
  static ({String privateKey, String publicKey}) generateKeyPair([Random? random]) {
    final rng = random ?? Random.secure();
    final priv = Uint8List(32);
    while (true) {
      for (var i = 0; i < 32; i++) {
        priv[i] = rng.nextInt(256);
      }
      _clamp(priv);
      if (!_isAllZero(priv)) break;
    }
    final pub = _x25519(priv, _basePoint);
    return (privateKey: base64.encode(priv), publicKey: base64.encode(pub));
  }

  /// Derives the Base64 WireGuard public key from a Base64 private key,
  /// or returns null if [privateKeyBase64] is not a valid 32-byte non-zero key.
  static String? publicKeyFromPrivate(String privateKeyBase64) {
    final trimmed = privateKeyBase64.trim();
    if (trimmed.length != 44 || !trimmed.endsWith('=')) return null;
    final Uint8List bytes;
    try {
      bytes = base64.decode(trimmed);
    } on FormatException {
      return null;
    }
    if (bytes.length != 32 || base64.encode(bytes) != trimmed || _isAllZero(bytes)) {
      return null;
    }
    final pub = _x25519(bytes, _basePoint);
    return base64.encode(pub);
  }

  /// Extracts the `PrivateKey` value inside the `[Interface]` section, or null.
  static String? extractPrivateKey(String config) {
    final lines = config.replaceAll('\r\n', '\n').split('\n');
    var inInterface = false;
    for (final raw in lines) {
      final line = _stripComment(raw).trim();
      if (line.isEmpty) continue;
      if (line.startsWith('[') && line.endsWith(']')) {
        inInterface = line.toLowerCase() == '[interface]';
        continue;
      }
      if (!inInterface) continue;
      final eq = line.indexOf('=');
      if (eq <= 0) continue;
      final key = line.substring(0, eq).trim().toLowerCase();
      if (key == 'privatekey') {
        final val = line.substring(eq + 1).trim();
        return val.isEmpty ? null : val;
      }
    }
    return null;
  }

  /// Derives the public key directly from a WireGuard config's `[Interface]`.
  static String? publicKeyFromConfig(String config) {
    final priv = extractPrivateKey(config);
    if (priv == null) return null;
    return publicKeyFromPrivate(priv);
  }

  /// Replaces or inserts `PrivateKey = <privateKey>` inside `[Interface]`.
  static String withPrivateKey(String config, String privateKey) {
    final normalized = config.replaceAll('\r\n', '\n');
    if (normalized.trim().isEmpty) {
      return '[Interface]\nPrivateKey = $privateKey\n';
    }
    final lines = normalized.split('\n');
    var inInterface = false;
    var interfaceHeaderIndex = -1;

    for (var i = 0; i < lines.length; i++) {
      final clean = _stripComment(lines[i]).trim();
      if (clean.startsWith('[') && clean.endsWith(']')) {
        final isIface = clean.toLowerCase() == '[interface]';
        if (isIface && interfaceHeaderIndex < 0) {
          interfaceHeaderIndex = i;
        }
        inInterface = isIface;
        continue;
      }
      if (!inInterface) continue;
      final eq = clean.indexOf('=');
      if (eq > 0 && clean.substring(0, eq).trim().toLowerCase() == 'privatekey') {
        final indent = lines[i].substring(0, lines[i].length - lines[i].trimLeft().length);
        lines[i] = '${indent}PrivateKey = $privateKey';
        return lines.join('\n');
      }
    }

    if (interfaceHeaderIndex >= 0) {
      lines.insert(interfaceHeaderIndex + 1, 'PrivateKey = $privateKey');
      return lines.join('\n');
    }

    return '[Interface]\nPrivateKey = $privateKey\n\n${normalized.trimLeft()}';
  }

  /// Fills in standard WireGuard client fields if they are missing from [config],
  /// preserving all existing lines and values.
  static String insertMissingTemplate(String config) {
    var text = config.replaceAll('\r\n', '\n').trim();
    if (text.isEmpty) {
      final pair = generateKeyPair();
      return '[Interface]\n'
          'PrivateKey = ${pair.privateKey}\n'
          'Address = 10.8.0.2/32\n'
          'DNS = 1.1.1.1\n'
          'MTU = 1420\n\n'
          '[Peer]\n'
          'PublicKey = \n'
          'Endpoint = :51820\n'
          'AllowedIPs = 0.0.0.0/0, ::/0\n'
          'PersistentKeepalive = 25\n';
    }

    final lines = text.split('\n');
    var section = '';
    var hasInterface = false;
    var hasPeer = false;
    final ifaceKeys = <String>{};
    final peerKeys = <String>{};
    var interfaceEnd = -1;

    for (var i = 0; i < lines.length; i++) {
      final clean = _stripComment(lines[i]).trim();
      if (clean.startsWith('[') && clean.endsWith(']')) {
        if (section == 'interface' && interfaceEnd < 0) interfaceEnd = i;
        section = clean.substring(1, clean.length - 1).trim().toLowerCase();
        if (section == 'interface') hasInterface = true;
        if (section == 'peer') hasPeer = true;
        continue;
      }
      final eq = clean.indexOf('=');
      if (eq <= 0) continue;
      final k = clean.substring(0, eq).trim().toLowerCase();
      if (section == 'interface') ifaceKeys.add(k);
      if (section == 'peer') peerKeys.add(k);
    }
    if (section == 'interface' && interfaceEnd < 0) interfaceEnd = lines.length;

    if (!hasInterface) {
      final pair = generateKeyPair();
      lines.insertAll(0, [
        '[Interface]',
        'PrivateKey = ${pair.privateKey}',
        'Address = 10.8.0.2/32',
        'DNS = 1.1.1.1',
        'MTU = 1420',
        '',
      ]);
    } else {
      final additions = <String>[];
      if (!ifaceKeys.contains('privatekey')) {
        additions.add('PrivateKey = ${generateKeyPair().privateKey}');
      }
      if (!ifaceKeys.contains('address')) additions.add('Address = 10.8.0.2/32');
      if (!ifaceKeys.contains('dns')) additions.add('DNS = 1.1.1.1');
      if (!ifaceKeys.contains('mtu')) additions.add('MTU = 1420');
      if (additions.isNotEmpty) {
        var insertAt = interfaceEnd;
        while (insertAt > 0 && lines[insertAt - 1].trim().isEmpty) {
          insertAt--;
        }
        lines.insertAll(insertAt, additions);
      }
    }

    if (!hasPeer) {
      if (lines.isNotEmpty && lines.last.trim().isNotEmpty) lines.add('');
      lines.addAll([
        '[Peer]',
        'PublicKey = ',
        'Endpoint = :51820',
        'AllowedIPs = 0.0.0.0/0, ::/0',
        'PersistentKeepalive = 25',
      ]);
    } else {
      final peerAdditions = <String>[];
      if (!peerKeys.contains('publickey')) peerAdditions.add('PublicKey = ');
      if (!peerKeys.contains('endpoint')) peerAdditions.add('Endpoint = :51820');
      if (!peerKeys.contains('allowedips')) peerAdditions.add('AllowedIPs = 0.0.0.0/0, ::/0');
      if (peerAdditions.isNotEmpty) lines.addAll(peerAdditions);
    }

    return '${lines.join('\n').trimRight()}\n';
  }

  static String _stripComment(String line) {
    final hash = line.indexOf('#');
    return hash < 0 ? line : line.substring(0, hash);
  }

  static void _clamp(Uint8List k) {
    k[0] &= 248;
    k[31] &= 127;
    k[31] |= 64;
  }

  static bool _isAllZero(Uint8List bytes) {
    for (final b in bytes) {
      if (b != 0) return false;
    }
    return true;
  }

  static BigInt _decodeLittleEndian(Uint8List bytes) {
    var n = BigInt.zero;
    for (var i = 31; i >= 0; i--) {
      n = (n << 8) | BigInt.from(bytes[i]);
    }
    return n;
  }

  static Uint8List _encodeLittleEndian(BigInt n) {
    final out = Uint8List(32);
    var v = n % _p;
    for (var i = 0; i < 32; i++) {
      out[i] = (v & BigInt.from(0xff)).toInt();
      v >>= 8;
    }
    return out;
  }

  static Uint8List _x25519(Uint8List scalar, Uint8List uCoord) {
    final clamped = Uint8List.fromList(scalar);
    _clamp(clamped);
    final k = _decodeLittleEndian(clamped);

    final uBytes = Uint8List.fromList(uCoord);
    uBytes[31] &= 127;
    final x1 = _decodeLittleEndian(uBytes) % _p;

    var x2 = BigInt.one;
    var z2 = BigInt.zero;
    var x3 = x1;
    var z3 = BigInt.one;
    var swap = 0;

    for (var t = 254; t >= 0; t--) {
      final kt = ((k >> t) & BigInt.one).toInt();
      swap ^= kt;
      if (swap == 1) {
        final tx = x2;
        x2 = x3;
        x3 = tx;
        final tz = z2;
        z2 = z3;
        z3 = tz;
      }
      swap = kt;

      final a = (x2 + z2) % _p;
      final aa = (a * a) % _p;
      final b = (x2 - z2) % _p;
      final bb = (b * b) % _p;
      final e = (aa - bb) % _p;
      final c = (x3 + z3) % _p;
      final d = (x3 - z3) % _p;
      final da = (d * a) % _p;
      final cb = (c * b) % _p;

      final sum = (da + cb) % _p;
      final diff = (da - cb) % _p;
      x3 = (sum * sum) % _p;
      z3 = (x1 * ((diff * diff) % _p)) % _p;
      x2 = (aa * bb) % _p;
      z2 = (e * ((aa + _a24 * e) % _p)) % _p;
    }

    if (swap == 1) {
      final tx = x2;
      x2 = x3;
      x3 = tx;
      final tz = z2;
      z2 = z3;
      z3 = tz;
    }

    final result = (x2 * z2.modPow(_p - BigInt.two, _p)) % _p;
    return _encodeLittleEndian(result);
  }
}
