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
      'cropRect': null,
      'barcodeFormats': 0,
    });
  });

  test('capture retains selected format bits independently of scan state and order', () {
    const config = ScannerConfiguration(camera: testCamera, barcodeFormats: {BarcodeFormat.qrCode, BarcodeFormat.ean13});
    expect(config.copyWith(scanEnabled: true).toCaptureArguments()['barcodeFormats'], 256 | 32);
    expect(config.hasSameSettings(config.copyWith(barcodeFormats: {BarcodeFormat.ean13, BarcodeFormat.qrCode})), isTrue);
    expect(config.hasSameSettings(testConfiguration), isFalse);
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
    expect(configuration.toCaptureArguments()['camera'], {'id': 'back-wide', 'position': 1, 'type': 0});
    expect(configuration.toCaptureArguments().keys, containsAll(['zoomRatio', 'torchEnabled', 'cropRect']));
  });
});
