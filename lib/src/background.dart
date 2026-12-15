import 'dart:math' as math;

import 'package:flutter/material.dart';

import 'glass.dart';

/// Deep-to-bright blue gradient with drifting light pools and a faint dot
/// globe. The glass panels blur and refract this, so it carries the look.
class LiquidBackground extends StatefulWidget {
  const LiquidBackground({super.key, this.energy = 0});

  /// 0 = idle, 1 = connected (light pools shift toward teal).
  final double energy;

  @override
  State<LiquidBackground> createState() => _LiquidBackgroundState();
}

class _LiquidBackgroundState extends State<LiquidBackground> with SingleTickerProviderStateMixin {
  late final AnimationController _c =
      AnimationController(vsync: this, duration: const Duration(seconds: 40))..repeat();

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    // Respect the system "remove animations" setting.
    final still = MediaQuery.maybeOf(context)?.disableAnimations ?? false;
    if (still && _c.isAnimating) _c.stop();
    if (!still && !_c.isAnimating) _c.repeat();
  }

  @override
  void dispose() {
    _c.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return RepaintBoundary(
      child: TweenAnimationBuilder<double>(
        tween: Tween<double>(end: widget.energy),
        duration: const Duration(milliseconds: 1400),
        curve: Curves.easeInOut,
        builder: (context, energy, _) => AnimatedBuilder(
          animation: _c,
          builder: (context, _) => CustomPaint(
            painter: _BluePainter(_c.value, energy),
            size: Size.infinite,
          ),
        ),
      ),
    );
  }
}

class _BluePainter extends CustomPainter {
  _BluePainter(this.t, this.energy);
  final double t;
  final double energy;

  @override
  void paint(Canvas canvas, Size size) {
    final rect = Offset.zero & size;
    final w = size.width, h = size.height, m = math.max(w, h);
    Color mix(Color idle, Color live) => Color.lerp(idle, live, energy)!;

    canvas.drawRect(
      rect,
      Paint()
        ..shader = LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: [
            mix(const Color(0xFF0B2C9E), const Color(0xFF0B3C8E)),
            mix(const Color(0xFF1659E8), const Color(0xFF0F7BD6)),
            mix(const Color(0xFF2E86FF), const Color(0xFF14A3C8)),
            const Color(0xFF0A1F66),
          ],
          stops: const [0, .38, .62, 1],
        ).createShader(rect),
    );

    final a = t * 2 * math.pi;
    void pool(double x, double y, double r, Color c, double o) {
      final center = Offset(x * w, y * h);
      canvas.drawCircle(
        center,
        r * m,
        Paint()
          ..shader = RadialGradient(colors: [fade(c, o), fade(c, o * .4), fade(c, 0)], stops: const [0, .5, 1])
              .createShader(Rect.fromCircle(center: center, radius: r * m)),
      );
    }

    pool(.12 + .08 * math.sin(a), .10 + .05 * math.cos(a), .55, const Color(0xFF7FB2FF), .45);
    pool(.92 + .05 * math.cos(a * 2), .28 + .07 * math.sin(a), .45, mix(const Color(0xFF8A7CFF), const Color(0xFF4FD8FF)), .40);
    pool(.50 + .10 * math.sin(a + 1.2), .46 + .04 * math.cos(a), .42, mix(const Color(0xFF55C8FF), const Color(0xFF3CF2B4)), .30 + .2 * energy);
    pool(.15 + .06 * math.cos(a + 2), .85 + .05 * math.sin(a * 2), .45, const Color(0xFF2F7BFF), .45);
    pool(.85 + .06 * math.sin(a + .7), .92, .40, mix(const Color(0xFF1B3FD0), const Color(0xFF00B6A0)), .45);

    // Dotted globe behind the connect button — refraction shows on the dots.
    final c = Offset(w / 2, h * .42);
    final radius = math.min(w, h) * .62;
    final rot = t * 2 * math.pi;
    final dot = Paint();
    for (var lat = -75; lat <= 75; lat += 10) {
      final phi = lat * math.pi / 180;
      final ringR = radius * math.cos(phi);
      final y = c.dy + radius * math.sin(phi) * .92;
      final count = math.max(6, (ringR / 9).round());
      for (var i = 0; i < count; i++) {
        final theta = i / count * 2 * math.pi + rot;
        final z = math.cos(theta);
        if (z < -0.05) continue; // back side
        final x = c.dx + ringR * math.sin(theta);
        dot.color = fade(Colors.white, .05 + .16 * z);
        canvas.drawCircle(Offset(x, y), 1.1 + .7 * z, dot);
      }
    }
  }

  @override
  bool shouldRepaint(_BluePainter old) => old.t != t || old.energy != energy;
}
