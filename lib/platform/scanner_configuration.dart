import 'package:flutter/foundation.dart';
import 'package:mlkit_scanner/models/barcode_format.dart';
import 'package:mlkit_scanner/models/camera.dart';
import 'package:mlkit_scanner/models/camera_resolution.dart';
import 'package:mlkit_scanner/models/crop_rect.dart';

/// Immutable desired camera and recognition settings.
class ScannerConfiguration {
  const ScannerConfiguration({
    required this.cameraPaused,
    required this.zoomRatio,
    required this.torchEnabled,
    required this.cropRect,
    required this.scanEnabled,
    required this.barcodeFormats,
    required this.scanDelay,
    required this.camera,
    required this.fps,
    required this.resolution,
    required this.previewEnabled,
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

  /// Formats selected for this capture. An empty set requests all formats.
  final Set<BarcodeFormat> barcodeFormats;

  /// Cooldown after a successful recognition, in milliseconds.
  final int scanDelay;

  /// Camera selection for this capture.
  final Camera camera;

  /// Target camera frame rate in frames per second.
  final int fps;

  /// Target dimensions of camera frames.
  final CameraResolution resolution;

  /// Whether the capture should produce a Flutter preview.
  final bool previewEnabled;

  /// Whether recognition is requested and the camera is unpaused.
  bool get recognitionEnabled => scanEnabled && !cameraPaused;

  /// Whether the live preview or barcode recognition needs camera frames.
  bool get needsFrames => !cameraPaused && (previewEnabled || scanEnabled);

  /// Recognition and focus area, defaulting to the entire visible preview.
  CropRect get effectiveCropRect => cropRect ?? const CropRect();

  /// Compares retained values, treating an omitted crop as the full preview.
  bool hasSameSettings(ScannerConfiguration other) =>
      cameraPaused == other.cameraPaused &&
      hasSameCameraSettings(other) &&
      scanEnabled == other.scanEnabled &&
      scanDelay == other.scanDelay &&
      hasSameCapture(other);

  /// Compares controls that can change together without camera activation.
  bool hasSameCameraSettings(ScannerConfiguration other) =>
      fps == other.fps && _sameNumber(zoomRatio, other.zoomRatio) && torchEnabled == other.torchEnabled && hasSameCrop(other);

  /// Whether a visible preview needs a replacement camera or output size.
  bool replacesPreview(ScannerConfiguration other) =>
      previewEnabled && other.previewEnabled && (resolution != other.resolution || !mapEquals(camera.selection, other.camera.selection));

  /// Whether the camera and recognizer can continue without another capture request.
  bool hasSameCapture(ScannerConfiguration other) =>
      camera == other.camera &&
      resolution == other.resolution &&
      previewEnabled == other.previewEnabled &&
      setEquals(barcodeFormats, other.barcodeFormats);

  /// Compares recognition areas, treating an omitted crop as the full preview.
  bool hasSameCrop(ScannerConfiguration other) {
    final crop = effectiveCropRect;
    final otherCrop = other.effectiveCropRect;
    return _sameNumber(crop.left, otherCrop.left) &&
        _sameNumber(crop.top, otherCrop.top) &&
        _sameNumber(crop.right, otherCrop.right) &&
        _sameNumber(crop.bottom, otherCrop.bottom);
  }

  /// Compares numeric settings, treating repeated NaN inputs as the same invalid value.
  static bool _sameNumber(double a, double b) => a == b || (a.isNaN && b.isNaN);

  /// Copies settings, retaining existing values for omitted or null arguments.
  ScannerConfiguration copyWith({
    Camera? camera,
    bool? cameraPaused,
    double? zoomRatio,
    bool? torchEnabled,
    CropRect? cropRect,
    bool? scanEnabled,
    Set<BarcodeFormat>? barcodeFormats,
    int? scanDelay,
    int? fps,
    CameraResolution? resolution,
    bool? previewEnabled,
  }) => ScannerConfiguration(
    cameraPaused: cameraPaused ?? this.cameraPaused,
    zoomRatio: zoomRatio ?? this.zoomRatio,
    torchEnabled: torchEnabled ?? this.torchEnabled,
    cropRect: cropRect ?? this.cropRect,
    scanEnabled: scanEnabled ?? this.scanEnabled,
    barcodeFormats: barcodeFormats ?? this.barcodeFormats,
    scanDelay: scanDelay ?? this.scanDelay,
    camera: camera ?? this.camera,
    fps: fps ?? this.fps,
    resolution: resolution ?? this.resolution,
    previewEnabled: previewEnabled ?? this.previewEnabled,
  );

  /// Serializes capture settings. Format codes are individual bits, with zero selecting all.
  Map<String, Object?> toCaptureArguments() => {
    'zoomRatio': zoomRatio,
    'torchEnabled': torchEnabled && camera.hasTorch,
    'cropRect': effectiveCropRect.toJson(),
    'barcodeFormats': barcodeFormats.fold<int>(0, (mask, format) => mask | format.code),
    'camera': camera.selection,
    'fps': fps,
    'resolution': {'width': resolution.width, 'height': resolution.height},
    'previewEnabled': previewEnabled,
  };
}
