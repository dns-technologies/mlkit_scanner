import 'package:flutter/foundation.dart';
import 'package:mlkit_scanner/models/barcode_format.dart';
import 'package:mlkit_scanner/models/camera_resolution.dart';
import 'package:mlkit_scanner/models/camera_setting_failure.dart';
import 'package:mlkit_scanner/models/crop_rect.dart';
import 'package:mlkit_scanner/platform/scanner_configuration.dart';

/// Tracks requested and effective settings across overlapping updates.
/// Invalid fields retain their last valid values or use safe initial values.
class ScannerSettings {
  ScannerSettings(ScannerConfiguration initial) {
    request(initial);
  }

  /// Latest request before validation and camera adjustments.
  ScannerConfiguration? _requested;

  /// Valid settings for the next operation, including confirmed camera adjustments.
  late ScannerConfiguration effective;

  /// Pending rejections and adjustments that still apply to the latest request.
  final _failures = <CameraSettingFailure<Object?>>[];

  /// Validates each field of [next] and updates [effective].
  /// Returns whether any changes need applying or failures need reporting.
  /// An unchanged request never retries a rejected control.
  bool request(ScannerConfiguration next) {
    final old = _requested;
    if (old != null && old.hasSameSettings(next)) return false;
    final previous = old == null ? null : effective;
    final sameCamera = old?.camera == next.camera;
    final sameStream = sameCamera && old?.resolution == next.resolution;
    final sameZoom = sameCamera && (old!.zoomRatio == next.zoomRatio || old.zoomRatio.isNaN && next.zoomRatio.isNaN);
    final sameFlash = sameCamera && old!.torchEnabled == next.torchEnabled;
    // Accepting the sensor dimensions must not retry a rejected frame rate.
    final sameFps = sameCamera && old!.fps == next.fps && (sameStream || previous!.resolution == next.resolution);
    final sameCrop = old?.hasSameCrop(next) ?? false;
    final sameDelay = old?.scanDelay == next.scanDelay;
    final sameFormats = old != null && setEquals(old.barcodeFormats, next.barcodeFormats);
    _failures.removeWhere(
      (failure) => switch (failure) {
        FlashUnsupported() || FlashRejected() => !sameFlash,
        ZoomOutOfRange() || ZoomRejected() => !sameZoom,
        ResolutionUnsupported() => !sameStream,
        FpsUnsupported() => !sameFps,
        InvalidCropRect() => !sameCrop,
        InvalidScanDelay() => !sameDelay,
        InvalidBarcodeFormats() => !sameFormats,
        SettingsInterrupted() => true,
      },
    );
    final camera = next.camera;
    var settings = next;
    if (sameZoom) {
      if (previous!.zoomRatio != next.zoomRatio) settings = settings.copyWith(zoomRatio: previous.zoomRatio);
    } else if (!next.zoomRatio.isFinite ||
        next.zoomRatio <= 0 ||
        next.zoomRatio < camera.minZoomRatio ||
        next.zoomRatio > camera.maxZoomRatio) {
      final zoom = sameCamera ? previous!.zoomRatio : 1.0.clamp(camera.minZoomRatio, camera.maxZoomRatio).toDouble();
      _failures.add(ZoomOutOfRange(requested: next.zoomRatio, actual: zoom, min: camera.minZoomRatio, max: camera.maxZoomRatio));
      settings = settings.copyWith(zoomRatio: zoom);
    }
    if (sameFlash) {
      if (previous!.torchEnabled != next.torchEnabled) settings = settings.copyWith(torchEnabled: previous.torchEnabled);
    } else if (next.torchEnabled && !camera.hasTorch) {
      _failures.add(const FlashUnsupported());
      settings = settings.copyWith(torchEnabled: false);
    }
    if (sameStream) {
      if (previous!.resolution != next.resolution) settings = settings.copyWith(resolution: previous.resolution);
    } else if (!_positive(next.resolution.width) || !_positive(next.resolution.height)) {
      final size = previous?.resolution ?? CameraResolution.hd;
      _failures.add(ResolutionUnsupported(requested: next.resolution, actual: size));
      settings = settings.copyWith(resolution: size);
    }
    if (sameFps) {
      if (previous!.fps != next.fps) settings = settings.copyWith(fps: previous.fps);
    } else if (!_positive(next.fps)) {
      final fps = previous?.fps ?? 30;
      _failures.add(FpsUnsupported(requested: next.fps, actual: fps));
      settings = settings.copyWith(fps: fps);
    }
    if (!next.effectiveCropRect.isValid) {
      final crop = previous?.effectiveCropRect ?? const CropRect();
      if (!sameCrop) _failures.add(InvalidCropRect(requested: next.effectiveCropRect, actual: crop));
      settings = settings.copyWith(cropRect: crop);
    }
    if (next.scanDelay < 0 || next.scanDelay > 0x7fffffff) {
      final delay = previous?.scanDelay ?? 0;
      if (!sameDelay) _failures.add(InvalidScanDelay(requested: next.scanDelay, actual: delay));
      settings = settings.copyWith(scanDelay: delay);
    }
    if (next.barcodeFormats.contains(BarcodeFormat.unknown)) {
      final formats = previous?.barcodeFormats ?? const <BarcodeFormat>{};
      if (!sameFormats) _failures.add(InvalidBarcodeFormats(requested: next.barcodeFormats, actual: formats));
      settings = settings.copyWith(barcodeFormats: formats);
    }
    _requested = next;
    effective = settings;
    return previous == null || !settings.hasSameSettings(previous) || _failures.isNotEmpty;
  }

  /// Whether a frame dimension or target rate fits a positive signed 32-bit integer.
  static bool _positive(int value) => value > 0 && value <= 0x7fffffff;

  /// Returns the settings actually applied for [sent].
  /// Updates [effective] only for fields that newer requests have left unchanged.
  ScannerConfiguration confirm(ScannerConfiguration sent, Map changes) {
    if (changes.isEmpty) return sent;
    final camera = sent.camera;
    final sameCamera = effective.camera == camera;
    final sameStream = sameCamera && effective.resolution == sent.resolution;
    var applied = sent;
    if (changes['resolution'] case final Map size) {
      final actual = CameraResolution.custom(width: size['width'] as int, height: size['height'] as int);
      applied = applied.copyWith(resolution: actual);
      if (sameStream) {
        _failures.removeWhere((f) => f is ResolutionUnsupported);
        _failures.add(ResolutionUnsupported(requested: _requested!.resolution, actual: actual));
        effective = effective.copyWith(resolution: actual);
      }
    }
    if (changes['fps'] case final int actual) {
      applied = applied.copyWith(fps: actual);
      if (sameStream && effective.fps == sent.fps) {
        _failures.removeWhere((f) => f is FpsUnsupported);
        _failures.add(FpsUnsupported(requested: _requested!.fps, actual: actual, message: changes['fpsMessage'] as String?));
        effective = effective.copyWith(fps: actual);
      }
    }
    if (changes['zoomRatio'] case final num zoom) {
      final actual = zoom.toDouble();
      applied = applied.copyWith(zoomRatio: actual);
      if (sameCamera && effective.zoomRatio == sent.zoomRatio) {
        _failures.removeWhere((f) => f is ZoomOutOfRange || f is ZoomRejected);
        _failures.add(ZoomRejected(requested: _requested!.zoomRatio, actual: actual, message: changes['zoomRatioMessage'] as String?));
        effective = effective.copyWith(zoomRatio: actual);
      }
    }
    if (changes['torchEnabled'] case final bool actual) {
      applied = applied.copyWith(torchEnabled: actual);
      if (sameCamera && effective.torchEnabled == sent.torchEnabled) {
        _failures.removeWhere((f) => f is FlashUnsupported || f is FlashRejected);
        _failures.add(
          changes['flashUnsupported'] == true
              ? const FlashUnsupported()
              : FlashRejected(requested: _requested!.torchEnabled, actual: actual, message: changes['torchEnabledMessage'] as String?),
        );
        effective = effective.copyWith(torchEnabled: actual);
      }
    }
    return applied;
  }

  /// Returns an immutable list of pending failures and clears them on completion.
  /// An interrupted batch returns only [SettingsInterrupted] and keeps pending
  /// corrections for the next confirmation.
  List<CameraSettingFailure<Object?>> finish({required bool interrupted}) {
    if (interrupted) return const [SettingsInterrupted()];
    final failures = List<CameraSettingFailure<Object?>>.unmodifiable(_failures);
    _failures.clear();
    return failures;
  }
}
