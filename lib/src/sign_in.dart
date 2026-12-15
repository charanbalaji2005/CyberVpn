import 'package:flutter/material.dart';

import 'background.dart';
import 'glass.dart';
import 'home.dart';
import 'servers.dart' show showGlassSheet;
import 'state.dart';
import 'vpn.dart';

/// Nothing in the app is reachable until someone has signed in with Google.
class AuthGate extends StatelessWidget {
  const AuthGate({super.key, required this.app});
  final AppState app;

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: app,
      builder: (context, _) {
        if (!app.loaded) return const Scaffold(backgroundColor: Palette.night);
        return app.userEmail == null ? SignInScreen(app: app) : HomeScreen(app: app);
      },
    );
  }
}

/// Covers every screen, including open sheets, while the app is locked.
/// Goes in MaterialApp.builder, above the navigator.
class LockGate extends StatefulWidget {
  const LockGate({super.key, required this.app, required this.child});
  final AppState app;
  final Widget child;

  @override
  State<LockGate> createState() => _LockGateState();
}

class _LockGateState extends State<LockGate> with WidgetsBindingObserver {
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.hidden || state == AppLifecycleState.paused) widget.app.wentAway();
    if (state == AppLifecycleState.resumed) widget.app.cameBack();
  }

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: widget.app,
      builder: (context, _) {
        final locked = widget.app.locked;
        return Stack(
          fit: StackFit.expand,
          children: [
            // Kept alive but hidden, so unfinished work is still there afterwards.
            Offstage(offstage: locked, child: ExcludeFocus(excluding: locked, child: widget.child)),
            if (locked) _LockScreen(app: widget.app),
          ],
        );
      },
    );
  }
}

class _LockScreen extends StatefulWidget {
  const _LockScreen({required this.app});
  final AppState app;

  @override
  State<_LockScreen> createState() => _LockScreenState();
}

class _LockScreenState extends State<_LockScreen> {
  bool _working = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) => _unlock());
  }

  Future<void> _unlock() async {
    if (_working || !mounted) return;
    setState(() => _working = true);
    final error = await widget.app.unlock();
    if (!mounted) return;
    setState(() {
      _working = false;
      _error = error;
    });
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: Palette.night,
      body: Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Icon(Icons.lock_outline_rounded, size: 48, color: Palette.cyan),
            const SizedBox(height: 14),
            Text(_error ?? 'CyberVPN is locked.',
                textAlign: TextAlign.center, style: const TextStyle(fontSize: 14, color: Palette.ink2)),
            const SizedBox(height: 20),
            GlassButton(label: 'Unlock', icon: Icons.lock_open_rounded, tint: Palette.blue, onTap: _unlock),
          ],
        ),
      ),
    );
  }
}

/// Wrap anything that shows a private key: blocks screenshots, screen
/// recording and the recent-apps preview while it is on screen.
class HideFromScreenshots extends StatefulWidget {
  const HideFromScreenshots({super.key, required this.child});
  final Widget child;

  @override
  State<HideFromScreenshots> createState() => _HideFromScreenshotsState();
}

class _HideFromScreenshotsState extends State<HideFromScreenshots> {
  // Counted, because one such screen can open while another is closing.
  static int _visible = 0;

  static Future<void> _apply(bool on) async {
    try {
      await Vpn.hideFromScreenshots(on);
    } catch (_) {}
  }

  @override
  void initState() {
    super.initState();
    if (_visible++ == 0) _apply(true);
  }

  @override
  void dispose() {
    if (--_visible == 0) _apply(false);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => widget.child;
}

class SignInScreen extends StatefulWidget {
  const SignInScreen({super.key, required this.app});
  final AppState app;

  @override
  State<SignInScreen> createState() => _SignInScreenState();
}

class _SignInScreenState extends State<SignInScreen> {
  bool _working = false;
  String? _error;

  Future<void> _signIn() async {
    setState(() {
      _working = true;
      _error = null;
    });
    final error = await widget.app.signIn();
    if (!mounted) return;
    setState(() {
      _working = false;
      _error = error;
    });
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: Palette.night,
      body: Stack(
        children: [
          const Positioned.fill(child: LiquidBackground()),
          SafeArea(
            child: Center(
              child: SingleChildScrollView(
                padding: const EdgeInsets.all(24),
                child: ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 420),
                  child: Glass(
                    radius: 34,
                    padding: const EdgeInsets.fromLTRB(24, 32, 24, 28),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        const Icon(Icons.shield_outlined, size: 52, color: Palette.cyan),
                        const SizedBox(height: 16),
                        const Text('CyberVPN',
                            style: TextStyle(fontSize: 27, fontWeight: FontWeight.w800, color: Palette.ink)),
                        const SizedBox(height: 8),
                        const Text('Sign in to use your VPN.',
                            textAlign: TextAlign.center, style: TextStyle(fontSize: 14, color: Palette.ink2)),
                        const SizedBox(height: 26),
                        GlassButton(
                          label: _working ? 'Signing in…' : 'Continue with Google',
                          icon: Icons.login_rounded,
                          tint: Palette.blue,
                          onTap: _working ? null : _signIn,
                        ),
                        if (_error != null) ...[
                          const SizedBox(height: 18),
                          Text(_error!,
                              textAlign: TextAlign.center,
                              style: const TextStyle(color: Color(0xFFFFB3C4), fontSize: 13, height: 1.4)),
                        ],
                      ],
                    ),
                  ),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

/// Adds this phone to a server that runs the CyberVPN backend.
Future<void> showServerSignIn(BuildContext context, AppState app) {
  return showGlassSheet<void>(context, (_) => _ServerSignIn(app: app));
}

class _ServerSignIn extends StatefulWidget {
  const _ServerSignIn({required this.app});
  final AppState app;

  @override
  State<_ServerSignIn> createState() => _ServerSignInState();
}

class _ServerSignInState extends State<_ServerSignIn> {
  final _url = TextEditingController();
  bool _working = false;
  String? _error;

  @override
  void dispose() {
    _url.dispose();
    super.dispose();
  }

  Future<void> _submit() async {
    setState(() {
      _working = true;
      _error = null;
    });
    final error = await widget.app.addManagedServer(_url.text);
    if (!mounted) return;
    if (error != null) {
      setState(() {
        _working = false;
        _error = error;
      });
      return;
    }
    showGlassToast(context, 'Server added. Tap the orb to connect.', tint: Palette.ok);
    Navigator.of(context).pop();
  }

  @override
  Widget build(BuildContext context) {
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        const Text('Connect with Google',
            style: TextStyle(fontSize: 21, fontWeight: FontWeight.w700, color: Palette.ink)),
        const SizedBox(height: 6),
        const Text(
          'Enter your CyberVPN server address. This phone creates its own key and '
          'sends only the public half.',
          style: TextStyle(fontSize: 13.5, color: Palette.ink2, height: 1.45),
        ),
        const SizedBox(height: 14),
        GlassField(
          controller: _url,
          label: 'Server address',
          hint: 'vpn.example.com',
          keyboardType: TextInputType.url,
        ),
        if (_error != null) ...[
          const SizedBox(height: 10),
          Text(_error!, style: const TextStyle(color: Color(0xFFFFB3C4), fontSize: 13, height: 1.4)),
        ],
        const SizedBox(height: 14),
        Align(
          alignment: Alignment.centerRight,
          child: GlassButton(
            label: _working ? 'Connecting…' : 'Continue',
            tint: Palette.blue,
            onTap: _working ? null : _submit,
          ),
        ),
      ],
    );
  }
}
