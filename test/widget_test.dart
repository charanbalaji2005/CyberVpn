import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:cybervpn/src/home.dart' show fmtBytes, fmtClock, fmtDur, fmtRate;
import 'package:cybervpn/src/locations.dart';
import 'package:cybervpn/src/oracle_guide.dart';
import 'package:cybervpn/src/state.dart';
import 'package:cybervpn/src/tunnel_editor.dart';
import 'package:cybervpn/src/vpn.dart';
import 'package:cybervpn/src/wg_crypto.dart';

const _conf = '''
[Interface]
PrivateKey = yAnz5TF+lXXJte14tji3zlMNq+hd2rYUIgJBgB3fBmk=
Address = 10.8.0.2/32
DNS = 1.1.1.1

[Peer]
PublicKey = xTIBA5rboUvnH4htodjb6e697QjLERt1NAB4mZqp8Dg=
Endpoint = 152.67.13.88:51820
AllowedIPs = 0.0.0.0/0
''';

String _hexToBase64(String hex) {
  final out = Uint8List(hex.length ~/ 2);
  for (var i = 0; i < out.length; i++) {
    out[i] = int.parse(hex.substring(i * 2, i * 2 + 2), radix: 16);
  }
  return base64.encode(out);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('server parses endpoint and host', () {
    final s = Server(id: '1', name: 'Oracle · Mumbai', config: _conf);
    expect(s.endpoint, '152.67.13.88:51820');
    expect(s.host, '152.67.13.88');
    expect(s.initials, 'OM');
  });

  test('IPv6 endpoint host', () {
    final s = Server(id: '2', name: 'v6', config: 'Endpoint = [2001:db8::1]:51820');
    expect(s.host, '2001:db8::1');
  });

  test('quick check accepts a full config and names what is missing', () {
    expect(Server.quickCheck(_conf), isNull);
    expect(Server.quickCheck('[Interface]\nPrivateKey = x'), contains('Endpoint'));
    expect(Server.quickCheck(''), isNotNull);
  });

  test('round-trips JSON', () {
    final s = Server.fromJson(Server(id: 'a', name: 'n', config: _conf).toJson());
    expect(s.config, _conf);
  });

  test('formatting', () {
    expect(fmtBytes(0), '0 B');
    expect(fmtBytes(1536), '1.5 KB');
    expect(fmtDur(65), '1:05');
    expect(fmtDur(3725), '1:02:05');
  });

  test('session clock and rates', () {
    expect(fmtClock(0), '00:00:00');
    expect(fmtClock(3725), '01:02:05');
    expect(fmtRate(2048), '2.0 KB/s');
  });

  test('IPv6 leak block adds ::/0 only to full-tunnel peers', () {
    final out = withIpv6LeakBlock(_conf);
    expect(out, contains('AllowedIPs = 0.0.0.0/0, ::/0'));
    expect(withIpv6LeakBlock(out), out); // idempotent
    const split = 'AllowedIPs = 10.0.0.0/8';
    expect(withIpv6LeakBlock(split), split); // split tunnels untouched
  });

  test('country flags', () {
    expect(flagEmoji('in'), '\u{1F1EE}\u{1F1F3}');
    expect(flagEmoji('XYZ'), isNull);
    expect(flagEmoji(null), isNull);
  });

  test('country survives JSON round-trip', () {
    final s = Server.fromJson(Server(id: 'a', name: 'n', config: _conf, country: 'DE').toJson());
    expect(s.country, 'DE');
  });

  group('WgCrypto', () {
    test('derives exact WireGuard public key from private key', () {
      expect(
        WgCrypto.publicKeyFromPrivate('UJp334YefSHaC0zDgT5deToucmS7ElOV1ReTtz47kUU='),
        'hEHea686y5F5XC1tNlSuJe4ml4A/9FBQPmIfbTkwjAM=',
      );
      // RFC 7748 Section 6.1 Alice keypair test vector
      final rfcPriv = _hexToBase64('77076d0a7318a57d3c16c17251b26645df4c2f87ebc0992ab177fba51db92c2a');
      final rfcPub = _hexToBase64('8520f0098930a754748b7ddcb43ef75a0dbf3a0d26381af4eba4a98eaa9b4e6a');
      expect(WgCrypto.publicKeyFromPrivate(rfcPriv), rfcPub);
    });

    test('rejects invalid and zero private keys', () {
      expect(WgCrypto.publicKeyFromPrivate(''), isNull);
      expect(WgCrypto.publicKeyFromPrivate('not-a-key'), isNull);
      expect(WgCrypto.publicKeyFromPrivate(base64.encode(Uint8List(32))), isNull);
      expect(WgCrypto.publicKeyFromPrivate(base64.encode(Uint8List(31))), isNull);
    });

    test('generates valid keypairs and extracts from [Interface] only', () {
      final pair = WgCrypto.generateKeyPair();
      expect(pair.privateKey.length, 44);
      expect(pair.publicKey.length, 44);
      expect(WgCrypto.publicKeyFromPrivate(pair.privateKey), pair.publicKey);

      final cfg = '[Interface]\nPrivateKey = ${pair.privateKey}\n\n[Peer]\nPublicKey = xTIBA5rboUvnH4htodjb6e697QjLERt1NAB4mZqp8Dg=\n';
      expect(WgCrypto.extractPrivateKey(cfg), pair.privateKey);
      expect(WgCrypto.publicKeyFromConfig(cfg), pair.publicKey);

      final peerOnly = '[Peer]\nPrivateKey = ${'A' * 43}=\n';
      expect(WgCrypto.extractPrivateKey(peerOnly), isNull);
    });

    test('withPrivateKey replaces or inserts cleanly and insertMissingTemplate preserves key', () {
      const seedPriv = 'UJp334YefSHaC0zDgT5deToucmS7ElOV1ReTtz47kUU=';
      final replaced = WgCrypto.withPrivateKey(_conf, seedPriv);
      expect(WgCrypto.extractPrivateKey(replaced), seedPriv);
      expect(replaced, contains('Endpoint = 152.67.13.88:51820'));

      final minimal = '[Interface]\nPrivateKey = $seedPriv\n';
      final templated = WgCrypto.insertMissingTemplate(minimal);
      expect(WgCrypto.extractPrivateKey(templated), seedPriv);
      expect(Server.quickCheck(templated), isNull);
    });
  });

  test('WireGuardConfigController.tokenize preserves text verbatim and styles sections/keys', () {
    const sample = '[Interface]  # client\r\nPrivateKey = UJp334YefSHaC0zDgT5deToucmS7ElOV1ReTtz47kUU=\n\n[Peer]\nEndpoint = 1.2.3.4:51820';
    final spans = WireGuardConfigController.tokenize(sample);
    final combined = TextSpan(children: spans).toPlainText();
    expect(combined, sample);
    expect(spans.first.style?.color, isNotNull);
  });

  group('TunnelEditorScreen widget', () {
    const ch = MethodChannel('cybervpn/wg');

    setUp(() {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(ch, (call) async {
        switch (call.method) {
          case 'validate':
            return null;
          case 'saveStore':
            return null;
          case 'loadStore':
            return null;
          case 'status':
            return <String, dynamic>{'state': 'DOWN'};
          default:
            return null;
        }
      });
    });

    tearDown(() {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(ch, null);
    });

    testWidgets('new tunnel generates keypair, updates public key, and inserts template', (tester) async {
      final app = AppState();
      await tester.pumpWidget(
        MaterialApp(home: TunnelEditorScreen(app: app)),
      );

      expect(find.text('New tunnel'), findsOneWidget);
      expect(find.text('Public key'), findsOneWidget);

      final fields = tester.widgetList<TextField>(find.byType(TextField)).toList();
      final confField = fields[2];
      final initialText = confField.controller!.text;
      final initialPub = WgCrypto.publicKeyFromConfig(initialText);
      expect(initialPub, isNotNull);
      expect(find.text(initialPub!), findsOneWidget);

      await tester.tap(find.text('New key'));
      await tester.pump();

      final newText = confField.controller!.text;
      final newPub = WgCrypto.publicKeyFromConfig(newText);
      expect(newPub, isNotNull);
      expect(newPub, isNot(initialPub));
      expect(find.text(newPub!), findsOneWidget);

      await tester.tap(find.text('Template'));
      await tester.pump();
      expect(confField.controller!.text, contains('[Peer]'));
      expect(WgCrypto.publicKeyFromConfig(confField.controller!.text), newPub);
    });

    testWidgets('edit tunnel updates server name, country, and config', (tester) async {
      final app = AppState();
      final server = Server(id: 's1', name: 'OldName', config: _conf, country: 'US');
      app.servers.add(server);
      app.selectedId = server.id;

      await tester.pumpWidget(
        MaterialApp(
          home: Builder(
            builder: (context) => Scaffold(
              body: ElevatedButton(
                onPressed: () => openTunnelEditor(context, app, server: server),
                child: const Text('Open'),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('Open'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));

      expect(find.text('Edit tunnel'), findsOneWidget);
      final originalPub = WgCrypto.publicKeyFromConfig(_conf)!;
      expect(find.text(originalPub), findsOneWidget);

      final fields = tester.widgetList<TextField>(find.byType(TextField)).toList();
      await tester.enterText(find.byWidget(fields[0]), 'CyberVpn');
      await tester.enterText(find.byWidget(fields[1]), 'DE');
      final updatedConf = WgCrypto.withPrivateKey(
        _conf,
        'UJp334YefSHaC0zDgT5deToucmS7ElOV1ReTtz47kUU=',
      );
      await tester.enterText(find.byWidget(fields[2]), updatedConf);
      await tester.pump();

      expect(find.text('hEHea686y5F5XC1tNlSuJe4ml4A/9FBQPmIfbTkwjAM='), findsOneWidget);

      await tester.tap(find.text('Save'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));

      expect(find.text('Open'), findsOneWidget);
      expect(server.name, 'CyberVpn');
      expect(server.country, 'DE');
      expect(
        WgCrypto.publicKeyFromConfig(server.config),
        'hEHea686y5F5XC1tNlSuJe4ml4A/9FBQPmIfbTkwjAM=',
      );
    });

    testWidgets('locations screen opens Edit tunnel and supports removing server', (tester) async {
      final app = AppState();
      final server = Server(id: 's1', name: 'CyberVpn', config: _conf, country: 'IN');
      app.servers.add(server);
      app.selectedId = server.id;

      await tester.pumpWidget(
        MaterialApp(home: LocationsScreen(app: app)),
      );

      expect(find.text('New tunnel'), findsOneWidget);
      await tester.tap(find.byTooltip('Edit'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));

      expect(find.text('Edit tunnel'), findsOneWidget);
      await tester.tap(find.text('Remove'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));

      expect(app.servers, isEmpty);
      expect(find.text('Select location'), findsOneWidget);
    });
  });

  testWidgets('cloud setup guide switches between Oracle Cloud and Microsoft Azure', (tester) async {
    await tester.pumpWidget(const MaterialApp(home: OracleGuideScreen()));

    expect(find.text('Cloud server setup'), findsOneWidget);
    expect(find.text('Oracle Cloud'), findsOneWidget);
    expect(find.text('Microsoft Azure'), findsOneWidget);

    await tester.tap(find.text('Microsoft Azure'));
    await tester.pump();

    expect(find.text('Create the Azure VM'), findsOneWidget);

    final fields = tester.widgetList<TextField>(find.byType(TextField)).toList();
    await tester.enterText(find.byWidget(fields[0]), '20.198.10.20');
    await tester.pump();

    await tester.scrollUntilVisible(
      find.textContaining('server_setup_azure.sh'),
      250,
      scrollable: find.byType(Scrollable).first,
    );
    expect(find.textContaining('azureuser@20.198.10.20'), findsWidgets);
    expect(find.textContaining('server_setup_azure.sh'), findsWidgets);
  });
}
