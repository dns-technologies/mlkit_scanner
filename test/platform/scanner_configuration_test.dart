import 'package:flutter_test/flutter_test.dart';
import 'package:mlkit_scanner/mlkit_scanner.dart';
import 'package:mlkit_scanner/platform/scanner_configuration.dart';
import 'package:mlkit_scanner/src/platform/scanner_settings.dart';
import '../support/runtime_harness.dart';

void main() => group('$ScannerConfiguration', () {
  test('capture contains camera settings without Dart recognition intent', () {
    expect(testConfiguration.copyWith(cameraPaused: true, scanEnabled: true, scanDelay: 250).toCaptureArguments(), {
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
    final config = testConfiguration.copyWith(barcodeFormats: const {BarcodeFormat.qrCode, BarcodeFormat.ean13});
    expect(config.copyWith(scanEnabled: true).toCaptureArguments()['barcodeFormats'], 256 | 32);
    expect(config.hasSameSettings(config.copyWith(barcodeFormats: const {BarcodeFormat.ean13, BarcodeFormat.qrCode})), isTrue);
    expect(config.hasSameSettings(testConfiguration), isFalse);
  });

  test('stream changes require capture and survive unrelated settings updates', () {
    final config = testConfiguration.copyWith(fps: 15, resolution: CameraResolution.fullHd, previewEnabled: false);
    expect(config.hasSameCapture(config.copyWith(zoomRatio: 2)), isTrue);
    expect(config.hasSameCapture(config.copyWith(resolution: const CameraResolution.custom(width: 1920, height: 1080))), isTrue);
    expect(config.hasSameCapture(config.copyWith(resolution: CameraResolution.sd)), isFalse);
    expect(config.hasSameCapture(config.copyWith(fps: 30)), isTrue);
    expect(config.hasSameCameraSettings(config.copyWith(fps: 30)), isFalse);
    expect(config.hasSameCapture(config.copyWith(previewEnabled: true)), isFalse);
    final settings = ScannerSettings(config);
    settings.request(config.copyWith(fps: 0, resolution: const CameraResolution.custom(width: -1, height: 640)));
    expect(settings.effective.fps, 15);
    expect(settings.effective.resolution, CameraResolution.fullHd);
    expect(settings.finish(interrupted: false), [isA<ResolutionUnsupported>(), isA<FpsUnsupported>()]);
  });

  test('unknown cannot silently enable all formats', () {
    final settings = ScannerSettings(testConfiguration.copyWith(barcodeFormats: const {BarcodeFormat.qrCode}));
    settings.request(testConfiguration.copyWith(barcodeFormats: const {BarcodeFormat.unknown}));
    expect(settings.effective.barcodeFormats, {BarcodeFormat.qrCode});
    expect(settings.finish(interrupted: false), [isA<InvalidBarcodeFormats>()]);
  });

  test('updating one value preserves all other settings without mutating the old snapshot', () {
    final original = testConfiguration.copyWith(zoomRatio: 2, scanDelay: 150, cropRect: const CropRect.symmetric(horizontal: .25));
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
    final configuration = testConfiguration.copyWith(
      camera: const Camera(id: 'back-wide', position: CameraPosition.back, type: CameraType.wideAngle),
    );
    expect(configuration.toCaptureArguments()['camera'], {'id': 'back-wide', 'position': 1, 'type': 0, 'isLogical': false});
    expect(configuration.toCaptureArguments().keys, containsAll(['zoomRatio', 'torchEnabled', 'cropRect']));
  });
});
