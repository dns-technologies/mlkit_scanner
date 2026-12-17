import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mlkit_scanner/models/barcode.dart';
import 'package:mlkit_scanner/models/barcode_format.dart';
import 'package:mlkit_scanner/models/camera.dart';
import 'package:mlkit_scanner/models/camera_position.dart';
import 'package:mlkit_scanner/models/camera_resolution.dart';
import 'package:mlkit_scanner/models/camera_setting_failure.dart';
import 'package:mlkit_scanner/models/camera_type.dart';
import 'package:mlkit_scanner/models/crop_rect.dart';
import 'package:mlkit_scanner/platform/ml_kit_channel.dart';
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
      scanner.applyConfiguration(testConfiguration.copyWith(zoomRatio: 3, torchEnabled: true));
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
    test('an invalid initial crop falls back to the full preview until corrected', () async {
      final failures = <CameraSettingFailure<Object?>>[];
      final scanner = BarcodeScannerController(
        configuration: testConfiguration.copyWith(cropRect: const CropRect.only(left: double.nan)),
        onSettingsResult: failures.addAll,
      );
      harness.controllers.add(scanner);
      scanner.initialize();
      await scanner.capture();
      await RuntimeHarness.flush();
      expect(failures.single, isA<InvalidCropRect>());
      expect(scanner.cropRect, const CropRect());
      expect(scanner.isCurrent, isTrue);
      const crop = CropRect.symmetric(horizontal: .25);
      expect(scanner.applyConfiguration(testConfiguration.copyWith(cropRect: crop)), isTrue);
      expect(scanner.cropRect, crop);
      await RuntimeHarness.flush();
      expect(harness.methods.last, 'updateCameraSettings');
    });

    test('settings supplied before registration join the first batch', () async {
      final events = <Object>[];
      final scanner = BarcodeScannerController(
        configuration: testConfiguration,
        onSettingsStart: () => events.add('start'),
        onSettingsResult: events.addAll,
      );
      harness.controllers.add(scanner);
      scanner.applyConfiguration(testConfiguration.copyWith(zoomRatio: 0));
      scanner.initialize();
      expect(events, isEmpty);
      await scanner.capture();
      await RuntimeHarness.flush();
      expect(events, ['start', isA<ZoomOutOfRange>()]);
      expect(scanner.configuration.zoomRatio, 1);
    });

    test('retains a complete immutable snapshot without an active session', () {
      final initial = controller.configuration;
      final next = testConfiguration.copyWith(zoomRatio: 3, torchEnabled: true, scanEnabled: true, scanDelay: 250);
      expect(controller.applyConfiguration(next), isTrue);
      expect(controller.configuration, same(next));
      expect(initial.zoomRatio, 1);
      expect(initial.torchEnabled, isFalse);
    });

    test('equivalent settings preserve snapshot identity', () {
      final initial = controller.configuration;
      expect(controller.applyConfiguration(testConfiguration.copyWith(cropRect: const CropRect())), isFalse);
      expect(controller.configuration, same(initial));
    });

    test('a new camera selection can reset the crop', () {
      debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
      controller.applyConfiguration(
        testConfiguration.copyWith(
          cropRect: const CropRect.symmetric(horizontal: .25),
          camera: const Camera(id: 'back-wide', position: CameraPosition.back, type: CameraType.wideAngle),
        ),
      );
      controller.applyConfiguration(testConfiguration);
      expect(controller.configuration.cropRect, isNull);
      expect(controller.cropRect, const CropRect());
      expect(controller.configuration.camera, testCamera);
    });

    test('all invalid fields keep their last values while valid changes apply', () async {
      final results = <List<CameraSettingFailure<Object?>>>[];
      final scanner = BarcodeScannerController(
        configuration: testConfiguration.copyWith(zoomRatio: 3, scanDelay: 200),
        onSettingsResult: results.add,
      );
      harness.controllers.add(scanner);
      scanner.initialize();
      await scanner.capture();
      await RuntimeHarness.flush();
      expect(results.single, isEmpty);
      harness.calls.clear();
      scanner.applyConfiguration(
        testConfiguration.copyWith(
          zoomRatio: -1,
          scanDelay: 0x80000000,
          fps: 0,
          resolution: const CameraResolution.custom(width: 0, height: 640),
          cropRect: const CropRect.symmetric(horizontal: .5),
          torchEnabled: true,
          barcodeFormats: const {BarcodeFormat.unknown},
        ),
      );
      await RuntimeHarness.flush();
      expect(results, hasLength(2));
      expect(
        results.last,
        unorderedEquals([
          isA<InvalidScanDelay>(),
          isA<InvalidCropRect>(),
          isA<InvalidBarcodeFormats>(),
          isA<ZoomOutOfRange>(),
          isA<FpsUnsupported>(),
          isA<ResolutionUnsupported>(),
        ]),
      );
      expect(results.last.whereType<ZoomOutOfRange>().single.actual, 3);
      expect(results.last.whereType<InvalidScanDelay>().single.actual, 200);
      expect(harness.calls.single.arguments, {'captureId': harness.leases[scanner.id], 'torchEnabled': true});
      expect(() => results.last.clear(), throwsUnsupportedError);
    });

    test('repeated invalid input is reported once and a rollback is silent', () async {
      final results = <List<CameraSettingFailure<Object?>>>[];
      final scanner = BarcodeScannerController(configuration: testConfiguration, onSettingsResult: results.add);
      harness.controllers.add(scanner);
      scanner.initialize();
      await scanner.capture();
      harness.calls.clear();
      for (var i = 0; i < 2; i++) {
        scanner.applyConfiguration(testConfiguration.copyWith(zoomRatio: double.nan));
        await RuntimeHarness.flush();
      }
      expect(results, [
        isEmpty,
        [isA<ZoomOutOfRange>()],
      ]);
      expect(scanner.applyConfiguration(testConfiguration), isFalse);
      await RuntimeHarness.flush();
      expect(harness.calls, isEmpty);
      expect(results, hasLength(2));
    });

    test('invalid zoom preserves recognition and the accepted zoom across handoff', () async {
      final current = testConfiguration.copyWith(scanEnabled: true, zoomRatio: 2);
      controller.applyConfiguration(current);
      await controller.capture();
      harness.calls.clear();
      controller.applyConfiguration(current.copyWith(zoomRatio: 0));
      await RuntimeHarness.flush();
      expect(controller.configuration.zoomRatio, 2);
      controller.setForeground(false);
      await RuntimeHarness.flush();
      controller.setForeground(true);
      await RuntimeHarness.flush();
      expect(harness.methods, ['cancelScan', 'startScan']);
      await controller.release();
      await controller.capture();
      final capture = harness.calls.singleWhere((call) => call.method == 'capture');
      expect(capture.arguments, containsPair('configuration', current.toCaptureArguments()));
    });

    test('a valid update after an invalid field does not discard independent settings', () async {
      await controller.capture();
      controller.applyConfiguration(testConfiguration.copyWith(zoomRatio: double.infinity, torchEnabled: true));
      await RuntimeHarness.flush();
      expect(controller.configuration.torchEnabled, isTrue);
      controller.applyConfiguration(testConfiguration.copyWith(zoomRatio: 2, torchEnabled: true));
      await RuntimeHarness.flush();
      expect(harness.calls.last.arguments, {'captureId': harness.leases[controller.id], 'zoomRatio': 2.0});
    });

    test('capture and a later batch return all adjustments without replaying the successful controls', () async {
      final results = <List<CameraSettingFailure<Object?>>>[];
      final requested = testConfiguration.copyWith(scanEnabled: true, zoomRatio: 4, torchEnabled: true, fps: 60);
      final scanner = BarcodeScannerController(configuration: requested, onSettingsResult: results.add);
      harness.controllers.add(scanner);
      scanner.initialize();
      harness.handler =
          (call) async => switch (call.method) {
            'capture' => {
              'fps': 30,
              'resolution': {'width': 640, 'height': 480},
              'zoomRatio': 2.0,
              'torchEnabled': false,
            },
            'updateCameraSettings' => {'zoomRatio': 2.0, 'torchEnabled': false},
            _ => null,
          };
      await scanner.capture();
      await RuntimeHarness.flush();
      expect(results.single, [isA<ResolutionUnsupported>(), isA<FpsUnsupported>(), isA<ZoomRejected>(), isA<FlashRejected>()]);
      expect(scanner.configuration.resolution, CameraResolution.sd);
      expect(scanner.configuration.fps, 30);
      expect(scanner.configuration.zoomRatio, 2);
      expect(scanner.configuration.torchEnabled, isFalse);
      harness.calls.clear();
      final accepted = scanner.configuration;
      expect(scanner.applyConfiguration(accepted), isFalse);
      scanner.applyConfiguration(accepted.copyWith(zoomRatio: 5, torchEnabled: true, scanDelay: 100));
      await RuntimeHarness.flush();
      expect(results.last, [isA<ZoomRejected>(), isA<FlashRejected>()]);
      expect(harness.methods, ['updateCameraSettings', 'setScanDelay']);
      expect(scanner.applyConfiguration(accepted.copyWith(scanDelay: 100)), isFalse);
      await RuntimeHarness.flush();
      expect(results, hasLength(2));
      expect(harness.methods, ['updateCameraSettings', 'setScanDelay']);
    });

    test('delay boundary values are accepted', () {
      controller.applyConfiguration(testConfiguration.copyWith(scanEnabled: true));
      expect(controller.configuration.scanDelay, 0);
      controller.applyConfiguration(testConfiguration.copyWith(scanEnabled: true, scanDelay: 0x7fffffff));
      expect(controller.configuration.scanDelay, 0x7fffffff);
      expect(controller.configuration.scanEnabled, isTrue);
    });

    test('camera selection is accepted on Android and iOS', () async {
      final configuration = testConfiguration.copyWith(
        camera: const Camera(id: 'back-wide', position: CameraPosition.back, type: CameraType.wideAngle),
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

      scanner.applyConfiguration(testConfiguration.copyWith(zoomRatio: 0));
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
      controller.applyConfiguration(testConfiguration.copyWith(scanEnabled: true));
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

    test('a manual pause freezes the preview and immediately disables focus', () async {
      controller.applyConfiguration(testConfiguration.copyWith(scanEnabled: true));
      await controller.capture();
      controller.applyConfiguration(testConfiguration.copyWith(scanEnabled: true, cameraPaused: true));
      expect(controller.previewPaused, isTrue);
      expect(controller.isScanning, isFalse);
      expect(controller.canFocus, isFalse);

      await controller.release();
      expect(controller.canFocus, isFalse);
      expect(controller.previewPaused, isTrue);
    });

    test('foreground suppresses recognition without losing the widget intent', () {
      final settings = testConfiguration.copyWith(scanEnabled: true, scanDelay: 100);
      controller.applyConfiguration(settings);
      controller.setForeground(false);
      expect(controller.configuration.scanEnabled, isFalse);
      expect(controller.configuration.scanDelay, 100);
      controller.setForeground(true);
      expect(controller.configuration, same(settings));
    });

    test('settings changed under a modal are restored when it closes', () {
      controller.setForeground(false);
      final settings = testConfiguration.copyWith(scanEnabled: true, zoomRatio: 3);
      controller.applyConfiguration(settings);
      expect(controller.configuration.scanEnabled, isFalse);
      controller.setForeground(true);
      expect(controller.configuration, same(settings));
    });

    test('disposal preserves settings and suppresses further callbacks', () {
      final scans = <Barcode>[];
      controller = harness.controller(onScan: scans.add);
      final barcode = Barcode.fromJson({'raw_value': 'test', 'format': 256, 'value_type': 7});
      controller.addScanResult([barcode]);
      final state = controller.configuration;
      controller.dispose();
      controller.addScanResult([barcode]);
      controller.applyConfiguration(testConfiguration.copyWith(zoomRatio: 4, scanEnabled: true));
      controller.setForeground(false);
      expect(controller.configuration, same(state));
      expect(scans, [barcode]);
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
