import 'package:flutter/foundation.dart';
import 'package:mlkit_scanner/models/crop_rect.dart';
import 'package:mlkit_scanner/models/ios_camera.dart';
import 'package:mlkit_scanner/models/ios_camera_position.dart';
import 'package:mlkit_scanner/models/ios_camera_type.dart';

/// Immutable desired camera and recognition settings.
class ScannerConfiguration {
  const ScannerConfiguration({
    this.cameraPaused = false,
    this.zoomRatio = 1,
    this.torchEnabled = false,
    this.cropRect,
    this.scanEnabled = false,
    this.scanDelay = 0,
    this.iosCamera,
  });

  /// Whether preview and recognition should be paused.
  final bool cameraPaused;

  /// Absolute camera zoom ratio, where 1 is the default magnification.
  final double zoomRatio;

  /// Desired torch state.
  final bool torchEnabled;

  /// Recognition area; null uses the full preview.
  final CropRect? cropRect;

  /// Whether recognition should run after camera activation.
  final bool scanEnabled;

  /// Cooldown after a successful recognition, in milliseconds.
  final int scanDelay;

  /// Physical iOS camera selection; null uses the platform default.
  final IosCamera? iosCamera;

  /// Whether recognition is requested and the camera is unpaused.
  bool get recognitionEnabled => scanEnabled && !cameraPaused;

  /// Recognition and focus area, defaulting to the entire visible preview.
  CropRect get effectiveCropRect => cropRect ?? const CropRect();

  /// Checks value ranges and platform support. Throws for invalid values or unsupported camera selection.
  void validate(TargetPlatform platform) {
    RangeError.checkValueInInterval(scanDelay, 0, 0x7fffffff, 'scanDelay');
    if (!zoomRatio.isFinite || zoomRatio <= 0) {
      throw ArgumentError.value(zoomRatio, 'zoomRatio');
    }
    final crop = cropRect;
    if (crop != null && !crop.isValid) {
      throw ArgumentError.value(crop, 'cropRect');
    }
    if (iosCamera != null && platform != TargetPlatform.iOS) {
      throw UnsupportedError('Camera selection is only supported on iOS');
    }
  }

  /// Compares retained values, treating an omitted crop as the full preview.
  bool hasSameSettings(ScannerConfiguration other) =>
      cameraPaused == other.cameraPaused &&
      hasSameCameraSettings(other) &&
      scanEnabled == other.scanEnabled &&
      scanDelay == other.scanDelay &&
      hasSameCamera(other);

  /// Compares controls that can change together without camera activation.
  bool hasSameCameraSettings(ScannerConfiguration other) =>
      _sameNumber(zoomRatio, other.zoomRatio) && torchEnabled == other.torchEnabled && hasSameCrop(other);

  /// Whether both configurations select the same camera type and position.
  bool hasSameCamera(ScannerConfiguration other) =>
      iosCamera?.position == other.iosCamera?.position && iosCamera?.type == other.iosCamera?.type;

  /// Compares recognition areas, treating an omitted crop as the full preview.
  bool hasSameCrop(ScannerConfiguration other) {
    final crop = effectiveCropRect;
    final otherCrop = other.effectiveCropRect;
    return _sameNumber(crop.scaleWidth, otherCrop.scaleWidth) &&
        _sameNumber(crop.scaleHeight, otherCrop.scaleHeight) &&
        _sameNumber(crop.offsetX, otherCrop.offsetX) &&
        _sameNumber(crop.offsetY, otherCrop.offsetY);
  }

  /// Compares numeric settings, treating repeated NaN inputs as the same invalid value.
  static bool _sameNumber(double a, double b) => a == b || (a.isNaN && b.isNaN);

  /// Copies settings, retaining existing values for omitted or null arguments.
  ScannerConfiguration copyWith({
    bool? cameraPaused,
    double? zoomRatio,
    bool? torchEnabled,
    CropRect? cropRect,
    bool? scanEnabled,
    int? scanDelay,
    IosCamera? iosCamera,
  }) => ScannerConfiguration(
    cameraPaused: cameraPaused ?? this.cameraPaused,
    zoomRatio: zoomRatio ?? this.zoomRatio,
    torchEnabled: torchEnabled ?? this.torchEnabled,
    cropRect: cropRect ?? this.cropRect,
    scanEnabled: scanEnabled ?? this.scanEnabled,
    scanDelay: scanDelay ?? this.scanDelay,
    iosCamera: iosCamera ?? this.iosCamera,
  );

  /// Serializes camera settings for activation, omitting recognition and pause settings.
  Map<String, Object?> toCaptureArguments() => {
    'zoomRatio': zoomRatio,
    'torchEnabled': torchEnabled,
    'cropRect': cropRect?.toJson(),
    if (iosCamera case final camera?) 'iosCamera': {'position': camera.position.code, 'type': camera.type.code},
  };
}
