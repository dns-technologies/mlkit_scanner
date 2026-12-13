import 'package:flutter/material.dart';

/// Default recognition guide with green corners while scanning and grey corners otherwise.
class ScannerVisor extends StatelessWidget {
  const ScannerVisor(this.scanning, {super.key});

  /// Whether barcode recognition is active.
  final bool scanning;

  @override
  Widget build(BuildContext context) => CustomPaint(painter: _CornerPainter(scanning), size: Size.infinite);
}

/// Draws the corner strokes inside the recognition area's local bounds.
class _CornerPainter extends CustomPainter {
  const _CornerPainter(this.scanning);

  /// Whether to paint the active recognition color.
  final bool scanning;

  @override
  void paint(Canvas canvas, Size size) {
    final border =
        Paint()
          ..color = scanning ? const Color(0xff43a047) : const Color(0xff616161)
          ..style = PaintingStyle.stroke
          ..strokeWidth = 2
          ..strokeCap = StrokeCap.round;
    final area = (Offset.zero & size).deflate(border.strokeWidth / 2);
    if (area.isEmpty) return;
    final length = (size.width * .05).clamp(0.0, area.shortestSide / 2);
    for (final corner in [area.topLeft, area.topRight, area.bottomLeft, area.bottomRight]) {
      final dx = corner.dx == area.left ? length : -length;
      final dy = corner.dy == area.top ? length : -length;
      canvas.drawPath(
        Path()
          ..moveTo(corner.dx + dx, corner.dy)
          ..lineTo(corner.dx, corner.dy)
          ..lineTo(corner.dx, corner.dy + dy),
        border,
      );
    }
  }

  @override
  bool shouldRepaint(_CornerPainter old) => old.scanning != scanning;
}
