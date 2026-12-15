import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/material.dart';

import 'glass.dart';
import 'state.dart';

/// The big connect button: a liquid-glass disc inside two glass rings, with
/// ripples pulsing outward while connecting/connected and swirling light
/// inside once the tunnel has a live handshake.
class ConnectButton extends StatefulWidget {
  const ConnectButton({super.key, required this.phase, this.onTap, this.size = 230});

  final Phase phase;
  final VoidCallback? onTap;
  final double size;

  @override
  State<ConnectButton> createState() => _ConnectButtonState();
}

class _ConnectButtonState extends State<ConnectButton> with SingleTickerProviderStateMixin {
  late final AnimationController _c =
      AnimationController(vsync: this, duration: const Duration(seconds: 6))..repeat();

  @override
  void dispose() {
    _c.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final p = widget.phase;
    final size = widget.size;
    final live = p == Phase.connected || p == Phase.stale;
    final spinning = p == Phase.waiting || p == Phase.busy;
    final glow = switch (p) {
      Phase.connected => Palette.ok,
      Phase.stale || Phase.waiting => Palette.warn,
      Phase.busy => Palette.cyan,
      Phase.disconnected => Colors.white,
    };
    final disc = switch (p) {
      Phase.connected => const [Color(0xFF3CF2B4), Color(0xFF14B8D8)],
      Phase.stale => const [Color(0xFFFFC65C), Color(0xFFFF8A5C)],
      Phase.waiting || Phase.busy => const [Color(0xFF6FD3FF), Color(0xFF2F7BFF)],
      Phase.disconnected => const [Color(0x66FFFFFF), Color(0x1FFFFFFF)],
    };
    final inner = size * .64;

    return Semantics(
      button: true,
      label: live ? 'Disconnect' : 'Connect',
      child: Pressable(
        onTap: widget.onTap,
        scale: .94,
        child: SizedBox(
          width: size * 1.3,
          height: size * 1.3,
          child: Stack(
            alignment: Alignment.center,
            clipBehavior: Clip.none,
            children: [
              // Ripples.
              if (live || spinning)
                AnimatedBuilder(
                  animation: _c,
                  builder: (context, _) => CustomPaint(
                    size: Size.square(size * 1.3),
                    painter: _RipplePainter((_c.value * 3) % 1, glow, size * .5),
                  ),
                ),
              // Outer glass ring.
              SizedBox(
                width: size,
                height: size,
                child: Glass(radius: size / 2, padding: EdgeInsets.zero, blur: 16, strength: .75, child: const SizedBox.expand()),
              ),
              // Middle ring.
              SizedBox(
                width: size * .82,
                height: size * .82,
                child: Glass(radius: size * .41, padding: EdgeInsets.zero, blur: 12, strength: .9, shadow: false, child: const SizedBox.expand()),
              ),
              // Halo behind the disc.
              AnimatedContainer(
                duration: const Duration(milliseconds: 700),
                width: inner,
                height: inner,
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  boxShadow: [
                    BoxShadow(
                      color: fade(glow, live ? .75 : (spinning ? .5 : .25)),
                      blurRadius: live ? 46 : 28,
                      spreadRadius: live ? 6 : 0,
                    ),
                  ],
                ),
              ),
              // The liquid disc.
              SizedBox(
                width: inner,
                height: inner,
                child: ClipOval(
                  child: Stack(
                    fit: StackFit.expand,
                    children: [
                      AnimatedContainer(
                        duration: const Duration(milliseconds: 700),
                        decoration: BoxDecoration(
                          gradient: LinearGradient(
                            begin: Alignment.topLeft,
                            end: Alignment.bottomRight,
                            colors: disc,
                          ),
                        ),
                      ),
                      AnimatedOpacity(
                        opacity: live ? .8 : 0,
                        duration: const Duration(milliseconds: 900),
                        child: AnimatedBuilder(
                          animation: _c,
                          builder: (context, child) =>
                              Transform.rotate(angle: _c.value * 2 * math.pi, child: child),
                          child: Transform.scale(
                            scale: 1.6,
                            child: ImageFiltered(
                              imageFilter: ui.ImageFilter.blur(sigmaX: 18, sigmaY: 18),
                              child: const DecoratedBox(
                                decoration: BoxDecoration(
                                  gradient: SweepGradient(colors: [
                                    Color(0xFF3CF2B4),
                                    Color(0xFF4FD8FF),
                                    Color(0xFF2F7BFF),
                                    Color(0xFF00E1C2),
                                    Color(0xFF3CF2B4),
                                  ]),
                                ),
                              ),
                            ),
                          ),
                        ),
                      ),
                      if (spinning)
                        AnimatedBuilder(
                          animation: _c,
                          builder: (context, _) => CustomPaint(painter: _ArcPainter((_c.value * 5) % 1)),
                        ),
                      CustomPaint(painter: GlassRimPainter(radius: inner / 2, strength: 1.3)),
                      Center(
                        child: AnimatedScale(
                          scale: live ? 1.06 : 1,
                          duration: const Duration(milliseconds: 600),
                          curve: Curves.elasticOut,
                          child: Icon(
                            Icons.power_settings_new_rounded,
                            size: inner * .42,
                            color: Colors.white,
                            shadows: [Shadow(color: fade(Colors.black, .30), blurRadius: 12, offset: const Offset(0, 3))],
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _RipplePainter extends CustomPainter {
  _RipplePainter(this.t, this.color, this.base);
  final double t;
  final Color color;
  final double base;

  @override
  void paint(Canvas canvas, Size size) {
    final c = size.center(Offset.zero);
    for (var k = 0; k < 3; k++) {
      final p = (t + k / 3) % 1;
      final r = base * (1 + .28 * p);
      canvas.drawCircle(
        c,
        r,
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = 2
          ..color = fade(color, .45 * (1 - p)),
      );
    }
  }

  @override
  bool shouldRepaint(_RipplePainter old) => old.t != t || old.color != color;
}

class _ArcPainter extends CustomPainter {
  _ArcPainter(this.t);
  final double t;

  @override
  void paint(Canvas canvas, Size size) {
    final rect = Rect.fromCircle(center: size.center(Offset.zero), radius: size.shortestSide / 2 - 8);
    final start = t * 2 * math.pi;
    canvas.drawArc(
      rect,
      start,
      math.pi * 1.2,
      false,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 3.5
        ..strokeCap = StrokeCap.round
        ..shader = SweepGradient(
          colors: [fade(Colors.white, 0), fade(Colors.white, .95)],
          transform: GradientRotation(start),
        ).createShader(rect),
    );
  }

  @override
  bool shouldRepaint(_ArcPainter old) => old.t != t;
}
