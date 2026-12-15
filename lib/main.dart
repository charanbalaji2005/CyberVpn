import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'src/glass.dart';
import 'src/sign_in.dart';
import 'src/state.dart';

void main() {
  WidgetsFlutterBinding.ensureInitialized();
  SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge);
  SystemChrome.setSystemUIOverlayStyle(const SystemUiOverlayStyle(
    statusBarColor: Colors.transparent,
    systemNavigationBarColor: Colors.transparent,
    statusBarIconBrightness: Brightness.light,
    systemNavigationBarIconBrightness: Brightness.light,
  ));
  runApp(const CyberVpnApp());
}

class CyberVpnApp extends StatefulWidget {
  const CyberVpnApp({super.key});

  @override
  State<CyberVpnApp> createState() => _CyberVpnAppState();
}

class _CyberVpnAppState extends State<CyberVpnApp> {
  final AppState _app = AppState();

  @override
  void initState() {
    super.initState();
    _app.init();
  }

  @override
  void dispose() {
    _app.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'CyberVPN',
      debugShowCheckedModeBanner: false,
      theme: ThemeData(
        useMaterial3: true,
        brightness: Brightness.dark,
        colorScheme: ColorScheme.fromSeed(seedColor: Palette.blue, brightness: Brightness.dark)
            .copyWith(surface: Palette.night, onSurface: Palette.ink, onSurfaceVariant: Palette.ink2),
        scaffoldBackgroundColor: Palette.night,
        splashFactory: NoSplash.splashFactory,
        highlightColor: Colors.transparent,
        tooltipTheme: TooltipThemeData(
          decoration: BoxDecoration(color: fade(Palette.deep, .95), borderRadius: BorderRadius.circular(10)),
          textStyle: const TextStyle(color: Palette.ink, fontSize: 12),
        ),
        textSelectionTheme: TextSelectionThemeData(
          cursorColor: Palette.cyan,
          selectionColor: fade(Palette.cyan, .35),
          selectionHandleColor: Palette.cyan,
        ),
      ),
      builder: (context, child) => LockGate(app: _app, child: child ?? const SizedBox()),
      home: AuthGate(app: _app),
    );
  }
}
