/// The deployed CyberVPN server on Microsoft Azure.
///
/// Only public details belong here. Anyone can read them out of the APK, and
/// they are useless without a client private key the server knows. Never add a
/// PrivateKey or PresharedKey to this file.
class AzureServer {
  static const name = 'CyberVPN Korea';
  static const country = 'KR';
  static const endpoint = '20.249.15.56:51820';
  static const publicKey = 'SOdeKlcU99Hc08oYhbbdWvIkbV5wtxR1QixrAWPQijE=';

  /// Everything except the private key, which the user supplies on the phone.
  static const template = '[Interface]\n'
      '# Paste your key, or tap New key and change Address\n'
      'PrivateKey = \n'
      'Address = 10.8.0.2/32\n'
      'DNS = 1.1.1.1\n'
      'MTU = 1280\n\n'
      '[Peer]\n'
      'PublicKey = $publicKey\n'
      'Endpoint = $endpoint\n'
      'AllowedIPs = 0.0.0.0/0, ::/0\n'
      'PersistentKeepalive = 25\n';

  static final RegExp _peerKey =
      RegExp(r'^\s*PublicKey\s*=\s*(\S+)', multiLine: true, caseSensitive: false);

  /// True when [config] is a client config for this server.
  static bool matches(String config) =>
      _peerKey.allMatches(config).any((m) => m.group(1) == publicKey);
}
