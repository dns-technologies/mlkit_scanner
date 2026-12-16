import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mlkit_scanner/mlkit_scanner.dart';
import 'package:mlkit_scanner/platform/scanner_configuration.dart';
import '../support/runtime_harness.dart';

void main() => group('$ScannerConfiguration', () {
  test('capture contains camera settings without Dart recognition intent', () {
    expect(const ScannerConfiguration(camera: testCamera, cameraPaused: true, scanEnabled: true, scanDelay: 250).toCaptureArguments(), {
      'camera': testCamera.selection,
      'zoomRatio': 1.0,
      'torchEnabled': false,
      'cropRect': const CropRect().toJson(),
      'barcodeFormats': 0,
      'fps': 30,
      'resolution': {'width': 1280, 'height': 720},
      'previewEnabled': true,
    });
  });

  test('capture retains selected format bits independently of scan state and order', () {
    const config = ScannerConfiguration(camera: testCamera, barcodeFormats: {BarcodeFormat.qrCode, BarcodeFormat.ean13});
    expect(config.copyWith(scanEnabled: true).toCaptureArguments()['barcodeFormats'], 256 | 32);
    expect(config.hasSameSettings(config.copyWith(barcodeFormats: {BarcodeFormat.ean13, BarcodeFormat.qrCode})), isTrue);
    expect(config.hasSameSettings(testConfiguration), isFalse);
  });

  test('stream changes require capture and survive unrelated settings updates', () {
    const config = ScannerConfiguration(camera: testCamera, fps: 15, resolution: CameraResolution.fullHd, previewEnabled: false);
    expect(config.hasSameCapture(config.copyWith(zoomRatio: 2)), isTrue);
    expect(config.hasSameCapture(config.copyWith(resolution: const CameraResolution.custom(width: 1920, height: 1080))), isTrue);
    expect(config.hasSameCapture(config.copyWith(resolution: CameraResolution.sd)), isFalse);
    expect(config.hasSameCapture(config.copyWith(fps: 30)), isTrue);
    expect(config.hasSameCameraSettings(config.copyWith(fps: 30)), isFalse);
    expect(config.hasSameCapture(config.copyWith(previewEnabled: true)), isFalse);
    expect(() => config.copyWith(fps: 0).validate(TargetPlatform.iOS), throwsRangeError);
    expect(
      () => config.copyWith(resolution: const CameraResolution.custom(width: -1, height: 640)).validate(TargetPlatform.android),
      throwsRangeError,
    );
  });

  test('unknown cannot silently enable all formats', () {
    const config = ScannerConfiguration(camera: testCamera, barcodeFormats: {BarcodeFormat.unknown});
    expect(() => config.validate(TargetPlatform.android), throwsArgumentError);
  });

  test('updating one value preserves all other settings without mutating the old snapshot', () {
    const original = ScannerConfiguration(camera: testCamera, zoomRatio: 2, scanDelay: 150, cropRect: CropRect(scaleWidth: 0.5));
    final updated = original.copyWith(torchEnabled: true, scanEnabled: true);
    expect(original.torchEnabled, isFalse);
    expect(original.scanEnabled, isFalse);
    expect(updated.zoomRatio, 2);
    expect(updated.scanDelay, 150);
    expect(updated.cropRect, same(original.cropRect));
    expect(updated.torchEnabled, isTrue);
    expect(updated.scanEnabled, isTrue);
  });

  test('camera selection travels with the same full capture snapshot', () {
    const configuration = ScannerConfiguration(camera: Camera(id: 'back-wide', position: CameraPosition.back, type: CameraType.wideAngle));
    expect(configuration.toCaptureArguments()['camera'], {'id': 'back-wide', 'position': 1, 'type': 0, 'isLogical': false});
    expect(configuration.toCaptureArguments().keys, containsAll(['zoomRatio', 'torchEnabled', 'cropRect']));
  });
});
