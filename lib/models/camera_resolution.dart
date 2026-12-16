/// Target frame dimensions in sensor orientation, before rotation for display.
/// The camera chooses a supported resolution close to the requested size.
final class CameraResolution {
  const CameraResolution.custom({required this.width, required this.height});

  /// Standard definition, 640 × 480 pixels.
  static const sd = CameraResolution.custom(width: 640, height: 480);

  /// High definition, 1280 × 720 pixels.
  static const hd = CameraResolution.custom(width: 1280, height: 720);

  /// Full HD, 1920 × 1080 pixels.
  static const fullHd = CameraResolution.custom(width: 1920, height: 1080);

  /// Requested frame width in pixels.
  final int width;

  /// Requested frame height in pixels.
  final int height;

  @override
  bool operator ==(Object other) => other is CameraResolution && width == other.width && height == other.height;

  @override
  int get hashCode => Object.hash(width, height);
}
