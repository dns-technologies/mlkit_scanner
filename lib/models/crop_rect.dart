/// Insets from the edges of the visible preview to the barcode recognition area.
///
/// Each inset is a fraction of the corresponding preview dimension.
/// For example, `CropRect.symmetric(horizontal: .1)` keeps the middle 80% of the width.
/// Negative insets extend the area beyond the preview.
class CropRect {
  const CropRect() : this.all(0);

  const CropRect.all(double value) : this.fromLTRB(value, value, value, value);

  const CropRect.symmetric({double horizontal = 0, double vertical = 0}) : this.fromLTRB(horizontal, vertical, horizontal, vertical);

  const CropRect.only({this.left = 0, this.top = 0, this.right = 0, this.bottom = 0});

  const CropRect.fromLTRB(this.left, this.top, this.right, this.bottom);

  /// Inset from the left edge as a fraction of the preview width.
  final double left;

  /// Inset from the top edge as a fraction of the preview height.
  final double top;

  /// Inset from the right edge as a fraction of the preview width.
  final double right;

  /// Inset from the bottom edge as a fraction of the preview height.
  final double bottom;

  /// Recognition width as a fraction of the preview width.
  double get _width => 1 - (left + right);

  /// Recognition height as a fraction of the preview height.
  double get _height => 1 - (top + bottom);

  /// Whether the insets leave a positive area with finite dimensions and center.
  bool get isValid =>
      _width.isFinite && _width > 0 && _height.isFinite && _height > 0 && (left - right).isFinite && (top - bottom).isFinite;

  /// Converts edge insets to the size and center offsets used by the native scanner.
  Map<String, double> toJson() => {'scaleWidth': _width, 'scaleHeight': _height, 'offsetX': left - right, 'offsetY': top - bottom};
}
