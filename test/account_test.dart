import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:cybervpn/src/api.dart';
import 'package:cybervpn/src/auth.dart';
import 'package:cybervpn/src/home.dart';
import 'package:cybervpn/src/sign_in.dart';
import 'package:cybervpn/src/state.dart';
import 'package:cybervpn/src/vpn.dart';
import 'package:cybervpn/src/wg_crypto.dart';

const _serverKey = 'xTIBA5rboUvnH4htodjb6e697QjLERt1NAB4mZqp8Dg=';

Map<String, dynamic> _registration({String address = '10.8.0.100/32'}) => {
      'address': address,
      'dns': '1.1.1.1',
      'mtu': 1420,
      'allowed_ips': '0.0.0.0/0, ::/0',
      'server': {
        'name': 'Azure',
        'country': 'KR',
        'endpoint': '203.0.113.5:51820',
        'public_key': _serverKey,
      },
    };

class _FakeAuth extends GoogleAuth {
  String email = 'alice@example.com';
  bool fail = false;
  bool signedOut = false;

  @override
  Future<GoogleUser> signIn() async {
    if (fail) throw const AuthException('Google sign-in did not complete.');
    return GoogleUser(email: email, idToken: 'google-token');
  }

  @override
  Future<void> signOut() async => signedOut = true;
}

class _FakeApi extends CyberApi {
  final registered = <String>[];
  final revoked = <String>[];
  bool offline = false;

  @override
  Future<String> login(Uri base, String googleIdToken) async {
    if (offline) throw const ApiException("Couldn't reach vpn.example.com.");
    expect(googleIdToken, 'google-token');
    return 'api-token';
  }

  @override
  Future<Registration> register(Uri base, String token, String publicKey) async {
    registered.add(publicKey);
    return Registration.fromJson(_registration());
  }

  @override
  Future<void> revoke(Uri base, String token, String publicKey) async {
    if (offline) throw const ApiException("Couldn't reach vpn.example.com.");
    expect(token, 'api-token');
    revoked.add(publicKey);
  }
}

void main() {
  group('CyberApi', () {
    test('requires https except on this device', () {
      expect(CyberApi.parseUrl('vpn.example.com').toString(), 'https://vpn.example.com');
      expect(CyberApi.parseUrl(' https://vpn.example.com/x?y ').toString(), 'https://vpn.example.com');
      expect(CyberApi.parseUrl('http://vpn.example.com'), isNull);
      expect(CyberApi.parseUrl('https://user@vpn.example.com'), isNull);
      expect(CyberApi.parseUrl(''), isNull);
      expect(CyberApi.parseUrl('http://127.0.0.1:8000').toString(), 'http://127.0.0.1:8000');
    });

    test('talks to a server and reports its errors', () async {
      // The test framework blocks real connections by default.
      final blocked = HttpOverrides.current;
      HttpOverrides.global = null;
      addTearDown(() => HttpOverrides.global = blocked);
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => server.close(force: true));
      final seen = <String>[];
      server.listen((req) async {
        final body = await utf8.decodeStream(req);
        seen.add('${req.method} ${req.uri.path} ${req.headers.value('authorization')} $body');
        final res = req.response..headers.contentType = ContentType.json;
        switch (req.uri.path) {
          case '/api/auth/google':
            res.write('{"token":"t"}');
          case '/api/vpn/connect':
            res.write(jsonEncode(_registration()));
          default:
            res.statusCode = 401;
            res.write('{"detail":"Session expired. Sign in again."}');
        }
        await res.close();
      });
      final base = CyberApi.parseUrl('http://127.0.0.1:${server.port}')!;
      final api = CyberApi();
      expect(await api.login(base, 'g'), 't');
      expect((await api.register(base, 't', 'PUB')).address, '10.8.0.100/32');
      expect(seen.last, 'POST /api/vpn/connect Bearer t {"public_key":"PUB"}');
      await expectLater(
        api.revoke(base, 't', 'PUB'),
        throwsA(isA<ApiException>().having((e) => e.message, 'message', contains('Session expired'))),
      );
      await server.close(force: true);
      await expectLater(api.login(base, 'g'), throwsA(isA<ApiException>()));
    });

    test('a server cannot add config lines', () {
      expect(() => Registration.fromJson(_registration(address: '10.8.0.9/32\nDNS = 6.6.6.6')),
          throwsA(isA<ApiException>()));
    });
  });

  group('signed in', () {
    const channel = MethodChannel('cybervpn/wg');
    late String? stored;
    late bool screenLockOk;
    late List<String> calls;
    late _FakeAuth auth;
    late _FakeApi api;
    late AppState app;

    setUp(() {
      final binding = TestWidgetsFlutterBinding.ensureInitialized();
      stored = null;
      screenLockOk = true;
      calls = [];
      auth = _FakeAuth();
      api = _FakeApi();
      app = AppState(auth: auth, api: api);
      binding.defaultBinaryMessenger.setMockMethodCallHandler(channel, (call) async {
        calls.add(call.method);
        switch (call.method) {
          case 'confirmScreenLock':
            return screenLockOk;
          case 'saveStore':
            stored = (call.arguments as Map)['json'] as String;
            return null;
          case 'loadStore':
            return stored;
          case 'status':
            return <String, dynamic>{'state': 'DOWN'};
          default:
            return null;
        }
      });
      addTearDown(() => binding.defaultBinaryMessenger.setMockMethodCallHandler(channel, null));
    });

    test('sign-in is remembered and sign-out locks again', () async {
      expect(await app.signIn(), isNull);
      final reopened = AppState(auth: auth, api: api);
      await reopened.init();
      expect(reopened.userEmail, 'alice@example.com');
      expect(await reopened.signOut(), isNull);
      expect(auth.signedOut, isTrue);
      expect((jsonDecode(stored!) as Map)['user'], isNull);
      reopened.dispose();
    });

    test('adds a server with a key made on the phone, and keeps it next time', () async {
      expect(await app.addManagedServer('vpn.example.com'), isNull);
      final s = app.servers.single;
      expect(s.name, 'Azure');
      expect(s.endpoint, '203.0.113.5:51820');
      expect(Server.quickCheck(s.config), isNull);
      expect(api.registered.single, WgCrypto.publicKeyFromConfig(s.config));
      expect(Server.fromJson(s.toJson()).account?.token, 'api-token');

      expect(await app.addManagedServer('vpn.example.com'), isNull);
      expect(app.servers, hasLength(1));
      expect(api.registered.toSet(), hasLength(1));
    });

    test('removing a managed server revokes its key', () async {
      await app.addManagedServer('vpn.example.com');
      expect(await app.removeServer(app.servers.single.id), isNull);
      expect(api.revoked, api.registered);
      expect(app.servers, isEmpty);
    });

    test('an unreachable server can still be removed, with a warning', () async {
      await app.addManagedServer('vpn.example.com');
      api.offline = true;
      final note = await app.removeServer(app.servers.single.id);
      expect(note?.text, contains("Couldn't reach"));
      expect(app.servers, isEmpty);
    });

    test('another Google account cannot open the saved servers', () async {
      await app.addManagedServer('vpn.example.com');
      await app.signOut();
      expect(calls, contains('forgetLast'));
      auth.email = 'mallory@example.com';
      expect(await app.signIn(), contains('another Google account'));
      expect(app.userEmail, isNull);

      // Also after a restart.
      final reopened = AppState(auth: auth, api: api);
      await reopened.init();
      expect(await reopened.signIn(), contains('another Google account'));
      auth.email = 'alice@example.com';
      expect(await reopened.signIn(), isNull);
      expect(reopened.servers, hasLength(1));
      reopened.dispose();
    });

    test('locks on start and after a minute away, but not sooner', () async {
      await app.signIn();
      expect(app.locked, isFalse);
      final reopened = AppState(auth: auth, api: api);
      await reopened.init();
      expect(reopened.locked, isTrue);
      screenLockOk = false;
      expect(await reopened.unlock(), isNotNull);
      expect(await reopened.setAppLock(false), isNotNull);
      expect(reopened.appLock, isTrue);
      expect(reopened.locked, isTrue);
      screenLockOk = true;
      expect(await reopened.unlock(), isNull);

      var now = DateTime(2026);
      reopened.clock = () => now;
      reopened.wentAway();
      now = now.add(const Duration(seconds: 59));
      reopened.cameBack();
      expect(reopened.locked, isFalse);
      reopened.wentAway();
      now = now.add(const Duration(seconds: 61));
      reopened.cameBack();
      expect(reopened.locked, isTrue);
      reopened.dispose();
    });

    testWidgets('the lock also covers screens opened on top', (tester) async {
      app
        ..userEmail = 'alice@example.com'
        ..loaded = true;
      await tester.pumpWidget(MaterialApp(
        builder: (_, child) => LockGate(app: app, child: child!),
        home: const Text('home'),
      ));
      tester.state<NavigatorState>(find.byType(Navigator)).push(
            MaterialPageRoute<void>(builder: (_) => const Text('private key')),
          );
      await tester.pumpAndSettle();
      expect(find.text('private key'), findsOneWidget);

      screenLockOk = false;
      var now = DateTime(2026);
      app.clock = () => now;
      app.wentAway();
      now = now.add(const Duration(minutes: 2));
      app.cameBack();
      await tester.pump();
      await tester.pump();
      expect(find.text('private key'), findsNothing);
      expect(find.text('CyberVPN is still locked.'), findsOneWidget);

      screenLockOk = true;
      await tester.tap(find.text('Unlock'));
      await tester.pump();
      await tester.pump();
      expect(find.text('private key'), findsOneWidget);
    });

    testWidgets('the app opens only after Google sign-in', (tester) async {
      await tester.pumpWidget(MaterialApp(home: AuthGate(app: app)));
      expect(find.byType(HomeScreen), findsNothing);

      app.loaded = true;
      auth.fail = true;
      await tester.pumpWidget(MaterialApp(key: UniqueKey(), home: AuthGate(app: app)));
      await tester.tap(find.text('Continue with Google'));
      await tester.pump();
      await tester.pump();
      expect(find.text('Google sign-in did not complete.'), findsOneWidget);
      expect(find.byType(HomeScreen), findsNothing);

      auth.fail = false;
      await tester.tap(find.text('Continue with Google'));
      await tester.pump();
      await tester.pump();
      expect(find.byType(HomeScreen), findsOneWidget);
      expect(find.byType(SignInScreen), findsNothing);
    });
  });
}
