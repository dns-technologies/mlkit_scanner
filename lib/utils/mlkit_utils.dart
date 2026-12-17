import 'package:mlkit_scanner/models/camera.dart';
import 'package:mlkit_scanner/platform/ml_kit_channel.dart';

/// Camera discovery and app-wide scanner settings.
abstract class MLKitUtils {
  /// Grace period for reusing camera resources after release.
  static Duration _cameraShutdownDelay = const Duration(milliseconds: 300);

  /// App-wide delay before disposing scanner resources after capture release.
  ///
  /// A new capture cancels pending shutdown. A manual pause stops the stream
  /// and keeps resources allocated without starting this timer.
  static Duration get cameraShutdownDelay => _cameraShutdownDelay;

  /// Sets the delay used by the next scheduled shutdown. Pending timers keep
  /// their original delay. [Duration.zero] disables the grace period.
  ///
  /// Throws [ArgumentError] if [value] is negative.
  static set cameraShutdownDelay(Duration value) {
    if (value.isNegative) {
      throw ArgumentError.value(value, 'cameraShutdownDelay', 'Must not be negative');
    }
    _cameraShutdownDelay = value;
  }

  /// Lists standalone and logical cameras without opening a capture.
  /// Individual lenses of a logical camera are available only in [Camera.lenses].
  static Future<List<Camera>> getAvailableCameras() => MlKitChannel().getAvailableCameras();
}
