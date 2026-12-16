import 'dart:async';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mlkit_scanner/exceptions/scanner_exception.dart';
import 'package:mlkit_scanner/models/barcode.dart';
import 'package:mlkit_scanner/models/crop_rect.dart';
import 'package:mlkit_scanner/platform/ml_kit_channel.dart';
import 'package:mlkit_scanner/platform/scanner_configuration.dart';
import 'package:mlkit_scanner/platform/scanner_runtime.dart';
import 'package:mlkit_scanner/src/platform/scanner_controller.dart';
import 'package:mlkit_scanner/utils/mlkit_utils.dart';
import '../support/runtime_harness.dart';

void main() => group('$ScannerRuntime', () {
  group('configuration', () {
    TestWidgetsFlutterBinding.ensureInitialized();
    late RuntimeHarness h;
    setUp(() => h = RuntimeHarness());
    tearDown(() => h.dispose());

    test('rapid changes wait for the physical stop and apply only the latest settings', () async {
      final a = h.controller(scanning: true);
      a.applyConfiguration(testConfiguration.copyWith(scanEnabled: true, previewEnabled: false));
      await a.capture();
      final first = h.leases[a.id];
      final stopped = Completer<void>();
      h.handler = (call) async {
        if (call.method == 'pauseCameraMethod') await stopped.future;
        return null;
      };
      h.calls.clear();
      await a.configure(scanEnabled: false);
      await RuntimeHarness.flush();
      await a.configure(scanEnabled: true);
      await a.configure(zoomRatio: 2);
      await RuntimeHarness.flush();
      expect(h.methods, ['pauseCameraMethod']);
      stopped.complete();
      await RuntimeHarness.flush();
      expect(h.methods, ['pauseCameraMethod', 'capture']);
      expect(h.leases[a.id], isNot(first));
      expect(h.calls.last.arguments['configuration']['zoomRatio'], 2);
      expect(a.canFocus, isTrue);
    });

    test('switching off during restart stops the replacement stream and backgrounding does not stop it twice', () async {
      final a = h.controller();
      const idle = ScannerConfiguration(camera: testCamera, previewEnabled: false);
      await a.capture();
      a.applyConfiguration(idle);
      await RuntimeHarness.flush();
      expect(a.captureState.value, ScannerCaptureState.idle);
      expect(a.canFocus, isFalse);
      h.calls.clear();
      final started = Completer<void>();
      h.handler = (call) async {
        if (call.method == 'capture') await started.future;
        return null;
      };
      await a.configure(scanEnabled: true);
      await RuntimeHarness.flush();
      await a.configure(scanEnabled: false);
      started.complete();
      await RuntimeHarness.flush();
      expect(a.captureState.value, ScannerCaptureState.idle);
      await a.suspend();
      expect(h.methods, ['capture', 'pauseCameraMethod', 'release']);
    });

    test('camera updates send only changed settings in one call scoped to the current lease', () async {
      final a = h.controller();
      await h.runtime.capture(a);
      h.calls.clear();

      await a.configure(zoomRatio: 3, torchEnabled: true, cropRect: const CropRect(scaleWidth: .5));
      await RuntimeHarness.flush();

      expect(h.methods, ['updateCameraSettings']);
      expect(h.calls.single.arguments, {
        'captureId': h.leases[a.id],
        'zoomRatio': 3.0,
        'torchEnabled': true,
        'cropRect': const CropRect(scaleWidth: .5).toJson(),
      });
      h.calls.clear();
      await a.configure(zoomRatio: 3, torchEnabled: true, cropRect: const CropRect(scaleWidth: .5));
      await RuntimeHarness.flush();
      expect(h.calls, isEmpty);

      await a.configure(zoomRatio: 4);
      await RuntimeHarness.flush();
      expect(h.methods, ['updateCameraSettings']);
      expect(h.calls.single.arguments, {'captureId': h.leases[a.id], 'zoomRatio': 4.0});
    });

    test('inactive configuration is restored by a single complete capture snapshot', () async {
      final a = h.controller();
      final b = h.controller();
      await h.runtime.capture(a);
      await h.runtime.capture(b);
      h.calls.clear();
      await a.configure(zoomRatio: 3);
      await a.configure(torchEnabled: !a.configuration.torchEnabled);
      await a.configure(scanEnabled: true, scanDelay: 250);
      await RuntimeHarness.flush();
      expect(h.calls, isEmpty);
      await h.runtime.capture(a);
      final resume = h.calls.singleWhere((c) => c.method == 'capture');
      expect(resume.arguments, containsPair('captureId', h.leases[a.id]));
      expect(resume.arguments, containsPair('viewId', a.id));
      expect((resume.arguments as Map)['configuration'], allOf(containsPair('zoomRatio', 3.0), containsPair('torchEnabled', true)));
      expect(resume.arguments, containsPair('delay', 250));
      expect(h.methods, isNot(contains('startScan')));
      expect(h.methods, isNot(contains('pauseCameraMethod')));
    });

    test('capture uses the latest layout measured while retaining the outgoing preview', () async {
      final incoming = h.controller();
      final outgoing = BarcodeScannerController(
        configuration: testConfiguration,
        retainPreview: () async => incoming.updateGeometry(const Size(480, 640)),
      );
      h.controllers.add(outgoing);
      outgoing.initialize();
      await outgoing.capture();
      incoming.updateGeometry(const Size(320, 480));
      h.calls.clear();

      await incoming.capture();

      final capture = h.calls.singleWhere((call) => call.method == 'capture');
      expect(capture.arguments, containsPair('geometry', {'width': 480, 'height': 640}));
      expect(h.methods, isNot(contains('updatePreviewGeometry')));
    });

    test('changes before startup are folded into its full snapshot', () async {
      final a = h.controller();
      final capture = h.runtime.capture(a);
      await a.configure(zoomRatio: 3);
      await a.configure(torchEnabled: !a.configuration.torchEnabled);
      await capture;
      final resume = h.calls.singleWhere((c) => c.method == 'capture');
      expect((resume.arguments as Map)['configuration'], containsPair('zoomRatio', 3.0));
      expect(h.methods, isNot(contains('updateCameraSettings')));
    });

    test('synchronous settings and focus changes send only their latest values in order', () async {
      final controller = h.controller();
      await controller.capture();
      h.calls.clear();

      controller.applyConfiguration(const ScannerConfiguration(camera: testCamera, zoomRatio: 2));
      final first = controller.focus(locked: true);
      controller.applyConfiguration(const ScannerConfiguration(camera: testCamera, zoomRatio: 3, torchEnabled: true));
      final last = controller.focus(locked: false);
      await Future.wait([first, last]);

      expect(h.methods, ['updateCameraSettings', 'focus']);
      expect(h.calls.first.arguments, {'captureId': h.leases[controller.id], 'zoomRatio': 3.0, 'torchEnabled': true});
      expect(h.calls.last.arguments, {'captureId': h.leases[controller.id], 'locked': false});
    });

    test('handoff discards settings and focus scheduled by the previous owner', () async {
      final a = h.controller();
      final b = h.controller();
      await a.capture();
      h.calls.clear();

      a.applyConfiguration(const ScannerConfiguration(camera: testCamera, zoomRatio: 2));
      final focus = a.focus(locked: true);
      await b.capture();
      await focus;

      expect(h.methods, ['release', 'capture']);
      expect(h.calls.last.arguments, containsPair('viewId', b.id));
    });

    test('busy control coalesces intermediate states and applies the latest value', () async {
      final a = h.controller();
      await h.runtime.capture(a);
      h.calls.clear();
      final ack = Completer<void>();
      h.handler = (call) async {
        if (call.method == 'updateCameraSettings' && (call.arguments as Map)['zoomRatio'] == 2) {
          await ack.future;
        }
        return null;
      };
      await a.configure(zoomRatio: 2);
      await a.configure(zoomRatio: 3);
      await a.configure(zoomRatio: 4);
      await RuntimeHarness.flush();
      expect(h.methods, ['updateCameraSettings']);
      ack.complete();
      await RuntimeHarness.flush();
      expect(h.calls.map((c) => (c.arguments as Map)['zoomRatio']), [2.0, 4.0]);
    });

    test('pending batch restores all settings when intent returns to the acknowledged snapshot', () async {
      final a = h.controller();
      await h.runtime.capture(a);
      h.calls.clear();
      final ack = Completer<void>();
      addTearDown(() {
        if (!ack.isCompleted) ack.complete();
      });
      h.handler = (call) async {
        if (call.method == 'updateCameraSettings') await ack.future;
        return null;
      };
      await a.configure(zoomRatio: 2, torchEnabled: true);
      await a.configure(zoomRatio: 3, torchEnabled: true);
      await a.configure(zoomRatio: 1, torchEnabled: false);
      await RuntimeHarness.flush();
      expect(h.methods, ['updateCameraSettings']);
      ack.complete();
      await RuntimeHarness.flush();
      expect(h.methods, ['updateCameraSettings', 'updateCameraSettings']);
      expect(h.calls.map((call) => call.arguments), [
        {'captureId': h.leases[a.id], 'zoomRatio': 2.0, 'torchEnabled': true},
        {'captureId': h.leases[a.id], 'zoomRatio': 1.0, 'torchEnabled': false},
      ]);
    });

    test('capture becomes ready only after settings changed during startup are acknowledged', () async {
      final ack = Completer<void>();
      final settings = Completer<void>();
      h.handler = (call) async {
        if (call.method == 'capture') await ack.future;
        if (call.method == 'updateCameraSettings') await settings.future;
        return null;
      };
      final a = h.controller();
      await a.configure(zoomRatio: 2);
      var completed = false;
      final capture = h.runtime.capture(a).then((_) => completed = true);
      await RuntimeHarness.flush();
      final activation = h.calls.singleWhere((call) => call.method == 'capture');
      expect((activation.arguments as Map)['configuration'], containsPair('zoomRatio', 2.0));
      await a.configure(zoomRatio: 4);
      await a.configure(torchEnabled: !a.configuration.torchEnabled);
      await a.configure(cropRect: const CropRect(scaleWidth: .5));
      expect(h.methods, isNot(contains('updateCameraSettings')));
      ack.complete();
      await RuntimeHarness.flush();
      expect(h.methods, containsAllInOrder(['capture', 'updateCameraSettings']));
      expect(h.calls.singleWhere((call) => call.method == 'updateCameraSettings').arguments, {
        'captureId': h.leases[a.id],
        'zoomRatio': 4.0,
        'torchEnabled': true,
        'cropRect': const CropRect(scaleWidth: .5).toJson(),
      });
      expect(completed, isFalse);
      expect(a.captureState.value, isNot(ScannerCaptureState.ready));

      settings.complete();
      await capture;
      expect(a.captureState.value, ScannerCaptureState.ready);
    });

    test('one failed reconciliation reports once and a later update can recover', () async {
      final a = h.controller();
      await h.runtime.capture(a);
      final ack = Completer<void>();
      h.handler = (call) async {
        if (call.method == 'updateCameraSettings') await ack.future;
        return null;
      };
      await a.configure(zoomRatio: 2, torchEnabled: true);
      ack.completeError(PlatformException(code: 'zoom-failed'));
      await RuntimeHarness.flush();
      expect(h.takeError().exception, isA<UnknownScannerException>());
      h.handler = null;
      await a.configure(zoomRatio: 4);
      await RuntimeHarness.flush();
      expect(
        h.calls.lastWhere((c) => c.method == 'capture').arguments,
        containsPair('configuration', a.configuration.toCaptureArguments()),
      );
    });

    test('focus and geometry do not retry rejected settings, even when queued before the failure', () async {
      final controller = h.controller();
      await controller.capture();
      h.calls.clear();
      final pending = Completer<void>();
      h.handler = (call) async {
        if (call.method == 'updateCameraSettings') await pending.future;
        if (call.method == 'capture') throw PlatformException(code: '6');
        return null;
      };

      await controller.configure(zoomRatio: 20);
      await RuntimeHarness.flush();
      controller.updateGeometry(const Size(100, 200));
      final focus = controller.focus(locked: true);
      pending.completeError(PlatformException(code: '6'));
      await focus;
      controller.updateGeometry(const Size(200, 300));
      await controller.focus(locked: false);
      await controller.configure(zoomRatio: 20);
      await RuntimeHarness.flush();
      expect(h.takeError().exception, isA<ZoomUnavailableException>());
      expect(h.methods, isNot(contains('capture')));
      expect(h.methods.where((method) => method == 'updateCameraSettings'), hasLength(1));

      h.handler = null;
      await controller.configure(zoomRatio: 2);
      await RuntimeHarness.flush();
      final retry = h.calls.singleWhere((call) => call.method == 'capture');
      expect(retry.arguments, containsPair('configuration', controller.configuration.toCaptureArguments()));
      expect(retry.arguments, containsPair('geometry', {'width': 200.0, 'height': 300.0}));
    });

    test('a transient control failure can recover on a new capture without changing settings', () async {
      final controller = h.controller();
      await controller.capture();
      h.handler = (call) async {
        if (call.method == 'updateCameraSettings') throw PlatformException(code: '9');
        return null;
      };
      await controller.configure(zoomRatio: 2);
      await RuntimeHarness.flush();
      await controller.focus(locked: true);
      expect(h.methods.where((method) => method == 'capture'), hasLength(1));
      expect(h.takeError().exception, isA<CameraException>());

      await controller.release();
      await controller.capture();
      expect(controller.captureState.value, ScannerCaptureState.ready);
      expect(h.methods.where((method) => method == 'capture'), hasLength(2));
      expect(h.calls.last.arguments, containsPair('configuration', controller.configuration.toCaptureArguments()));
    });

    test('failed scan cancellation still applies zoom and blocks the old subscription', () async {
      final scans = <Barcode>[];
      final controller = h.controller(scanning: true, onScan: scans.add);
      await controller.capture();
      final capture = h.leases[controller.id]!;
      final oldSubscription = h.scans[capture];
      h.calls.clear();
      h.handler = (call) async {
        if (call.method == 'cancelScan') throw PlatformException(code: '9', message: 'cancel failed');
        return null;
      };

      await controller.configure(scanEnabled: false, zoomRatio: 2);
      await RuntimeHarness.flush();
      expect(h.methods, ['cancelScan', 'updateCameraSettings']);
      expect(h.calls.last.arguments, {'captureId': capture, 'zoomRatio': 2.0});
      expect(h.takeError().exception, isA<PlatformException>().having((e) => e.message, 'message', 'cancel failed'));

      await controller.configure(scanEnabled: true);
      await RuntimeHarness.flush();
      await h.event(controller.id, 'stale', subscriptionId: oldSubscription);
      await h.event(controller.id, 'current');
      expect(scans.single.rawValue, 'current');
      expect(h.methods, ['cancelScan', 'updateCameraSettings', 'startScan']);
      expect(h.errors, isEmpty);
    });

    test('a rejected zoom does not prevent recognition from stopping behind a popup', () async {
      final controller = h.controller(scanning: true);
      await controller.capture();
      h.handler = (call) async {
        if (call.method == 'updateCameraSettings') throw PlatformException(code: '6');
        return null;
      };
      await controller.configure(zoomRatio: 20);
      await RuntimeHarness.flush();
      h.calls.clear();
      controller.setForeground(false);
      await RuntimeHarness.flush();
      expect(h.methods, ['cancelScan']);
      expect(h.takeError().exception, isA<ZoomUnavailableException>());
    });

    test('a correction made during startup survives the previous native rejection', () async {
      final controller = h.controller();
      final pending = Completer<void>();
      h.handler = (call) async {
        if (call.method == 'capture') await pending.future;
        return null;
      };
      final capture = controller.capture();
      await RuntimeHarness.flush();
      await controller.configure(zoomRatio: 2);
      h.handler = null;
      pending.completeError(PlatformException(code: '6'));
      await capture;
      expect(controller.captureState.value, ScannerCaptureState.ready);
      expect(h.takeError().exception, isA<ZoomUnavailableException>());
      expect(h.calls.last.arguments, containsPair('configuration', controller.configuration.toCaptureArguments()));
    });

    test('a corrected configuration is applied after a pending update fails', () async {
      final controller = h.controller();
      await controller.capture();
      h.calls.clear();
      final pending = Completer<void>();
      addTearDown(() {
        if (!pending.isCompleted) pending.complete();
      });
      h.handler = (call) async {
        if (call.method == 'updateCameraSettings') await pending.future;
        return null;
      };
      await controller.configure(zoomRatio: 2);
      await RuntimeHarness.flush();
      await controller.configure(zoomRatio: 3);
      await controller.configure(torchEnabled: true);

      pending.completeError(PlatformException(code: 'zoom-failed'));
      await RuntimeHarness.flush();

      expect(h.takeError().exception, isA<UnknownScannerException>());
      expect(h.methods, ['updateCameraSettings', 'capture']);
      expect(h.calls.last.arguments, containsPair('configuration', controller.configuration.toCaptureArguments()));
    });

    test('the error handler can correct settings before the next camera command', () async {
      final errors = <Object>[];
      late final BarcodeScannerController controller;
      controller = BarcodeScannerController(
        configuration: testConfiguration,
        onError: (error, stack) {
          errors.add(error);
          controller.applyConfiguration(const ScannerConfiguration(camera: testCamera, zoomRatio: 3));
        },
      );
      h.controllers.add(controller);
      controller.initialize();
      await controller.capture();
      h.calls.clear();
      h.handler = (call) async {
        if (call.method == 'updateCameraSettings') throw PlatformException(code: 'zoom-failed');
        return null;
      };

      await controller.configure(zoomRatio: 2);
      await RuntimeHarness.flush();

      expect(errors, hasLength(1));
      expect(h.errors, isEmpty);
      expect(h.methods, ['updateCameraSettings', 'capture']);
      expect(h.calls.last.arguments, containsPair('configuration', controller.configuration.toCaptureArguments()));
    });

    test('disposing in the error handler cancels a pending settings correction', () async {
      final errors = <Object>[];
      late final BarcodeScannerController controller;
      controller = BarcodeScannerController(
        configuration: testConfiguration,
        onError: (error, stack) {
          errors.add(error);
          controller.dispose();
        },
      );
      h.controllers.add(controller);
      controller.initialize();
      await controller.capture();
      h.calls.clear();
      final pending = Completer<void>();
      addTearDown(() {
        if (!pending.isCompleted) pending.complete();
      });
      h.handler = (call) async {
        if (call.method == 'updateCameraSettings') await pending.future;
        return null;
      };
      await controller.configure(zoomRatio: 2);
      await RuntimeHarness.flush();
      await controller.configure(zoomRatio: 3);

      pending.completeError(PlatformException(code: 'zoom-failed'));
      await RuntimeHarness.flush();

      expect(errors, hasLength(1));
      expect(h.errors, isEmpty);
      expect(controller.isCurrent, isFalse);
      expect(controller.isDisposed, isTrue);
      expect(h.methods, ['updateCameraSettings', 'release']);
    });

    test('focus waits for the corrected configuration after a settings update fails', () async {
      final controller = h.controller();
      await controller.capture();
      h.calls.clear();
      final pending = Completer<void>();
      final restored = Completer<void>();
      addTearDown(() {
        if (!pending.isCompleted) pending.complete();
        if (!restored.isCompleted) restored.complete();
      });
      h.handler = (call) async {
        if (call.method == 'updateCameraSettings') await pending.future;
        if (call.method == 'capture') await restored.future;
        return null;
      };
      await controller.configure(zoomRatio: 2);
      await RuntimeHarness.flush();
      await controller.configure(zoomRatio: 3);
      var completed = false;
      final focus = controller.focus(locked: true).then((_) => completed = true);

      pending.completeError(PlatformException(code: 'zoom-failed'));
      await RuntimeHarness.flush();

      expect(completed, isFalse);
      expect(h.methods, ['updateCameraSettings', 'capture']);

      restored.complete();
      await focus;

      expect(completed, isTrue);
      expect(h.methods, ['updateCameraSettings', 'capture', 'focus']);
      expect(h.takeError().exception, isA<UnknownScannerException>());
    });

    test('a failed configuration is retried only after settings change', () async {
      final controller = h.controller();
      await controller.capture();
      h.calls.clear();
      final pending = Completer<void>();
      addTearDown(() {
        if (!pending.isCompleted) pending.complete();
      });
      h.handler = (call) async {
        if (call.method != 'updateCameraSettings') return null;
        if ((call.arguments as Map)['zoomRatio'] == 2) {
          await pending.future;
        } else {
          throw PlatformException(code: 'zoom-failed');
        }
        return null;
      };
      await controller.configure(zoomRatio: 2);
      await RuntimeHarness.flush();
      await controller.configure(zoomRatio: 3);

      pending.complete();
      await RuntimeHarness.flush();

      expect(h.takeError().exception, isA<UnknownScannerException>());
      expect(h.methods, ['updateCameraSettings', 'updateCameraSettings']);
    });

    test('settings changed during frame retention are applied once even if the update fails', () async {
      final frame = Completer<void>();
      addTearDown(() {
        if (!frame.isCompleted) frame.complete();
      });
      final controller = BarcodeScannerController(configuration: testConfiguration, retainPreview: () => frame.future);
      h.controllers.add(controller);
      controller.initialize();
      await controller.capture();
      h.calls.clear();
      h.handler = (call) async {
        if (call.method == 'updateCameraSettings') throw PlatformException(code: 'zoom-failed');
        return null;
      };

      await controller.configure(cameraPaused: true, zoomRatio: 2);
      await RuntimeHarness.flush();
      expect(h.calls, isEmpty);
      await controller.configure(cameraPaused: false, zoomRatio: 3);
      frame.complete();
      await RuntimeHarness.flush();

      expect(h.takeError().exception, isA<UnknownScannerException>());
      expect(h.methods, ['updateCameraSettings']);
      expect(h.calls.single.arguments, containsPair('zoomRatio', 3.0));
    });

    test('disabled recognition retains delay in Dart and applies it once when started', () async {
      final a = h.controller();
      await h.runtime.capture(a);
      h.calls.clear();
      await a.configure(scanDelay: 100);
      await a.configure(scanDelay: 250);
      await RuntimeHarness.flush();
      expect(h.calls, isEmpty);

      await a.configure(scanEnabled: true, scanDelay: a.configuration.scanDelay);
      await RuntimeHarness.flush();
      expect(h.methods, ['startScan']);
      expect(h.calls.last.arguments, containsPair('delay', 250));

      h.calls.clear();
      await a.configure(scanDelay: 500);
      await RuntimeHarness.flush();
      expect(h.methods, ['setScanDelay']);
      expect(h.calls.single.arguments, containsPair('delay', 500));
    });

    test('delay changed during scan startup is reconciled after its acknowledgment', () async {
      final a = h.controller();
      await h.runtime.capture(a);
      h.calls.clear();
      final started = Completer<void>();
      h.handler = (call) async {
        if (call.method == 'startScan') await started.future;
        return null;
      };
      await a.configure(scanEnabled: true, scanDelay: 100);
      await RuntimeHarness.flush();
      await a.configure(scanDelay: 250);
      await RuntimeHarness.flush();
      expect(h.methods, ['startScan']);
      started.complete();
      await RuntimeHarness.flush();
      expect(h.methods, ['startScan', 'setScanDelay']);
      expect(h.calls.first.arguments, containsPair('delay', 100));
      expect(h.calls.last.arguments, containsPair('delay', 250));
    });

    test('starting recognition during a Dart-only update is not lost at drain completion', () async {
      final a = h.controller();
      await h.runtime.capture(a);
      h.calls.clear();
      final delay = a.configure(scanDelay: 100);
      final start = a.configure(scanEnabled: true, scanDelay: 250);
      await Future.wait([delay, start]);
      await RuntimeHarness.flush();
      expect(h.methods, ['startScan']);
      expect(h.calls.last.arguments, containsPair('delay', 250));
    });

    test('settings arriving around the initial activation acknowledgment are always applied', () async {
      for (var microtasks = 0; microtasks <= 24; microtasks++) {
        final a = h.controller();
        h.calls.clear();
        void updateAfter(int remaining) {
          if (remaining == 0) {
            unawaited(a.configure(zoomRatio: 2));
          } else {
            scheduleMicrotask(() => updateAfter(remaining - 1));
          }
        }

        h.handler = (call) async {
          if (call.method == 'capture') updateAfter(microtasks);
          return null;
        };
        await h.runtime.capture(a);
        await RuntimeHarness.flush();
        final zooms = h.calls.where((call) => call.method == 'capture' || call.method == 'updateCameraSettings').map((call) {
          final arguments = call.arguments as Map;
          return call.method == 'updateCameraSettings' ? arguments['zoomRatio'] : (arguments['configuration'] as Map)['zoomRatio'];
        });
        expect(zooms.last, 2.0, reason: 'Update delayed by $microtasks microtasks');
      }
    });
  });

  group('ownership races', () {
    TestWidgetsFlutterBinding.ensureInitialized();
    late RuntimeHarness h;
    setUp(() => h = RuntimeHarness());
    tearDown(() => h.dispose());

    test('events must match the consumer even with valid capture and subscription ids', () async {
      final scans = <Barcode>[];
      final torch = <bool>[];
      final a = h.controller(scanning: true, onScan: scans.add, onTorchChanged: torch.add);
      await a.capture();

      final other = h.controller();
      await h.event(other.id, 'wrong view', captureId: h.leases[a.id]);
      expect(scans, isEmpty);
      expect(torch, isEmpty);
      await h.event(a.id, 'current');
      expect(scans.single.rawValue, 'current');
      expect(torch, [true]);
    });

    test('disabling and re-enabling a busy scan never reopens its old subscription', () async {
      final scans = <Barcode>[];
      final a = h.controller(scanning: true, onScan: scans.add);
      await a.capture();
      final capture = h.leases[a.id]!;
      final old = h.scans[capture]!;
      final control = Completer<void>();
      h.handler = (call) async {
        if (call.method == 'updateCameraSettings') await control.future;
        return null;
      };

      await a.configure(zoomRatio: 2);
      await a.configure(scanEnabled: false);
      await a.configure(scanEnabled: true);
      await h.event(a.id, 'waiting', subscriptionId: old);
      control.complete();
      await RuntimeHarness.flush();
      await h.event(a.id, 'stale', subscriptionId: old);
      await h.event(a.id, 'fresh');

      expect(h.scans[capture], isNot(old));
      expect(h.methods.where((method) => method == 'startScan'), hasLength(1));
      expect(scans.single.rawValue, 'fresh');
    });

    test('a rejected scan subscription stops accepting events until a successful retry', () async {
      final scans = <Barcode>[];
      final a = h.controller(onScan: scans.add);
      await a.capture();
      h.handler = (call) async {
        if (call.method == 'startScan') throw PlatformException(code: 'failed');
        return null;
      };

      await a.configure(scanEnabled: true);
      await RuntimeHarness.flush();
      expect(h.takeError().exception, isA<UnknownScannerException>());
      await h.event(a.id, 'rejected');
      expect(scans, isEmpty);

      h.handler = null;
      await a.configure(scanDelay: 50);
      await RuntimeHarness.flush();
      await h.event(a.id, 'new');
      expect(scans.single.rawValue, 'new');
    });

    test('handoff from A to B and back to A only releases and captures at each switch', () async {
      final results = <String?>[];
      final a = h.controller(scanning: true, onScan: (barcode) => results.add(barcode.rawValue));
      final b = h.controller(scanning: true);
      await h.runtime.capture(a);
      final originalCapture = h.leases[a.id];
      final originalScan = h.scans[originalCapture];
      h.calls.clear();

      await h.runtime.capture(b);
      await h.runtime.capture(a);
      await h.event(a.id, 'old', captureId: originalCapture, subscriptionId: originalScan);
      await h.event(a.id, 'current');

      expect(h.methods, ['release', 'capture', 'release', 'capture']);
      expect(results, ['current']);
      expect(h.leases[a.id], isNot(originalCapture));
      expect(h.scans[h.leases[a.id]], isNot(originalScan));
    });

    test('handoff bypasses unfinished old controls and suppresses late errors', () async {
      final a = h.controller();
      final b = h.controller();
      await h.runtime.capture(a);
      final old = Completer<void>();
      h.handler = (call) async {
        if (call.method == 'updateCameraSettings') await old.future;
        return null;
      };
      await a.configure(zoomRatio: 2);
      await a.configure(torchEnabled: !a.configuration.torchEnabled);
      await h.runtime.capture(b);
      expect(h.runtime.isCurrent(b), isTrue);
      expect(h.methods, isNot(contains('pauseCameraMethod')));
      old.completeError(PlatformException(code: 'old'));
      await RuntimeHarness.flush();
      expect(h.errors, isEmpty);
      expect(h.calls.where((call) => call.method == 'updateCameraSettings'), hasLength(1));
    });

    test('disposing the incoming owner during frame retention preserves the current capture', () async {
      final incoming = h.controller();
      final current = BarcodeScannerController(configuration: testConfiguration, retainPreview: () async => incoming.dispose());
      h.controllers.add(current);
      current.initialize();
      await current.capture();
      h.calls.clear();

      await incoming.capture();

      expect(current.isCurrent, isTrue);
      expect(current.captureState.value, ScannerCaptureState.ready);
      expect(h.calls, isEmpty);
    });

    test('invalid settings during frame retention prevent the incoming capture from taking ownership', () async {
      final incoming = h.controller();
      final current = BarcodeScannerController(
        configuration: testConfiguration,
        retainPreview: () async => incoming.applyConfiguration(const ScannerConfiguration(camera: testCamera, zoomRatio: 0)),
      );
      h.controllers.add(current);
      current.initialize();
      await current.capture();
      h.calls.clear();

      await incoming.capture();

      expect(h.takeError().exception, isArgumentError);
      expect(current.isCurrent, isTrue);
      expect(incoming.captureState.value, ScannerCaptureState.initial);
      expect(h.calls, isEmpty);
    });

    test('a capture requested from frame retention supersedes the original handoff', () async {
      final b = h.controller();
      final c = h.controller();
      final copy = Completer<void>();
      late Future<void> lastCapture;
      var requested = false;
      final a = BarcodeScannerController(
        configuration: testConfiguration,
        retainPreview: () {
          if (requested) return Future.value();
          requested = true;
          lastCapture = c.capture();
          return copy.future;
        },
      );
      h.controllers.add(a);
      a.initialize();
      await a.capture();

      final handoff = b.capture();
      await RuntimeHarness.flush();
      expect(h.leases, isNot(contains(c.id)));
      copy.complete();
      await Future.wait([handoff, lastCapture]);

      expect(c.isCurrent, isTrue);
      expect(c.captureState.value, ScannerCaptureState.ready);
      expect(b.captureState.value, ScannerCaptureState.initial);
      expect(h.leases, isNot(contains(b.id)));
    });

    test('a release listener can select a third owner without leaving the second starting', () async {
      final a = h.controller();
      final b = h.controller();
      final c = h.controller();
      await a.capture();
      late Future<void> lastCapture;
      a.captureState.addListener(() {
        if (a.captureState.value == ScannerCaptureState.released) lastCapture = c.capture();
      });

      await b.capture();
      await lastCapture;
      expect(b.captureState.value, ScannerCaptureState.released);
      expect(c.captureState.value, ScannerCaptureState.ready);
      expect(h.leases, isNot(contains(b.id)));
    });

    test('rapid A B A starts only the latest desired owner', () async {
      final a = h.controller();
      final b = h.controller();
      await h.runtime.capture(a);
      h.calls.clear();
      await Future.wait([h.runtime.capture(b), h.runtime.capture(a)]);
      expect(h.runtime.isCurrent(a), isTrue);
      final captures = h.calls.where((c) => c.method == 'capture');
      expect(captures, hasLength(1));
      expect(captures.single.arguments, containsPair('captureId', h.leases[a.id]));
    });

    test('a late capture reply does not restore the previous owner', () async {
      final a = h.controller();
      final b = h.controller();
      final activation = Completer<void>();
      h.handler = (call) async {
        if (call.method == 'capture' && (call.arguments as Map)['viewId'] == a.id) await activation.future;
        return null;
      };
      final old = h.runtime.capture(a);
      await RuntimeHarness.flush();
      final oldId = h.leases[a.id];
      await h.runtime.capture(b);
      await old;
      expect(h.calls.where((c) => c.method == 'release').single.arguments, {'captureId': oldId});

      activation.complete();
      await RuntimeHarness.flush();

      expect(h.runtime.isCurrent(b), isTrue);
      expect(h.calls.where((c) => c.method == 'capture'), hasLength(2));
      expect(h.calls.where((c) => c.method == 'release'), hasLength(1));
    });

    test('A B A rejects the original A subscription and accepts the new one', () async {
      final results = <String?>[];
      final a = h.controller(scanning: true, onScan: (barcode) => results.add(barcode.rawValue));
      final b = h.controller(scanning: true);
      await h.runtime.capture(a);
      final oldLease = h.leases[a.id]!;
      final oldScan = h.scans[oldLease]!;
      await h.runtime.capture(b);
      await h.runtime.capture(a);
      await h.event(a.id, 'obsolete', captureId: oldLease, subscriptionId: oldScan);
      await h.event(a.id, 'current');
      expect(results, ['current']);
    });

    test('scan cancellation revokes delivery immediately while another control waits', () async {
      final results = <String?>[];
      final a = h.controller(scanning: true, onScan: (barcode) => results.add(barcode.rawValue));
      await h.runtime.capture(a);
      final oldScan = h.scans[h.leases[a.id]]!;
      final zoom = Completer<void>();
      h.handler = (call) async {
        if (call.method == 'updateCameraSettings') await zoom.future;
        return null;
      };
      await a.configure(zoomRatio: 2);
      await a.configure(scanEnabled: false);
      await h.event(a.id, 'stale');
      expect(results, isEmpty);
      await a.configure(scanEnabled: true, scanDelay: 0);
      zoom.complete();
      await RuntimeHarness.flush();
      await h.event(a.id, 'still stale', subscriptionId: oldScan);
      await h.event(a.id, 'fresh');
      expect(results, ['fresh']);
    });

    test('terminal disposal cleans all consumers and hardware after release fails', () async {
      final a = h.controller();
      final b = h.controller();
      await h.runtime.capture(a);
      await h.runtime.capture(b);
      h.handler = (call) async {
        if (call.method == 'release') {
          throw PlatformException(code: 'release');
        }
        return null;
      };
      await expectLater(h.runtime.dispose(), throwsA(isA<PlatformException>()));
      h.terminalFailureExpected = true;
      expect(h.calls.where((c) => c.method == 'release'), hasLength(2));
      expect(h.methods, contains('disposeScanner'));
      // The same terminal operation retains its failure; do not ask the fixture to await it twice.
      h.handler = null;
    });

    test('shutdown rejects capture while the previous owner is releasing the camera', () async {
      final outgoing = h.controller();
      final incoming = h.controller();
      await outgoing.capture();
      h.calls.clear();
      final release = Completer<void>();
      addTearDown(() {
        if (!release.isCompleted) release.complete();
      });
      h.handler = (call) async {
        if (call.method == 'release' && (call.arguments as Map)['captureId'] == h.leases[outgoing.id]) await release.future;
        return null;
      };

      final disposal = h.runtime.dispose();
      await incoming.capture();

      expect(h.methods, ['release']);
      expect(incoming.captureState.value, ScannerCaptureState.initial);

      release.complete();
      await disposal;
      expect(h.methods, ['release', 'unsubscribePreview', 'disposeScanner']);
    });
  });

  group('pause and resume', () {
    TestWidgetsFlutterBinding.ensureInitialized();
    late RuntimeHarness h;
    setUp(() => h = RuntimeHarness());
    tearDown(() => h.dispose());

    test('a later frame copy cannot finish an earlier handoff out of order', () async {
      final first = Completer<void>();
      final second = Completer<void>();
      final a = BarcodeScannerController(configuration: testConfiguration, retainPreview: () => first.future);
      final b = BarcodeScannerController(configuration: testConfiguration, retainPreview: () => second.future);
      h.controllers.addAll([a, b]);
      a.initialize();
      b.initialize();
      final c = h.controller();
      await a.capture();
      h.calls.clear();
      final captureB = b.capture();
      final captureC = c.capture();
      second.complete();
      await RuntimeHarness.flush();
      expect(h.methods, isNot(contains('capture')));
      first.complete();
      await Future.wait([captureB, captureC]);
      expect(h.calls.singleWhere((call) => call.method == 'capture').arguments, containsPair('viewId', c.id));
    });

    test('successive handoffs wait for the original paused frame copy', () async {
      final frame = Completer<void>();
      final a = BarcodeScannerController(configuration: testConfiguration, retainPreview: () => frame.future);
      h.controllers.add(a);
      a.initialize();
      final b = h.controller();
      final c = h.controller();
      await h.runtime.capture(a);
      await a.configure(cameraPaused: true);
      h.calls.clear();

      final captureB = h.runtime.capture(b);
      final captureC = h.runtime.capture(c);
      await RuntimeHarness.flush();
      expect(h.methods, isNot(contains('capture')));
      expect(h.methods, isNot(contains('pauseCameraMethod')));
      frame.complete();
      await Future.wait([captureB, captureC]);
      final activations = h.calls.where((call) => call.method == 'capture');
      expect(activations, hasLength(1));
      expect((activations.single.arguments as Map)['captureId'], h.leases[c.id]);
    });

    test('manual pause retains capture and resumes with a fresh scan endpoint', () async {
      final results = <Barcode>[];
      final a = h.controller(scanning: true, onScan: results.add);
      await h.runtime.capture(a);
      await a.configure(zoomRatio: 3);
      await RuntimeHarness.flush();
      final lease = h.leases[a.id];
      final oldSubscription = h.scans[lease];
      h.calls.clear();
      await a.configure(cameraPaused: true);
      await RuntimeHarness.flush();
      expect(h.runtime.isCurrent(a), isTrue);
      expect(h.methods, ['pauseCameraMethod', 'unsubscribePreview']);
      expect(h.methods, isNot(contains('release')));
      expect(h.methods, isNot(contains('disposeScanner')));
      await h.event(a.id, 'paused', subscriptionId: oldSubscription);
      expect(results, isEmpty);
      await h.resumeVisible(a);
      await RuntimeHarness.flush();
      expect(h.runtime.isCurrent(a), isTrue);
      expect(h.leases[a.id], isNot(lease));
      expect(h.scans[h.leases[a.id]], isNot(oldSubscription));
      expect(h.methods, ['pauseCameraMethod', 'unsubscribePreview', 'subscribePreview', 'capture']);
      expect(h.methods, isNot(contains('updateCameraSettings')));
      expect(a.configuration.zoomRatio, 3);
      await h.event(a.id, 'stale', subscriptionId: oldSubscription);
      await h.event(a.id, 'resumed');
      expect(results.map((barcode) => barcode.rawValue), ['resumed']);
    });

    test('a new paused scanner leaves the current capture untouched until resume', () async {
      final current = h.controller();
      final incoming = h.controller();
      await current.capture();
      h.calls.clear();

      await incoming.configure(cameraPaused: true);
      await incoming.capture();
      await incoming.configure(zoomRatio: 2);
      await incoming.capture();

      expect(current.isCurrent, isTrue);
      expect(incoming.isCurrent, isFalse);
      expect(h.calls, isEmpty);

      await h.resumeVisible(incoming);
      await RuntimeHarness.flush();

      expect(incoming.isCurrent, isTrue);
      final capture = h.calls.singleWhere((call) => call.method == 'capture');
      expect((capture.arguments as Map)['configuration'], containsPair('zoomRatio', 2.0));
    });

    test('inactive pause never stops the selected consumer', () async {
      final a = h.controller();
      final b = h.controller();
      await h.runtime.capture(b);
      h.calls.clear();
      await a.configure(cameraPaused: true);
      await a.configure(cameraPaused: false);
      await RuntimeHarness.flush();
      expect(h.calls, isEmpty);
      expect(h.runtime.isCurrent(b), isTrue);
    });

    test('new capture waits for the actual unfinished physical pause', () async {
      final a = h.controller();
      final b = h.controller();
      await h.runtime.capture(a);
      final pause = Completer<void>();
      h.handler = (call) async {
        if (call.method == 'pauseCameraMethod') await pause.future;
        return null;
      };
      final release = h.runtime.suspend(a);
      h.calls.clear();
      final capture = h.runtime.capture(b);
      await RuntimeHarness.flush();
      expect(h.methods, isNot(contains('capture')));
      pause.complete();
      await Future.wait([release, capture]);
      expect(h.runtime.isCurrent(b), isTrue);
    });

    for (final fails in [false, true]) {
      test('release cancels startup and ignores its late reply (failure=$fails)', () async {
        final start = Completer<void>();
        h.handler = (call) async {
          if (call.method == 'capture') await start.future;
          return null;
        };
        final a = h.controller();
        final capture = h.runtime.capture(a);
        await RuntimeHarness.flush();
        await h.runtime.release(a);
        await capture;
        await RuntimeHarness.flush();
        if (fails) {
          start.completeError(PlatformException(code: 'obsolete'));
        } else {
          start.complete();
        }
        await RuntimeHarness.flush();
        expect(h.runtime.isCurrent(a), isFalse);
        expect(h.errors, isEmpty);
      });
    }

    test('manual pause defers controls until a single capture on resume', () async {
      final a = h.controller(scanning: true);
      await h.runtime.capture(a);
      await a.configure(cameraPaused: true);
      await RuntimeHarness.flush();
      h.calls.clear();
      await a.configure(zoomRatio: 3, torchEnabled: true, cropRect: const CropRect(scaleWidth: .5), scanDelay: 200);
      await RuntimeHarness.flush();
      expect(h.calls, isEmpty);
      await h.resumeVisible(a);
      await RuntimeHarness.flush();
      expect(h.methods, ['subscribePreview', 'capture']);
      final settings = h.calls.last.arguments['configuration'];
      expect(settings, containsPair('zoomRatio', 3.0));
      expect(settings, containsPair('torchEnabled', true));
      expect(settings, containsPair('cropRect', const CropRect(scaleWidth: .5).toJson()));
      expect(h.calls.last.arguments, containsPair('delay', 200));
    });

    for (final scanning in [false, true]) {
      test('pause during a pending control retains the latest scanning intent ($scanning)', () async {
        final results = <Barcode>[];
        final a = h.controller(scanning: true, onScan: results.add);
        await h.runtime.capture(a);
        final subscription = h.scans[h.leases[a.id]];
        final zoom = Completer<void>();
        addTearDown(() {
          if (!zoom.isCompleted) zoom.complete();
        });
        h.handler = (call) async {
          if (call.method == 'updateCameraSettings') await zoom.future;
          return null;
        };
        h.calls.clear();
        await a.configure(zoomRatio: 3);
        await RuntimeHarness.flush();
        expect(h.methods, ['updateCameraSettings']);
        await a.configure(cameraPaused: true, scanEnabled: !scanning);
        await a.configure(scanEnabled: scanning, scanDelay: 250, torchEnabled: true);
        await h.event(a.id, 'paused', subscriptionId: subscription);
        expect(results, isEmpty);
        zoom.complete();
        await RuntimeHarness.flush();
        expect(h.methods, ['updateCameraSettings', 'pauseCameraMethod', 'unsubscribePreview']);
        h.calls.clear();
        await h.resumeVisible(a);
        await RuntimeHarness.flush();
        expect(h.methods, ['subscribePreview', 'capture']);
        expect(h.calls.last.arguments['subscriptionId'], scanning ? isNotNull : isNull);
        expect(h.calls.last.arguments['configuration'], containsPair('torchEnabled', true));
        if (scanning) {
          expect(h.calls.last.arguments, containsPair('delay', 250));
          await h.event(a.id, 'old', subscriptionId: subscription);
          expect(results, isEmpty);
          await h.event(a.id, 'new');
          expect(results.single.rawValue, 'new');
        }
      });
    }

    for (final resumeBeforeCopy in [false, true]) {
      test('paused controls await the saved frame and reread intent (resume=$resumeBeforeCopy)', () async {
        final frame = Completer<void>();
        addTearDown(() {
          if (!frame.isCompleted) frame.complete();
        });
        final a = BarcodeScannerController(configuration: testConfiguration, retainPreview: () => frame.future);
        h.controllers.add(a);
        a.initialize();
        await h.runtime.capture(a);
        h.calls.clear();

        await a.configure(cameraPaused: true, zoomRatio: 2, torchEnabled: true);
        await RuntimeHarness.flush();
        expect(h.calls, isEmpty);
        await a.configure(cameraPaused: !resumeBeforeCopy, zoomRatio: 3, torchEnabled: false);
        frame.complete();
        await RuntimeHarness.flush();
        if (resumeBeforeCopy) {
          expect(h.methods, ['updateCameraSettings']);
          expect(h.calls.single.arguments, containsPair('zoomRatio', 3.0));
        } else {
          expect(h.methods, ['pauseCameraMethod', 'unsubscribePreview']);
          await h.resumeVisible(a);
          await RuntimeHarness.flush();
          expect(h.calls.last.arguments['configuration'], containsPair('zoomRatio', 3.0));
        }
      });
    }

    test('resume during a pending camera stop waits and restarts recognition', () async {
      final a = h.controller(scanning: true);
      await h.runtime.capture(a);
      final lease = h.leases[a.id];
      final oldSubscription = h.scans[lease];
      final cancellation = Completer<void>();
      h.handler = (call) async {
        if (call.method == 'pauseCameraMethod') await cancellation.future;
        return null;
      };
      h.calls.clear();
      await a.configure(cameraPaused: true);
      await RuntimeHarness.flush();
      expect(h.methods, ['pauseCameraMethod']);
      await h.resumeVisible(a);
      await RuntimeHarness.flush();
      expect(h.methods, ['pauseCameraMethod']);
      cancellation.complete();
      await RuntimeHarness.flush();
      expect(h.runtime.isCurrent(a), isTrue);
      expect(h.leases[a.id], isNot(lease));
      expect(h.methods.last, 'capture');
      expect(h.scans[h.leases[a.id]], isNot(oldSubscription));
    });

    test('manual pause during startup stops the camera when activation finishes', () async {
      final start = Completer<void>();
      h.handler = (call) async {
        if (call.method == 'capture') await start.future;
        return null;
      };
      final a = h.controller(scanning: true);
      final capture = h.runtime.capture(a);
      await RuntimeHarness.flush();
      final lease = h.leases[a.id];
      await a.configure(cameraPaused: true);
      start.complete();
      await capture;
      await RuntimeHarness.flush();
      expect(h.runtime.isCurrent(a), isTrue);
      expect(a.configuration.cameraPaused, isTrue);
      expect(h.methods, contains('pauseCameraMethod'));
      expect(h.methods, isNot(contains('release')));
      expect(h.methods, isNot(contains('startScan')));
      h.calls.clear();
      await h.resumeVisible(a);
      await RuntimeHarness.flush();
      expect(h.leases[a.id], isNot(lease));
      expect(h.methods, ['subscribePreview', 'capture']);
    });

    test('paused owner hands off capture without a second physical stop', () async {
      final valuesA = <Barcode>[];
      final valuesB = <Barcode>[];
      final a = h.controller(scanning: true, onScan: valuesA.add);
      final b = h.controller(scanning: true, onScan: valuesB.add);
      await h.runtime.capture(a);
      final leaseA = h.leases[a.id];
      final scanA = h.scans[leaseA];
      h.calls.clear();
      await a.configure(cameraPaused: true);
      await RuntimeHarness.flush();
      await h.runtime.capture(b);
      expect(h.runtime.isCurrent(a), isFalse);
      expect(h.runtime.isCurrent(b), isTrue);
      expect(h.methods.where((method) => method == 'pauseCameraMethod'), hasLength(1));
      expect(h.calls.singleWhere((call) => call.method == 'release').arguments, containsPair('captureId', leaseA));
      await h.event(a.id, 'stale A', captureId: leaseA, subscriptionId: scanA);
      await h.event(b.id, 'active B');
      expect(valuesA, isEmpty);
      expect(valuesB.single.rawValue, 'active B');
    });

    test('failure to stop is reported and does not prevent a later explicit retry', () async {
      final a = h.controller();
      await h.runtime.capture(a);
      h.handler = (call) async {
        if (call.method == 'pauseCameraMethod') {
          throw PlatformException(code: 'pause');
        }
        return null;
      };
      await expectLater(h.runtime.suspend(a), throwsA(isA<PlatformException>()));
      expect(h.runtime.isCurrent(a), isFalse);
      h.handler = null;
      await h.runtime.capture(a);
      expect(h.runtime.isCurrent(a), isTrue);
    });
  });

  group('resource lifetime', () {
    TestWidgetsFlutterBinding.ensureInitialized();
    const channel = MethodChannel('mlkit_channel');
    final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    late ScannerRuntime runtime;
    late List<MethodCall> calls;
    Future<Object?> Function(MethodCall)? handler;

    setUp(() {
      calls = [];
      handler = null;
      runtime = ScannerRuntime(MlKitChannel());
      ScannerRuntime.instance = runtime;
      messenger.setMockMethodCallHandler(channel, (call) async {
        calls.add(call);
        if (handler != null) return handler!(call);
        switch (call.method) {
          case 'subscribePreview':
            return {'description': null};
          default:
            return null;
        }
      });
    });
    tearDown(() async {
      messenger.setMockMethodCallHandler(channel, null);
    });

    testWidgets('released capture expires even with registered hidden widgets', (tester) async {
      final controller = BarcodeScannerController(configuration: testConfiguration);
      controller.initialize();
      final capture = runtime.capture(controller);
      await tester.pump();
      await capture;
      await runtime.release(controller);
      expect(calls.where((c) => c.method == 'pauseCameraMethod'), isEmpty);
      await tester.pump(const Duration(milliseconds: 299));
      expect(calls.where((c) => c.method == 'disposeScanner'), isEmpty);
      await tester.pump(const Duration(milliseconds: 1));
      await tester.pump();
      expect(calls.where((c) => c.method == 'disposeScanner'), hasLength(1));
      final resumed = runtime.capture(controller);
      await tester.pump();
      await resumed;
      expect(calls.where((c) => c.method == 'subscribePreview'), hasLength(2));
      expect(runtime.isCurrent(controller), isTrue);
      controller.dispose();
      await runtime.dispose();
    });

    testWidgets('only release starts the shutdown delay after a long manual pause', (tester) async {
      final original = MLKitUtils.cameraShutdownDelay;
      addTearDown(() => MLKitUtils.cameraShutdownDelay = original);
      MLKitUtils.cameraShutdownDelay = const Duration(milliseconds: 500);
      final controller = BarcodeScannerController(configuration: testConfiguration);
      controller.initialize();
      final capture = runtime.capture(controller);
      await tester.pump();
      await capture;
      await controller.configure(cameraPaused: true);
      await tester.pump(const Duration(milliseconds: 400));
      await controller.configure(zoomRatio: 3);
      await tester.pump(const Duration(milliseconds: 99));
      expect(calls.where((c) => c.method == 'disposeScanner'), isEmpty);
      await controller.configure(zoomRatio: 4);
      await tester.pump(const Duration(minutes: 5));
      expect(runtime.isCurrent(controller), isTrue);
      expect(calls.where((c) => c.method == 'pauseCameraMethod'), hasLength(1));
      expect(calls.where((c) => c.method == 'updateCameraSettings'), isEmpty);
      expect(calls.where((c) => c.method == 'capture'), hasLength(1));
      await controller.release();
      await tester.pump(const Duration(milliseconds: 499));
      expect(calls.where((c) => c.method == 'disposeScanner'), isEmpty);
      await tester.pump(const Duration(milliseconds: 1));
      expect(calls.where((c) => c.method == 'disposeScanner'), hasLength(1));
      controller.dispose();
      await runtime.dispose();
    });

    testWidgets('repeated pauses retain resources even with a zero shutdown delay', (tester) async {
      final original = MLKitUtils.cameraShutdownDelay;
      addTearDown(() => MLKitUtils.cameraShutdownDelay = original);
      MLKitUtils.cameraShutdownDelay = Duration.zero;
      final controller = BarcodeScannerController(configuration: testConfiguration);
      controller.initialize();
      final capture = runtime.capture(controller);
      await tester.pump();
      await capture;
      await controller.configure(cameraPaused: true);
      await tester.pump(const Duration(milliseconds: 299));
      await controller.configure(cameraPaused: false);
      await tester.pump(const Duration(seconds: 1));
      expect(calls.where((c) => c.method == 'disposeScanner'), isEmpty);
      expect(calls.where((c) => c.method == 'capture'), hasLength(2));
      await controller.configure(cameraPaused: true);
      await tester.pump(const Duration(milliseconds: 300));
      await tester.pump();
      expect(calls.where((c) => c.method == 'pauseCameraMethod'), hasLength(2));
      expect(calls.where((c) => c.method == 'disposeScanner'), isEmpty);
      controller.dispose();
      await runtime.dispose();
    });

    testWidgets('a new owner reuses resources from a paused scanner', (tester) async {
      final a = BarcodeScannerController(configuration: testConfiguration);
      final b = BarcodeScannerController(configuration: testConfiguration);
      a.initialize();
      b.initialize();
      final first = runtime.capture(a);
      await tester.pump();
      await first;
      await a.configure(cameraPaused: true);
      await tester.pump(const Duration(milliseconds: 299));
      final second = runtime.capture(b);
      await tester.pump();
      await second;
      await tester.pump(const Duration(seconds: 1));
      expect(calls.where((c) => c.method == 'disposeScanner'), isEmpty);
      expect(runtime.isCurrent(b), isTrue);
      a.dispose();
      b.dispose();
      await runtime.dispose();
    });

    testWidgets('manual pause preserves resources while initial activation is pending', (tester) async {
      final activation = Completer<void>();
      handler = (call) async {
        switch (call.method) {
          case 'subscribePreview':
            return {'description': null};
          case 'capture':
            await activation.future;
        }
        return null;
      };
      final controller = BarcodeScannerController(configuration: testConfiguration);
      controller.initialize();
      final capture = runtime.capture(controller);
      await tester.pump();
      await controller.configure(cameraPaused: true);
      await tester.pump(const Duration(milliseconds: 300));
      await tester.pump();
      expect(calls.where((c) => c.method == 'disposeScanner'), isEmpty);
      expect(runtime.isCurrent(controller), isTrue);
      activation.complete();
      await tester.pump();
      await capture;
      expect(controller.captureState.value, ScannerCaptureState.idle);
      expect(calls.where((c) => c.method == 'pauseCameraMethod'), hasLength(1));
      expect(calls.where((c) => c.method == 'startScan'), isEmpty);
      controller.dispose();
      await runtime.dispose();
    });

    testWidgets('resuming then pausing during disposal does not restart a cold camera', (tester) async {
      final controller = BarcodeScannerController(configuration: testConfiguration);
      controller.initialize();
      final first = runtime.capture(controller);
      await tester.pump();
      await first;
      final disposal = Completer<void>();
      handler = (call) async {
        if (call.method == 'disposeScanner') await disposal.future;
        if (call.method == 'subscribePreview') return {'description': null};
        return null;
      };
      await controller.release();
      await tester.pump(const Duration(milliseconds: 300));
      await tester.pump();
      final resumed = runtime.capture(controller);
      await tester.pump();
      await controller.configure(cameraPaused: true);
      disposal.complete();
      await tester.pump();
      await resumed;
      await tester.pump(const Duration(seconds: 1));
      expect(calls.where((c) => c.method == 'capture'), hasLength(1));
      expect(controller.captureState.value, ScannerCaptureState.released);
      await controller.configure(cameraPaused: false);
      final next = runtime.capture(controller);
      await tester.pump();
      await next;
      expect(calls.where((c) => c.method == 'capture'), hasLength(2));
      expect(runtime.isCurrent(controller), isTrue);
      controller.dispose();
      await runtime.dispose();
    });

    testWidgets('removing the active widget starts the disposal timer', (tester) async {
      final controller = BarcodeScannerController(configuration: testConfiguration);
      controller.initialize();
      final capture = runtime.capture(controller);
      await tester.pump();
      await capture;
      await runtime.unregister(controller);
      await tester.pump(const Duration(milliseconds: 299));
      expect(calls.where((c) => c.method == 'disposeScanner'), isEmpty);
      await tester.pump(const Duration(milliseconds: 1));
      await tester.pump();
      expect(calls.where((c) => c.method == 'disposeScanner'), hasLength(1), reason: calls.map((c) => c.method).join(', '));
      controller.dispose();
      await runtime.dispose();
    });

    testWidgets('shutdown uses the configured delay when the timer is scheduled', (tester) async {
      final original = MLKitUtils.cameraShutdownDelay;
      addTearDown(() => MLKitUtils.cameraShutdownDelay = original);
      MLKitUtils.cameraShutdownDelay = const Duration(seconds: 1);
      final controller = BarcodeScannerController(configuration: testConfiguration);
      controller.initialize();
      final capture = runtime.capture(controller);
      await tester.pump();
      await capture;
      await runtime.unregister(controller);

      MLKitUtils.cameraShutdownDelay = Duration.zero;
      await tester.pump(const Duration(milliseconds: 999));
      expect(calls.where((c) => c.method == 'disposeScanner'), isEmpty);
      await tester.pump(const Duration(milliseconds: 1));
      await tester.pump();
      expect(calls.where((c) => c.method == 'disposeScanner'), hasLength(1));
      controller.dispose();
      await runtime.dispose();
    });

    testWidgets('zero shutdown delay disposes resources without a grace period', (tester) async {
      final original = MLKitUtils.cameraShutdownDelay;
      addTearDown(() => MLKitUtils.cameraShutdownDelay = original);
      MLKitUtils.cameraShutdownDelay = Duration.zero;
      final controller = BarcodeScannerController(configuration: testConfiguration);
      controller.initialize();
      final capture = runtime.capture(controller);
      await tester.pump();
      await capture;
      await runtime.unregister(controller);

      await tester.pump(Duration.zero);
      expect(calls.where((c) => c.method == 'disposeScanner'), hasLength(1));
      controller.dispose();
      await runtime.dispose();
    });

    testWidgets('registration without capture does not extend the grace period', (tester) async {
      final a = BarcodeScannerController(configuration: testConfiguration);
      final b = BarcodeScannerController(configuration: testConfiguration);
      a.initialize();
      final capture = runtime.capture(a);
      await tester.pump();
      await capture;
      await runtime.unregister(a);
      await tester.pump(const Duration(milliseconds: 299));
      b.initialize();
      await tester.pump(const Duration(seconds: 1));
      expect(calls.where((c) => c.method == 'disposeScanner'), hasLength(1));
      a.dispose();
      b.dispose();
      await runtime.dispose();
    });

    testWidgets('new active capture cancels expiry and its release starts a fresh deadline', (tester) async {
      final a = BarcodeScannerController(configuration: testConfiguration);
      final b = BarcodeScannerController(configuration: testConfiguration);
      a.initialize();
      b.initialize();
      final first = runtime.capture(a);
      await tester.pump();
      await first;
      await runtime.release(a);
      await tester.pump(const Duration(milliseconds: 299));
      final second = runtime.capture(b);
      await tester.pump();
      await second;
      await tester.pump(const Duration(seconds: 1));
      expect(calls.where((c) => c.method == 'disposeScanner'), isEmpty);
      expect(calls.where((c) => c.method == 'subscribePreview'), hasLength(1));
      await runtime.release(b);
      await tester.pump(const Duration(milliseconds: 299));
      expect(calls.where((c) => c.method == 'disposeScanner'), isEmpty);
      await tester.pump(const Duration(milliseconds: 1));
      await tester.pump();
      expect(calls.where((c) => c.method == 'disposeScanner'), hasLength(1));
      a.dispose();
      b.dispose();
      await runtime.dispose();
    });

    testWidgets('capture during snapshot disposal waits and cannot revive the old preview', (tester) async {
      final retention = Completer<void>();
      final a = BarcodeScannerController(configuration: testConfiguration, retainPreview: () => retention.future);
      final b = BarcodeScannerController(configuration: testConfiguration);
      a.initialize();
      b.initialize();
      final first = runtime.capture(a);
      await tester.pump();
      await first;
      await runtime.release(a);
      await tester.pump(const Duration(milliseconds: 300));
      final second = runtime.capture(b);
      await tester.pump();
      await messenger.handlePlatformMessage(
        'mlkit_channel',
        const StandardMethodCodec().encodeMethodCall(
          MethodCall('onPreviewState', {
            'subscriptionId': calls.lastWhere((call) => call.method == 'subscribePreview').arguments['subscriptionId'],
            'description': {'textureId': 42, 'width': 100, 'height': 100, 'rotationDegrees': 0, 'mirrored': false, 'state': 'streaming'},
          }),
        ),
        (_) {},
      );
      await tester.pump();
      expect(runtime.preview.value, isNull);
      expect(calls.where((c) => c.method == 'disposeScanner'), isEmpty);
      expect(calls.where((c) => c.method == 'capture'), hasLength(1));
      retention.complete();
      await tester.pump();
      await second;
      expect(calls.where((c) => c.method == 'disposeScanner'), hasLength(1));
      expect(calls.where((c) => c.method == 'subscribePreview'), hasLength(2));
      expect(runtime.isCurrent(b), isTrue);
      a.dispose();
      b.dispose();
      await runtime.dispose();
    });

    testWidgets('capture handoff does not pause hardware', (tester) async {
      final a = BarcodeScannerController(configuration: testConfiguration);
      final b = BarcodeScannerController(configuration: testConfiguration);
      a.initialize();
      b.initialize();
      a.updateGeometry(const Size(400, 400));
      b.updateGeometry(const Size(400, 800));
      final first = runtime.capture(a);
      await tester.pump();
      await first;
      final second = runtime.capture(b);
      await tester.pump();
      await second;
      expect(calls.where((c) => c.method == 'pauseCameraMethod'), isEmpty);
      expect(runtime.isCurrent(b), isTrue);
      a.dispose();
      b.dispose();
      await runtime.dispose();
    });

    testWidgets('local registration can proceed during release while capture waits', (tester) async {
      final a = BarcodeScannerController(configuration: testConfiguration);
      a.initialize();
      final capture = runtime.capture(a);
      await tester.pump();
      await capture;
      await runtime.unregister(a);
      final disposal = Completer<void>();
      handler = (call) async {
        if (call.method == 'disposeScanner') await disposal.future;
        if (call.method == 'subscribePreview') {
          return {'description': null};
        }
        return null;
      };
      await tester.pump(const Duration(milliseconds: 300));
      calls.clear();
      final b = BarcodeScannerController(configuration: testConfiguration);
      b.initialize();
      final replacement = runtime.capture(b);
      await tester.pump();
      expect(calls, isEmpty);
      disposal.complete();
      await tester.pump();
      await replacement;
      expect(calls.where((c) => c.method == 'capture'), hasLength(1));
      a.dispose();
      b.dispose();
      await runtime.dispose();
    });

    testWidgets('registration from preview withdrawal waits for the published disposal barrier', (tester) async {
      final a = BarcodeScannerController(configuration: testConfiguration);
      final b = BarcodeScannerController(configuration: testConfiguration);
      a.initialize();
      final capture = runtime.capture(a);
      await tester.pump();
      await capture;
      await messenger.handlePlatformMessage(
        'mlkit_channel',
        const StandardMethodCodec().encodeMethodCall(
          MethodCall('onPreviewState', {
            'subscriptionId': calls.lastWhere((call) => call.method == 'subscribePreview').arguments['subscriptionId'],
            'description': {'textureId': 42, 'width': 100, 'height': 100, 'rotationDegrees': 0, 'mirrored': false, 'state': 'streaming'},
          }),
        ),
        (_) {},
      );
      await tester.pump();
      await runtime.unregister(a);
      final disposal = Completer<void>();
      handler = (call) async {
        if (call.method == 'disposeScanner') await disposal.future;
        if (call.method == 'subscribePreview') return {'description': null};
        return null;
      };
      void registerReplacement() {
        if (runtime.preview.value == null) {
          b.initialize();
          unawaited(runtime.capture(b));
        }
      }

      runtime.preview.addListener(registerReplacement);
      calls.clear();
      await tester.pump(const Duration(milliseconds: 300));
      expect(calls.where((call) => call.method == 'disposeScanner'), hasLength(1));
      expect(calls.where((call) => call.method == 'subscribePreview' || call.method == 'capture'), isEmpty);
      disposal.complete();
      await tester.pump();
      expect(calls.where((call) => call.method == 'subscribePreview'), hasLength(1));
      expect(calls.where((call) => call.method == 'capture'), hasLength(1));
      runtime.preview.removeListener(registerReplacement);
      a.dispose();
      b.dispose();
      await runtime.dispose();
    });
  });

  group('preview handoff and subscriptions', () {
    late RuntimeHarness h;
    setUp(() => h = RuntimeHarness());
    tearDown(() => h.dispose());
    Map<String, Object> description(int id) => {
      'textureId': id,
      'width': 1280,
      'height': 720,
      'rotationDegrees': 90,
      'mirrored': false,
      'state': 'streaming',
    };

    test('shared preview remains available while the next owner is starting', () async {
      final a = h.controller();
      final b = h.controller();
      await h.runtime.capture(a);
      await h.send(MethodCall('onPreviewState', {'subscriptionId': h.previewId, 'description': description(42)}));
      final pending = Completer<void>();
      h.handler = (call) async {
        if (call.method == 'capture') await pending.future;
        return null;
      };
      final capture = h.runtime.capture(b);
      await RuntimeHarness.flush();
      expect(h.runtime.preview.value?.textureId, 42);
      pending.complete();
      await capture;
      expect(h.runtime.preview.value?.textureId, 42);
    });

    test('events from an obsolete preview subscription cannot replace current output', () async {
      final controller = h.controller();
      unawaited(h.runtime.capture(controller));
      await RuntimeHarness.flush();
      await h.send(MethodCall('onPreviewState', {'subscriptionId': h.previewId, 'description': description(42)}));
      await h.send(const MethodCall('onPreviewState', {'subscriptionId': 'obsolete', 'description': null}));
      expect(h.runtime.preview.value?.textureId, 42);
    });

    test('closing during preview registration cannot replace the next stream with an old snapshot', () async {
      final first = Completer<Object?>();
      h.handler = (call) async => call.method == 'subscribePreview' ? first.future : null;
      final a = h.controller();
      final starting = a.capture();
      await RuntimeHarness.flush();
      final old = h.previewId;
      await h.runtime.dispose();
      await starting;

      h.handler = null;
      final runtime = ScannerRuntime(MlKitChannel());
      addTearDown(runtime.dispose);
      final b = BarcodeScannerController(configuration: testConfiguration);
      addTearDown(b.dispose);
      b.initialize(runtime: runtime);
      await b.capture();
      await h.send(MethodCall('onPreviewState', {'subscriptionId': h.previewId, 'description': description(8)}));
      first.complete({'description': description(3)});
      await h.send(MethodCall('onPreviewState', {'subscriptionId': old, 'description': null}));
      await RuntimeHarness.flush();

      expect(h.previewId, isNot(old));
      expect(runtime.preview.value?.textureId, 8);
      expect(h.methods.where((method) => method == 'unsubscribePreview'), hasLength(1));
    });

    test('preview event arriving before subscribe reply wins over initial snapshot', () async {
      final reply = Completer<Object?>();
      h.handler = (call) async {
        if (call.method == 'subscribePreview') return reply.future;
        return null;
      };
      final controller = h.controller();
      unawaited(h.runtime.capture(controller));
      await RuntimeHarness.flush();
      await h.send(MethodCall('onPreviewState', {'subscriptionId': h.previewId, 'description': description(7)}));
      reply.complete({'description': null});
      await RuntimeHarness.flush();
      expect(h.runtime.preview.value?.textureId, 7);
    });
  });

  group('capture cancellation during startup', () {
    late RuntimeHarness h;
    setUp(() => h = RuntimeHarness());
    tearDown(() => h.dispose());

    test('a failed camera recovery releases only its own capture and reports the error once', () async {
      final controller = h.controller();
      await controller.capture();
      final failure = MethodCall('onCaptureError', {
        'viewId': controller.id,
        'captureId': h.leases[controller.id],
        'error': {'code': '9', 'message': 'restore failed', 'stacktrace': 'camera stack'},
      });

      await h.send(failure);
      await RuntimeHarness.flush();

      expect(controller.captureState.value, ScannerCaptureState.released);
      final error = h.takeError().exception as CameraException;
      expect(error.message, 'restore failed');
      expect(error.stacktrace, 'camera stack');
      await controller.capture();
      await h.send(failure);
      await RuntimeHarness.flush();
      expect(controller.captureState.value, ScannerCaptureState.ready);
      expect(h.methods.where((method) => method == 'release'), hasLength(1));
    });

    for (final releaseFails in [false, true]) {
      test('a retry on the same controller suppresses the failure of a capture still releasing (releaseFails=$releaseFails)', () async {
        final controller = h.controller();
        final releasing = Completer<void>();
        final released = Completer<void>();
        h.handler = (call) async {
          if (call.method == 'capture' && !releasing.isCompleted) throw PlatformException(code: '2');
          if (call.method == 'release' && !releasing.isCompleted) {
            releasing.complete();
            await released.future;
            if (releaseFails) throw PlatformException(code: '8');
          }
          return null;
        };

        final first = controller.capture();
        await releasing.future;
        await controller.configure(zoomRatio: 2);
        await controller.capture();
        expect(controller.captureState.value, ScannerCaptureState.ready);
        released.complete();
        await first;

        expect(h.errors, isEmpty);
        expect(controller.isCurrent, isTrue);
      });
    }

    for (final replace in [false, true]) {
      test('late startup settings cannot restore a revoked capture (replace=$replace)', () async {
        final first = h.controller();
        final second = h.controller();
        final started = Completer<void>();
        final settings = Completer<void>();
        h.handler = (call) async {
          if (call.method == 'capture' && (call.arguments as Map)['captureId'] == h.leases[first.id]) {
            await started.future;
          }
          if (call.method == 'updateCameraSettings') await settings.future;
          return null;
        };
        final capture = h.runtime.capture(first);
        await RuntimeHarness.flush();
        await first.configure(zoomRatio: 4);
        started.complete();
        await RuntimeHarness.flush();
        expect(h.methods, contains('updateCameraSettings'));

        if (replace) {
          await h.runtime.capture(second);
        } else {
          await h.runtime.release(first);
        }
        await capture;
        settings.completeError(PlatformException(code: 'obsolete-settings'));
        await RuntimeHarness.flush();

        expect(first.captureState.value == ScannerCaptureState.ready, isFalse);
        expect(h.runtime.isCurrent(first), isFalse);
        expect(h.runtime.isCurrent(second), replace);
        expect(second.captureState.value == ScannerCaptureState.ready, replace);
        expect(h.errors, isEmpty);
      });
    }

    for (final cancelWaiting in [false, true]) {
      for (final stopFails in [false, true]) {
        test('latest capture waits for physical release (cancel waiting=$cancelWaiting, stop fails=$stopFails)', () async {
          final first = h.controller();
          final waiting = h.controller();
          final latest = h.controller();
          await h.runtime.capture(first);
          final stopped = Completer<void>();
          h.handler = (call) async {
            if (call.method == 'pauseCameraMethod') await stopped.future;
            return null;
          };
          final release = h.runtime.suspend(first);
          final releaseResult = expectLater(release, stopFails ? throwsA(isA<PlatformException>()) : completes);
          final skipped = h.runtime.capture(waiting);
          await RuntimeHarness.flush();
          final canceled = cancelWaiting ? h.runtime.suspend(waiting) : Future<void>.value();
          final capture = h.runtime.capture(latest);
          await latest.configure(zoomRatio: 4);
          await RuntimeHarness.flush();
          final beforeStop = h.calls.where((call) => call.method == 'capture').toList();
          final selectedWhileStopping = h.runtime.isCurrent(latest);

          if (stopFails) {
            stopped.completeError(PlatformException(code: 'stop-failed'));
          } else {
            stopped.complete();
          }
          await Future.wait([releaseResult, skipped, canceled, capture]);

          expect(beforeStop, hasLength(1), reason: 'The replacement must not activate before the old hardware pause completes.');
          expect(selectedWhileStopping, isTrue);
          expect(h.leases, isNot(contains(waiting.id)));
          final activations = h.calls.where((call) => call.method == 'capture').toList();
          expect(activations, hasLength(2));
          expect(activations.last.arguments, containsPair('captureId', h.leases[latest.id]));
          expect((activations.last.arguments as Map)['configuration'], containsPair('zoomRatio', 4.0));
          expect(waiting.captureState.value == ScannerCaptureState.ready, isFalse);
          expect(latest.captureState.value == ScannerCaptureState.ready, isTrue);
          expect(h.errors, isEmpty);
        });
      }
    }
  });
});
