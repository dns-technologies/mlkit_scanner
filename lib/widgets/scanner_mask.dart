import 'package:flutter/material.dart';

/// Default dimming layer with a rectangular opening over the recognition area.
class ScannerMask extends StatelessWidget {
  const ScannerMask(this.area, {this.color = const Color(0x78000000), super.key});

  /// Visible recognition area in logical pixels relative to the preview.
  final Rect area;

  /// Color painted outside [area].
  final Color color;

  @override
  Widget build(BuildContext context) => CustomPaint(painter: _MaskPainter(area, color), size: Size.infinite);
}

/// Dims the preview outside the visible recognition area.
class _MaskPainter extends CustomPainter {
  const _MaskPainter(this.area, this.color);

  /// Visible portion of the crop in preview coordinates.
  final Rect area;

  /// Fill color for the dimmed bands surrounding [area].
  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    final bounds = Offset.zero & size;
    final paint = Paint()..color = color;
    if (area.isEmpty) {
      canvas.drawRect(bounds, paint);
      return;
    }

    // Rectangles reduce the cost of replaying the mask for each Impeller preview frame.
    final bands = [
      Rect.fromLTRB(bounds.left, bounds.top, area.left, bounds.bottom),
      Rect.fromLTRB(area.right, bounds.top, bounds.right, bounds.bottom),
      Rect.fromLTRB(area.left, bounds.top, area.right, area.top),
      Rect.fromLTRB(area.left, area.bottom, area.right, bounds.bottom),
    ];
    for (final band in bands) {
      if (!band.isEmpty) canvas.drawRect(band, paint);
    }
  }

  @override
  bool shouldRepaint(_MaskPainter old) => old.area != area || old.color != color;
}
