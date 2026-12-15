import 'package:flutter/material.dart';

import 'glass.dart';

/// Flat grey app backdrop. The glass panels sit on top of this and get their
/// look from their own fill, sheen and rim.
class LiquidBackground extends StatelessWidget {
  const LiquidBackground({super.key});

  @override
  Widget build(BuildContext context) => const ColoredBox(color: Palette.night);
}
