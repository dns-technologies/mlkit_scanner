import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mlkit_scanner/exceptions/scanner_exception.dart';
import 'package:mlkit_scanner/models/barcode.dart';
import 'package:mlkit_scanner/models/camera.dart';
import 'package:mlkit_scanner/models/camera_position.dart';
import 'package:mlkit_scanner/models/camera_type.dart';
import 'package:mlkit_scanner/models/crop_rect.dart';
import 'package:mlkit_scanner/platform/ml_kit_channel.dart';
import 'package:mlkit_scanner/platform/scanner_configuration.dart';
import 'package:mlkit_scanner/platform/scanner_consumer.dart';
import 'package:mlkit_scanner/platform/scanner_runtime.dart';
import 'package:mlkit_scanner/src/platform/scanner_controller.dart';

import '../support/runtime_harness.dart';

void main() => group('$BarcodeScannerController', () {
  TestWidgetsFlutterBinding.ensureInitialized();
  late RuntimeHarness harness;
  late BarcodeScannerController controller;
  setUp(() {
    harness = RuntimeHarness();
    controller = harness.controller();
  });
  tearDown(() async {
    debugDefaultTargetPlatformOverride = null;
    await harness.dispose();
  });

  group('runtime facade', () {
    test('each controller has a distinct ID that stays stable across captures', () async {
      final other = harness.controller();
      final id = controller.id;
      expect(other.id, isNot(id));

      await controller.capture();
      await other.capture();
      await controller.capture();

      final captures = harness.calls.where((call) => call.method == 'capture');
      expect(captures.map((call) => (call.arguments as Map)['viewId']), [id, other.id, id]);
      expect(controller.id, id);
    });

    test('all operations stay with the injected runtime when the default changes', () async {
      final replacement = ScannerRuntime(MlKitChannel());
      ScannerRuntime.instance = replacement;
      addTearDown(() async {
        ScannerRuntime.instance = harness.runtime;
        await replacement.dispose();
      });
      final scanner = BarcodeScannerController(configuration: testConfiguration);
      harness.controllers.add(scanner);

      scanner.initialize(runtime: harness.runtime);
      scanner.updateGeometry(const Size(400, 800));
      await scanner.capture();
      scanner.applyConfiguration(const ScannerConfiguration(camera: testCamera, zoomRatio: 3, torchEnabled: true));
      await scanner.focus(locked: true);

      expect(scanner.isCurrent, isTrue);
      expect(harness.runtime.isCurrent(scanner), isTrue);
      expect(replacement.isCurrent(scanner), isFalse);
      expect(scanner.preview, same(harness.runtime.preview));
      final resume = harness.calls.singleWhere((call) => call.method == 'capture').arguments as Map;
      expect(resume['geometry'], {'width': 400, 'height': 800});
      final settings = harness.calls.singleWhere((call) => call.method == 'updateCameraSettings').arguments as Map;
      expect(settings['zoomRatio'], 3);
      expect(settings['torchEnabled'], isTrue);

      await scanner.suspend();
      expect(scanner.isCurrent, isFalse);
      expect(scanner.canRestoreCapture, isTrue);
      expect(harness.methods, contains('pauseCameraMethod'));
      scanner.dispose();
      await RuntimeHarness.flush();
      expect(harness.methods, isNot(contains('unregisterScanner')));
    });

    test('repeated local registration preserves the measured preview geometry', () async {
      final scanner = BarcodeScannerController(configuration: testConfiguration);
      harness.controllers.add(scanner);

      scanner.initialize();
      scanner.updateGeometry(const Size(320, 480));
      scanner.initialize();
      expect(harness.calls, isEmpty);

      await scanner.capture();

      final arguments = harness.calls.singleWhere((call) => call.method == 'capture').arguments as Map;
      expect(arguments['geometry'], {'width': 320, 'height': 480});
      expect(harness.errors, isEmpty);
    });

    test('disposal after initialization prevents a later capture', () async {
      final scanner = BarcodeScannerController(configuration: testConfiguration);
      harness.controllers.add(scanner);
      scanner.initialize();

      scanner.dispose();
      await scanner.capture();

      expect(scanner.isDisposed, isTrue);
      expect(scanner.isCurrent, isFalse);
      expect(harness.calls, isEmpty);
    });
  });

  group('configuration', () {
    test('invalid settings supplied before registration block the first capture', () async {
      final scanner = BarcodeScannerController(configuration: testConfiguration);
      harness.controllers.add(scanner);
      scanner.applyConfiguration(const ScannerConfiguration(camera: testCamera, zoomRatio: 0));
      scanner.initialize();
      expect(scanner.canStartCapture, isFalse);

      await scanner.capture();

      expect(harness.takeError().exception, isArgumentError);
      expect(harness.calls, isEmpty);
    });

    test('retains a complete immutable snapshot without an active session', () {
      final initial = controller.configuration;
      const next = ScannerConfiguration(camera: testCamera, zoomRatio: 3, torchEnabled: true, scanEnabled: true, scanDelay: 250);
      expect(controller.applyConfiguration(next), isTrue);
      expect(controller.configuration, same(next));
      expect(initial.zoomRatio, 1);
      expect(initial.torchEnabled, isFalse);
    });

    test('equivalent settings preserve snapshot identity', () {
      final initial = controller.configuration;
      expect(controller.applyConfiguration(const ScannerConfiguration(camera: testCamera, cropRect: CropRect())), isFalse);
      expect(controller.configuration, same(initial));
    });

    test('a new camera selection can reset the crop', () {
      debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
      controller.applyConfiguration(
        const ScannerConfiguration(
          cropRect: CropRect(scaleWidth: .5),
          camera: Camera(id: 'back-wide', position: CameraPosition.back, type: CameraType.wideAngle),
        ),
      );
      controller.applyConfiguration(testConfiguration);
      expect(controller.configuration.cropRect, isNull);
      expect(controller.cropRect, const CropRect());
      expect(controller.configuration.camera, testCamera);
    });

    test('invalid settings reject the whole snapshot without partial updates', () async {
      final original = controller.configuration;
      for (final delay in [-1, 0x80000000]) {
        controller.applyConfiguration(ScannerConfiguration(camera: testCamera, zoomRatio: 3, scanDelay: delay));
        await RuntimeHarness.flush();
        expect(harness.takeError().exception, isA<RangeError>());
      }
      for (final zoom in [0.0, -1.0, double.nan, double.infinity]) {
        controller.applyConfiguration(ScannerConfiguration(camera: testCamera, zoomRatio: zoom, torchEnabled: true));
        await RuntimeHarness.flush();
        expect(harness.takeError().exception, isArgumentError);
      }
      for (final crop in [
        const CropRect(scaleWidth: 0),
        const CropRect(scaleHeight: -1),
        const CropRect(scaleWidth: double.nan),
        const CropRect(scaleHeight: double.infinity),
        const CropRect(offsetX: double.nan),
        const CropRect(offsetY: double.infinity),
      ]) {
        controller.applyConfiguration(ScannerConfiguration(camera: testCamera, cropRect: crop, torchEnabled: true));
        await RuntimeHarness.flush();
        expect(harness.takeError().exception, isArgumentError);
      }
      expect(controller.configuration, same(original));
    });

    test('repeated invalid input reports once and blocks capture until corrected', () async {
      final errors = <Object>[];
      final scanner = BarcodeScannerController(configuration: testConfiguration, onError: (error, stack) => errors.add(error));
      harness.controllers.add(scanner);
      scanner.initialize();

      for (var i = 0; i < 2; i++) {
        expect(scanner.applyConfiguration(const ScannerConfiguration(camera: testCamera, zoomRatio: double.nan)), isFalse);
        await harness.runtime.capture(scanner);
      }
      expect(errors, [isArgumentError]);
      expect(harness.calls, isEmpty);
      expect(harness.errors, isEmpty);

      expect(scanner.applyConfiguration(testConfiguration), isTrue);
      await scanner.capture();
      expect(scanner.isCurrent, isTrue);
      expect(harness.methods.where((method) => method == 'capture'), hasLength(1));
    });

    test('invalid input preserves recognition on the current capture but blocks a new one', () async {
      const current = ScannerConfiguration(camera: testCamera, scanEnabled: true, zoomRatio: 2);
      controller.applyConfiguration(current);
      await controller.capture();
      harness.calls.clear();

      controller.applyConfiguration(const ScannerConfiguration(camera: testCamera, zoomRatio: 0));
      expect(controller.configuration, same(current));
      await RuntimeHarness.flush();
      expect(harness.takeError().exception, isArgumentError);
      controller.setForeground(false);
      await RuntimeHarness.flush();
      controller.setForeground(true);
      await RuntimeHarness.flush();
      expect(harness.methods, ['cancelScan', 'startScan']);

      await controller.release();
      harness.calls.clear();
      await controller.capture();
      expect(controller.isCurrent, isFalse);
      expect(harness.calls, isEmpty);

      controller.applyConfiguration(current);
      await controller.capture();
      final capture = harness.calls.singleWhere((call) => call.method == 'capture');
      expect(capture.arguments, containsPair('configuration', current.toCaptureArguments()));
    });

    test('a validation error cannot clear a native rejection of the last valid settings', () async {
      const rejected = ScannerConfiguration(camera: testCamera, zoomRatio: 20);
      controller.applyConfiguration(rejected);
      controller.rejectConfiguration(rejected, ZoomUnavailableException());
      controller.applyConfiguration(const ScannerConfiguration(camera: testCamera, zoomRatio: 0));
      controller.applyConfiguration(rejected);
      await controller.capture();

      expect(harness.takeError().exception, isArgumentError);
      expect(harness.calls, isEmpty);
      controller.applyConfiguration(const ScannerConfiguration(camera: testCamera, zoomRatio: 2));
      await controller.capture();
      expect(controller.isCurrent, isTrue);
    });

    test('delay boundary values are accepted', () {
      controller.applyConfiguration(const ScannerConfiguration(camera: testCamera, scanEnabled: true));
      expect(controller.configuration.scanDelay, 0);
      controller.applyConfiguration(const ScannerConfiguration(camera: testCamera, scanEnabled: true, scanDelay: 0x7fffffff));
      expect(controller.configuration.scanDelay, 0x7fffffff);
      expect(controller.configuration.scanEnabled, isTrue);
    });

    test('camera selection is accepted on Android and iOS', () async {
      const configuration = ScannerConfiguration(
        camera: Camera(id: 'back-wide', position: CameraPosition.back, type: CameraType.wideAngle),
      );
      final original = controller.configuration;
      debugDefaultTargetPlatformOverride = TargetPlatform.linux;
      controller.applyConfiguration(configuration);
      await RuntimeHarness.flush();
      expect(harness.takeError().exception, isA<UnsupportedError>());
      expect(controller.configuration, same(original));
      debugDefaultTargetPlatformOverride = TargetPlatform.android;
      controller.applyConfiguration(configuration);
      expect(controller.configuration, same(configuration));
      controller.applyConfiguration(original);
      debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
      controller.applyConfiguration(configuration);
      expect(controller.configuration, same(configuration));
    });
  });

  group('error delivery', () {
    for (final method in ['capture', 'release', 'pauseCameraMethod']) {
      test('a failed $method command reports once through the controller', () async {
        final errors = <Object>[];
        final scanner = BarcodeScannerController(configuration: testConfiguration, onError: (error, stack) => errors.add(error));
        harness.controllers.add(scanner);
        scanner.initialize();
        harness.handler = (call) async {
          if (call.method == method) throw PlatformException(code: method);
          return null;
        };

        await scanner.capture();
        if (method == 'release') await scanner.release();
        if (method == 'pauseCameraMethod') await scanner.suspend();

        expect((errors.single as PlatformException).code, method);
        expect(scanner.isCurrent, isFalse);
        expect(harness.errors, isEmpty);
      });
    }

    test('a synchronous settings failure is delivered after the update returns', () async {
      final runtime = _FailingSettingsRuntime();
      addTearDown(runtime.dispose);
      final errors = <Object>[];
      final scanner = BarcodeScannerController(configuration: testConfiguration, onError: (error, stack) => errors.add(error));
      addTearDown(scanner.dispose);
      scanner.initialize(runtime: runtime);

      scanner.setForeground(false);
      expect(errors, isEmpty);
      await RuntimeHarness.flush();

      expect(errors, [same(runtime.failure)]);
      expect(harness.errors, isEmpty);
    });

    test('disposing before delivery drops queued errors and ignores subsequent ones', () async {
      final errors = <Object>[];
      final scanner = BarcodeScannerController(configuration: testConfiguration, onError: (error, stack) => errors.add(error));
      harness.controllers.add(scanner);
      scanner.initialize();

      scanner.applyConfiguration(const ScannerConfiguration(camera: testCamera, zoomRatio: 0));
      scanner.dispose();
      await scanner.reportError(StateError('late'), StackTrace.current);

      expect(errors, isEmpty);
      expect(harness.errors, isEmpty);
    });

    test('unhandled errors reach Flutter asynchronously with their original stack', () async {
      final error = StateError('failed');
      final stack = StackTrace.current;

      final delivery = controller.reportError(error, stack);
      expect(harness.errors, isEmpty);
      await delivery;

      final details = harness.takeError();
      expect(details.exception, same(error));
      expect(details.stack, same(stack));
    });
  });

  group('visibility and lifetime', () {
    test('a covered scanner keeps its preview but cannot scan, focus or take over another capture', () async {
      controller.applyConfiguration(const ScannerConfiguration(camera: testCamera, scanEnabled: true));
      await controller.capture();
      expect(controller.isScanning, isTrue);
      expect(controller.canFocus, isTrue);

      controller.setForeground(false);
      expect(controller.previewPaused, isFalse);
      expect(controller.isScanning, isFalse);
      expect(controller.canFocus, isFalse);
      await controller.focus(locked: true);
      expect(harness.methods, isNot(contains('focus')));

      final other = harness.controller();
      await other.capture();
      await controller.capture();
      expect(controller.previewPaused, isTrue);
      expect(other.isCurrent, isTrue);
    });

    test('a manual pause freezes the preview and allows focus until capture is released', () async {
      controller.applyConfiguration(const ScannerConfiguration(camera: testCamera, scanEnabled: true));
      await controller.capture();
      controller.applyConfiguration(const ScannerConfiguration(camera: testCamera, scanEnabled: true, cameraPaused: true));
      expect(controller.previewPaused, isTrue);
      expect(controller.isScanning, isFalse);
      expect(controller.canFocus, isTrue);

      await controller.release();
      expect(controller.canFocus, isFalse);
      expect(controller.previewPaused, isTrue);
    });

    test('foreground suppresses recognition without losing the widget intent', () {
      const settings = ScannerConfiguration(camera: testCamera, scanEnabled: true, scanDelay: 100);
      controller.applyConfiguration(settings);
      controller.setForeground(false);
      expect(controller.configuration.scanEnabled, isFalse);
      expect(controller.configuration.scanDelay, 100);
      controller.setForeground(true);
      expect(controller.configuration, same(settings));
    });

    test('settings changed under a modal are restored when it closes', () {
      controller.setForeground(false);
      const settings = ScannerConfiguration(camera: testCamera, scanEnabled: true, zoomRatio: 3);
      controller.applyConfiguration(settings);
      expect(controller.configuration.scanEnabled, isFalse);
      controller.setForeground(true);
      expect(controller.configuration, same(settings));
    });

    test('disposal preserves settings and suppresses further callbacks', () {
      final scans = <Barcode>[];
      final torches = <bool>[];
      controller = harness.controller(onScan: scans.add, onTorchChanged: torches.add);
      final barcode = Barcode.fromJson({'raw_value': 'test', 'format': 256, 'value_type': 7});
      controller.addScanResult([barcode]);
      controller.addTorchState(true);
      final state = controller.configuration;
      controller.dispose();
      controller.addScanResult([barcode]);
      controller.addTorchState(false);
      controller.applyConfiguration(const ScannerConfiguration(camera: testCamera, zoomRatio: 4, scanEnabled: true));
      controller.setForeground(false);
      expect(controller.configuration, same(state));
      expect(scans, [barcode]);
      expect(torches, [true]);
    });
  });
});

/// Simulates an immediate failure while accepting new settings.
class _FailingSettingsRuntime extends ScannerRuntime {
  _FailingSettingsRuntime() : super(MlKitChannel());

  final failure = StateError('Failed to schedule settings update');

  @override
  void configurationChanged(ScannerConsumer consumer) => throw failure;
}
