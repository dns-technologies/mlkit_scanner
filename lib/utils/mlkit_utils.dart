import 'package:mlkit_scanner/models/camera.dart';
import 'package:mlkit_scanner/platform/ml_kit_channel.dart';
import 'package:mlkit_scanner/platform/scanner_runtime.dart';

/// Camera discovery and idle shutdown settings available without an active capture.
abstract class MLKitUtils {
  /// App-wide delay before disposing scanner resources after capture release.
  ///
  /// A new capture cancels pending shutdown. A manual pause stops the stream
  /// and keeps resources allocated without starting this timer.
  static Duration get cameraShutdownDelay => ScannerRuntime.cameraShutdownDelay;

  /// Sets the delay used by the next scheduled shutdown. Pending timers keep
  /// their original delay. [Duration.zero] disables the grace period.
  ///
  /// Throws [ArgumentError] if [value] is negative.
  static set cameraShutdownDelay(Duration value) => ScannerRuntime.cameraShutdownDelay = value;

  /// Whether unsupported torch and focus requests report errors. Defaults to false.
  static bool throwOnUnsupportedCameraFeatures = false;

  /// Lists standalone and logical cameras without opening a capture.
  /// Individual lenses of a logical camera are available only in [Camera.lenses].
  static Future<List<Camera>> getAvailableCameras() => MlKitChannel().getAvailableCameras();
}
