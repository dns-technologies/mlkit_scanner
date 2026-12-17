import 'package:mlkit_scanner/models/barcode_format.dart';
import 'package:mlkit_scanner/models/camera_resolution.dart';
import 'package:mlkit_scanner/models/crop_rect.dart';

/// A rejected or adjusted setting in a batch of camera and recognition changes.
///
/// [requested] and [actual] have the type of the affected setting.
/// [SettingsInterrupted] describes an unfinished batch and has no field values.
sealed class CameraSettingFailure<T> {
  const CameraSettingFailure({required this.requested, required this.actual, this.message});

  /// Desired value of the affected setting.
  final T requested;

  /// Accepted value of the affected setting.
  final T actual;

  /// Additional device diagnostics, when available.
  final String? message;
}

/// The selected camera or lens has no usable torch.
final class FlashUnsupported extends CameraSettingFailure<bool> {
  const FlashUnsupported() : super(requested: true, actual: false);
}

/// The camera rejected a torch change.
final class FlashRejected extends CameraSettingFailure<bool> {
  const FlashRejected({required super.requested, required super.actual, super.message});
}

/// The requested zoom is invalid or outside the supported range.
final class ZoomOutOfRange extends CameraSettingFailure<double> {
  const ZoomOutOfRange({required super.requested, required super.actual, required this.min, required this.max});

  /// Smallest supported absolute zoom factor, inclusive.
  final double min;

  /// Largest supported absolute zoom factor, inclusive.
  final double max;
}

/// The camera could not apply a zoom change.
final class ZoomRejected extends CameraSettingFailure<double> {
  const ZoomRejected({required super.requested, required super.actual, super.message});
}

/// The target frame rate was rejected or adjusted. Values are in frames per
/// second and describe the target even when measured throughput varies.
final class FpsUnsupported extends CameraSettingFailure<int> {
  const FpsUnsupported({required super.requested, required super.actual, super.message});
}

/// The requested frame size was rejected or adjusted. Dimensions are in sensor pixels.
final class ResolutionUnsupported extends CameraSettingFailure<CameraResolution> {
  const ResolutionUnsupported({required super.requested, required super.actual});
}

/// The requested insets do not leave a valid recognition area.
final class InvalidCropRect extends CameraSettingFailure<CropRect> {
  const InvalidCropRect({required super.requested, required super.actual});
}

/// The recognition cooldown must fit a nonnegative signed 32-bit integer.
final class InvalidScanDelay extends CameraSettingFailure<int> {
  const InvalidScanDelay({required super.requested, required super.actual});
}

/// The filter contains a result-only format.
final class InvalidBarcodeFormats extends CameraSettingFailure<Set<BarcodeFormat>> {
  const InvalidBarcodeFormats({required super.requested, required super.actual});
}

/// The camera was released or failed before the settings could be confirmed.
/// Both [requested] and [actual] are null because no individual field is identified.
final class SettingsInterrupted extends CameraSettingFailure<Null> {
  const SettingsInterrupted() : super(requested: null, actual: null);
}
