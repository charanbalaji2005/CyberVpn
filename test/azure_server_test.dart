import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:cybervpn/src/azure_server.dart';
import 'package:cybervpn/src/servers.dart';
import 'package:cybervpn/src/state.dart';
import 'package:cybervpn/src/vpn.dart';
import 'package:cybervpn/src/wg_crypto.dart';

void main() {
  final binding = TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel('cybervpn/wg');

  late Map<String, dynamic> native;
  late List<String> connects;

  setUp(() {
    native = {'state': 'DOWN'};
    connects = [];
    binding.defaultBinaryMessenger.setMockMethodCallHandler(channel, (call) async {
      switch (call.method) {
        case 'status':
          return native;
        case 'connect':
          connects.add((call.arguments as Map)['config'] as String);
          return null;
        case 'prepare':
          return true;
        default:
          return null;
      }
    });
  });

  tearDown(() => binding.defaultBinaryMessenger.setMockMethodCallHandler(channel, null));

  group('Azure server profile', () {
    test('contains no private key and is refused until one is filled in', () {
      expect(WgCrypto.extractPrivateKey(AzureServer.template), isNull);
      expect(Server.quickCheck(AzureServer.template), contains('PrivateKey is empty'));

      final key = WgCrypto.generateKeyPair().privateKey;
      final filled = WgCrypto.withPrivateKey(AzureServer.template, key);
      expect(Server.quickCheck(filled), isNull);
      expect(WgCrypto.extractPrivateKey(filled), key);
      expect(Server(id: '1', name: 'n', config: filled).host, '20.249.15.56');
    });

    test('recognises configs by the server public key', () {
      expect(AzureServer.matches(AzureServer.template), isTrue);
      expect(AzureServer.matches('[Peer]\nPublicKey = xTIBA5rboUvnH4htodjb6e697QjLERt1NAB4mZqp8Dg='), isFalse);
    });

    testWidgets('add sheet opens the prefilled editor', (tester) async {
      final app = AppState();
      await tester.pumpWidget(MaterialApp(
        home: Builder(
          builder: (context) => TextButton(
            onPressed: () => showAddServerSheet(context, app),
            child: const Text('Open'),
          ),
        ),
      ));
      await tester.tap(find.text('Open'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 500));
      await tester.tap(find.text('CyberVPN Korea'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 500));

      final fields = tester.widgetList<TextField>(find.byType(TextField)).toList();
      expect(fields.map((f) => f.controller!.text),
          containsAll(<String>['CyberVPN Korea', 'KR', AzureServer.template.trimRight()]));
      expect(app.servers, isEmpty); // nothing saved until the user does
    });
  });

  group('DNS leak block', () {
    const full = '[Interface]\nPrivateKey = x\n\n[Peer]\nAllowedIPs = 0.0.0.0/0\n';

    test('adds DNS to full tunnels that have none', () {
      final out = withDnsLeakBlock(full);
      expect(out, startsWith('[Interface]\nDNS = 1.1.1.1\n'));
      expect(withDnsLeakBlock(out), out);
    });

    test('keeps the configured DNS and leaves split tunnels alone', () {
      expect(withDnsLeakBlock(AzureServer.template), AzureServer.template);
      const split = '[Interface]\nPrivateKey = x\n\n[Peer]\nAllowedIPs = 10.0.0.0/8\n';
      expect(withDnsLeakBlock(split), split);
    });
  });

  group('auto-reconnect', () {
    late AppState app;
    late DateTime now;

    Future<void> pollAfter(int seconds) async {
      now = now.add(Duration(seconds: seconds));
      await app.poll();
    }

    Map<String, dynamic> up({required int handshakeAgeSeconds, bool online = true}) => {
          'state': 'UP',
          'handshake': DateTime.now().millisecondsSinceEpoch - handshakeAgeSeconds * 1000,
          'online': online,
        };

    setUp(() {
      now = DateTime(2026);
      app = AppState()..clock = () => now;
      app.servers.add(Server(id: 's', name: 'n', config: AzureServer.template));
      app.activeId = 's';
    });

    test('restarts a dead tunnel after a grace period, then backs off', () async {
      native = up(handshakeAgeSeconds: 600);
      await pollAfter(0);
      await pollAfter(44);
      expect(connects, isEmpty);
      await pollAfter(1);
      expect(connects, hasLength(1));
      expect(app.busy, isFalse);
      expect(app.activeId, 's');

      await pollAfter(1);
      await pollAfter(89);
      expect(connects, hasLength(1));
      await pollAfter(1);
      expect(connects, hasLength(2));
    });

    test('leaves a healthy tunnel alone', () async {
      native = up(handshakeAgeSeconds: 5);
      for (var i = 0; i < 5; i++) {
        await pollAfter(300);
      }
      expect(connects, isEmpty);
    });

    test('waits while the phone is offline and restarts the grace period after', () async {
      native = up(handshakeAgeSeconds: 600, online: false);
      for (var i = 0; i < 5; i++) {
        await pollAfter(300);
      }
      expect(connects, isEmpty);
      native = up(handshakeAgeSeconds: 600);
      await pollAfter(1);
      await pollAfter(30);
      expect(connects, isEmpty);
    });

    test('never restarts from the background', () async {
      binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
      addTearDown(() => binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed));
      native = up(handshakeAgeSeconds: 600);
      for (var i = 0; i < 5; i++) {
        await pollAfter(300);
      }
      expect(connects, isEmpty);
    });

    test('session time comes from the tunnel itself', () async {
      final since = DateTime.now().millisecondsSinceEpoch - 90 * 1000;
      native = {...up(handshakeAgeSeconds: 5), 'since': since};
      await pollAfter(0);
      expect(app.uptimeSeconds, inInclusiveRange(90, 92));
    });
  });
}
