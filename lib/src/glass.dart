import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/material.dart';

/// Colour with opacity, without the deprecated `withOpacity`.
Color fade(Color c, double opacity) =>
    c.withAlpha((opacity.clamp(0.0, 1.0) * 255).round());

class Palette {
  static const ink = Color(0xFFF0F0F0);
  static const ink2 = Color(0xFF9F9F9F);
  static const ink3 = Color(0xFF9F9F9F);
  static const ok = Color(0xFF3CF2B4);
  static const cyan = Color(0xFF4FD8FF);
  static const blue = Color(0xFF2F7BFF);
  static const violet = Color(0xFF6A7CFF);
  static const warn = Color(0xFFFFC65C);
  static const bad = Color(0xFFFF6B8B);
  static const night = Color(0xFF191919);
  static const deep = Color(0xFF202020);
}

/// A liquid-glass surface:
///  * frosted, saturated backdrop (BackdropFilter)
///  * a specular rim that is brightest on the lit top-left and bottom-right
///  * an inner sheen + a refracted bright lip along the bottom edge
///  * a soft drop shadow painted only OUTSIDE the shape, so the glass
///    itself never turns muddy.
class Glass extends StatelessWidget {
  const Glass({
    super.key,
    required this.child,
    this.radius = 28,
    this.padding = const EdgeInsets.all(16),
    this.blur = 24,
    this.tint,
    this.strength = 1,
    this.shadow = true,
  });

  final Widget child;
  final double radius;
  final EdgeInsetsGeometry padding;
  final double blur;
  final Color? tint;
  final double strength;
  final bool shadow;

  @override
  Widget build(BuildContext context) {
    final r = BorderRadius.circular(radius);
    final t = tint;
    final fill = t == null
        ? <Color>[
            fade(Colors.white, .17 * strength),
            fade(Colors.white, .07 * strength),
            fade(Colors.white, .04 * strength),
          ]
        : <Color>[fade(t, .32), fade(t, .12), fade(Colors.white, .04)];

    Widget glass = ClipRRect(
      borderRadius: r,
      child: BackdropFilter(
        filter: ui.ImageFilter.blur(sigmaX: blur, sigmaY: blur, tileMode: TileMode.mirror),
        child: CustomPaint(
          foregroundPainter: GlassRimPainter(radius: radius, strength: strength),
          child: DecoratedBox(
            decoration: BoxDecoration(
              borderRadius: r,
              gradient: LinearGradient(
                begin: Alignment.topLeft,
                end: Alignment.bottomRight,
                colors: fill,
              ),
            ),
            child: Padding(padding: padding, child: child),
          ),
        ),
      ),
    );
    if (shadow) {
      glass = CustomPaint(painter: _OuterShadowPainter(radius: radius), child: glass);
    }
    return glass;
  }
}

class GlassRimPainter extends CustomPainter {
  GlassRimPainter({required this.radius, this.strength = 1});
  final double radius;
  final double strength;

  @override
  void paint(Canvas canvas, Size size) {
    final rect = Offset.zero & size;
    final rr = RRect.fromRectAndRadius(rect.deflate(.75), Radius.circular(math.max(0, radius - .75)));

    // Sheen: light pooling in the top-left of the slab.
    final sheen = Paint()
      ..shader = RadialGradient(
        center: const Alignment(-.7, -1.15),
        radius: 1.1,
        colors: [fade(Colors.white, .20 * strength), fade(Colors.white, 0)],
      ).createShader(rect);
    canvas.drawRRect(RRect.fromRectAndRadius(rect, Radius.circular(radius)), sheen);

    // Refracted lip: a soft bright band hugging the bottom edge.
    final lip = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 5
      ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 3)
      ..shader = LinearGradient(
        begin: Alignment.topCenter,
        end: Alignment.bottomCenter,
        colors: [fade(Colors.white, 0), fade(Colors.white, 0), fade(Colors.white, .22 * strength)],
        stops: const [0, .62, 1],
      ).createShader(rect);
    canvas.drawRRect(rr.deflate(2), lip);

    // Specular rim.
    final rim = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.4
      ..shader = LinearGradient(
        begin: Alignment.topLeft,
        end: Alignment.bottomRight,
        colors: [
          fade(Colors.white, .85 * strength),
          fade(Colors.white, .14 * strength),
          fade(Colors.white, .02),
          fade(Colors.white, .12 * strength),
          fade(Colors.white, .55 * strength),
        ],
        stops: const [0, .28, .55, .78, 1],
      ).createShader(rect);
    canvas.drawRRect(rr, rim);
  }

  @override
  bool shouldRepaint(GlassRimPainter old) => old.radius != radius || old.strength != strength;
}

class _OuterShadowPainter extends CustomPainter {
  _OuterShadowPainter({required this.radius});
  final double radius;

  @override
  void paint(Canvas canvas, Size size) {
    final rect = Offset.zero & size;
    final shape = RRect.fromRectAndRadius(rect, Radius.circular(radius));
    final outside = Path()
      ..fillType = PathFillType.evenOdd
      ..addRect(rect.inflate(80))
      ..addRRect(shape);
    canvas.save();
    canvas.clipPath(outside);
    canvas.drawRRect(
      shape.shift(const Offset(0, 16)).deflate(6),
      Paint()
        ..color = fade(Colors.black, .42)
        ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 22),
    );
    canvas.restore();
  }

  @override
  bool shouldRepaint(_OuterShadowPainter old) => old.radius != radius;
}

/// Liquid press: squishes on touch, springs back with a little overshoot.
class Pressable extends StatefulWidget {
  const Pressable({super.key, required this.child, this.onTap, this.onLongPress, this.scale = .955});
  final Widget child;
  final VoidCallback? onTap;
  final VoidCallback? onLongPress;
  final double scale;

  @override
  State<Pressable> createState() => _PressableState();
}

class _PressableState extends State<Pressable> {
  bool _down = false;

  void _set(bool v) {
    if (_down != v) setState(() => _down = v);
  }

  @override
  Widget build(BuildContext context) {
    final enabled = widget.onTap != null || widget.onLongPress != null;
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTapDown: enabled ? (_) => _set(true) : null,
      onTapUp: enabled ? (_) => _set(false) : null,
      onTapCancel: enabled ? () => _set(false) : null,
      onTap: widget.onTap,
      onLongPress: widget.onLongPress,
      child: AnimatedScale(
        scale: _down ? widget.scale : 1,
        duration: Duration(milliseconds: _down ? 120 : 420),
        curve: _down ? Curves.easeOut : Curves.elasticOut,
        child: AnimatedOpacity(
          opacity: enabled ? 1 : .45,
          duration: const Duration(milliseconds: 200),
          child: widget.child,
        ),
      ),
    );
  }
}

/// Small glass pill button.
class GlassButton extends StatelessWidget {
  const GlassButton({super.key, required this.label, this.icon, this.onTap, this.tint, this.dense = false});
  final String label;
  final IconData? icon;
  final VoidCallback? onTap;
  final Color? tint;
  final bool dense;

  @override
  Widget build(BuildContext context) {
    return Pressable(
      onTap: onTap,
      child: Glass(
        radius: 999,
        blur: 18,
        tint: tint,
        shadow: false,
        padding: EdgeInsets.symmetric(horizontal: dense ? 12 : 16, vertical: dense ? 7 : 11),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (icon != null) ...[
              Icon(icon, size: dense ? 15 : 18, color: Palette.ink),
              SizedBox(width: dense ? 6 : 8),
            ],
            Text(
              label,
              style: TextStyle(
                fontSize: dense ? 12.5 : 14,
                fontWeight: FontWeight.w600,
                color: Palette.ink,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// Round glass icon button.
class GlassIconButton extends StatelessWidget {
  const GlassIconButton({super.key, required this.icon, this.onTap, this.tooltip, this.size = 42});
  final IconData icon;
  final VoidCallback? onTap;
  final String? tooltip;
  final double size;

  @override
  Widget build(BuildContext context) {
    Widget b = Pressable(
      onTap: onTap,
      child: SizedBox(
        width: size,
        height: size,
        child: Glass(
          radius: size / 2,
          blur: 16,
          shadow: false,
          padding: EdgeInsets.zero,
          child: Center(child: Icon(icon, size: size * .45, color: Palette.ink)),
        ),
      ),
    );
    if (tooltip != null) b = Tooltip(message: tooltip!, child: b);
    return b;
  }
}

/// Glass toast via the app's ScaffoldMessenger.
void showGlassToast(BuildContext context, String text, {Color? tint, Duration? duration}) {
  final m = ScaffoldMessenger.maybeOf(context);
  if (m == null) return;
  m.hideCurrentSnackBar();
  m.showSnackBar(SnackBar(
    behavior: SnackBarBehavior.floating,
    backgroundColor: Colors.transparent,
    elevation: 0,
    padding: EdgeInsets.zero,
    margin: const EdgeInsets.fromLTRB(16, 0, 16, 18),
    duration: duration ?? const Duration(seconds: 4),
    content: Glass(
      radius: 22,
      tint: tint,
      padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 14),
      child: Text(text, style: const TextStyle(color: Palette.ink, fontSize: 14, height: 1.35)),
    ),
  ));
}

/// iOS-26-style liquid switch: the thumb is a glass lens that swells and
/// stretches while pressed, then springs into place.
class LiquidSwitch extends StatefulWidget {
  const LiquidSwitch({super.key, required this.value, required this.onChanged});
  final bool value;
  final ValueChanged<bool>? onChanged;

  @override
  State<LiquidSwitch> createState() => _LiquidSwitchState();
}

class _LiquidSwitchState extends State<LiquidSwitch> {
  bool _pressed = false;

  @override
  Widget build(BuildContext context) {
    final on = widget.value;
    final enabled = widget.onChanged != null;
    const w = 62.0, h = 30.0, thumbW = 38.0;
    return Semantics(
      toggled: on,
      enabled: enabled,
      child: GestureDetector(
        onTapDown: enabled ? (_) => setState(() => _pressed = true) : null,
        onTapCancel: enabled ? () => setState(() => _pressed = false) : null,
        onTapUp: enabled
            ? (_) {
                setState(() => _pressed = false);
                widget.onChanged!(!on);
              }
            : null,
        child: AnimatedOpacity(
          opacity: enabled ? 1 : .45,
          duration: const Duration(milliseconds: 200),
          child: SizedBox(
            width: w,
            height: h,
            child: Stack(
              clipBehavior: Clip.none,
              children: [
                AnimatedContainer(
                  duration: const Duration(milliseconds: 350),
                  decoration: BoxDecoration(
                    borderRadius: BorderRadius.circular(h),
                    gradient: on
                        ? const LinearGradient(colors: [Palette.cyan, Palette.ok])
                        : LinearGradient(colors: [fade(Colors.white, .16), fade(Colors.white, .10)]),
                    border: Border.all(color: fade(Colors.white, on ? .35 : .18)),
                  ),
                ),
                AnimatedPositioned(
                  duration: const Duration(milliseconds: 420),
                  curve: Curves.easeOutBack,
                  left: on ? w - thumbW - 2 : 2,
                  top: 2,
                  child: AnimatedScale(
                    scale: _pressed ? 1.3 : 1,
                    duration: const Duration(milliseconds: 260),
                    curve: Curves.easeOutBack,
                    child: AnimatedContainer(
                      duration: const Duration(milliseconds: 260),
                      width: thumbW,
                      height: h - 4,
                      decoration: BoxDecoration(
                        borderRadius: BorderRadius.circular(h),
                        gradient: LinearGradient(
                          begin: Alignment.topCenter,
                          end: Alignment.bottomCenter,
                          colors: _pressed
                              ? [fade(Colors.white, .45), fade(Colors.white, .18)]
                              : [Colors.white, const Color(0xFFE6EEFF)],
                        ),
                        border: Border.all(color: fade(Colors.white, .8), width: _pressed ? 1.2 : .6),
                        boxShadow: [
                          BoxShadow(color: fade(Colors.black, .28), blurRadius: 8, offset: const Offset(0, 3)),
                        ],
                      ),
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// Round country flag (or initials) in a glass bead.
class FlagBadge extends StatelessWidget {
  const FlagBadge({super.key, this.flag, required this.initials, this.live = false, this.size = 44});
  final String? flag;
  final String initials;
  final bool live;
  final double size;

  @override
  Widget build(BuildContext context) {
    final f = flag;
    return AnimatedContainer(
      duration: const Duration(milliseconds: 500),
      width: size,
      height: size,
      alignment: Alignment.center,
      decoration: BoxDecoration(
        shape: BoxShape.circle,
        gradient: LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: [fade(Colors.white, .30), fade(Colors.white, .08)],
        ),
        border: Border.all(color: live ? Palette.ok : fade(Colors.white, .45), width: live ? 2 : 1),
        boxShadow: live ? [BoxShadow(color: fade(Palette.ok, .55), blurRadius: 16)] : null,
      ),
      child: f != null
          ? Text(f, style: TextStyle(fontSize: size * .52))
          : Text(
              initials,
              style: TextStyle(fontWeight: FontWeight.w800, fontSize: size * .32, color: Palette.ink),
            ),
    );
  }
}

/// Four signal bars from a ping in ms (null = unknown/unreachable).
class SignalBars extends StatelessWidget {
  const SignalBars({super.key, required this.ms, this.height = 16});
  final int? ms;
  final double height;

  int get level {
    final v = ms;
    if (v == null) return 0;
    if (v < 60) return 4;
    if (v < 120) return 3;
    if (v < 220) return 2;
    return 1;
  }

  @override
  Widget build(BuildContext context) {
    final l = level;
    final color = l >= 3 ? Palette.ok : (l == 2 ? Palette.warn : Palette.bad);
    return Row(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.end,
      children: [
        for (var i = 1; i <= 4; i++) ...[
          Container(
            width: 3.5,
            height: height * (.35 + .65 * i / 4),
            decoration: BoxDecoration(
              color: i <= l ? color : fade(Colors.white, .22),
              borderRadius: BorderRadius.circular(2),
            ),
          ),
          if (i < 4) const SizedBox(width: 2.5),
        ],
      ],
    );
  }
}

/// Text field that sits in a recessed glass well.
class GlassField extends StatelessWidget {
  const GlassField({
    super.key,
    required this.controller,
    required this.label,
    this.hint,
    this.minLines = 1,
    this.maxLines = 1,
    this.mono = false,
    this.onChanged,
    this.keyboardType,
  });

  final TextEditingController controller;
  final String label;
  final String? hint;
  final int minLines;
  final int maxLines;
  final bool mono;
  final ValueChanged<String>? onChanged;
  final TextInputType? keyboardType;

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Padding(
          padding: const EdgeInsets.only(left: 4, bottom: 6),
          child: Text(label, style: const TextStyle(fontSize: 12, color: Palette.ink3, fontWeight: FontWeight.w600)),
        ),
        Container(
          decoration: BoxDecoration(
            color: fade(Colors.black, .24),
            borderRadius: BorderRadius.circular(16),
            border: Border.all(color: fade(Colors.white, .12)),
          ),
          child: TextField(
            controller: controller,
            minLines: minLines,
            maxLines: maxLines,
            onChanged: onChanged,
            keyboardType: keyboardType ?? (maxLines > 1 ? TextInputType.multiline : TextInputType.text),
            autocorrect: false,
            enableSuggestions: false,
            style: TextStyle(
              color: Palette.ink,
              fontSize: mono ? 12.5 : 15,
              fontFamily: mono ? 'monospace' : null,
              height: 1.4,
            ),
            cursorColor: Palette.cyan,
            decoration: InputDecoration(
              isDense: true,
              border: InputBorder.none,
              contentPadding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
              hintText: hint,
              hintStyle: TextStyle(color: fade(Palette.ink, .28), fontSize: mono ? 12.5 : 15),
            ),
          ),
        ),
      ],
    );
  }
}
