import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mlkit_scanner/mlkit_scanner.dart';
import 'package:mlkit_scanner/platform/ml_kit_channel.dart';
import 'package:mlkit_scanner/platform/scanner_configuration.dart';

import '../support/runtime_harness.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  group('$MlKitChannel', () {
    late RuntimeHarness h;
    setUp(() => h = RuntimeHarness());
    tearDown(() => h.dispose());

    group('camera failures', () {
      test('exposes the native message and stack trace directly on the Dart exception', () async {
        h.handler =
            (call) async =>
                throw PlatformException(
                  code: '9',
                  message: 'Failed to set camera zoom ratio to 2.0: Camera closed',
                  details: const {'stacktrace': 'native trace'},
                );

        await expectLater(
          MlKitChannel().updateCameraSettings(captureId: 'capture', zoomRatio: 2),
          throwsA(
            isA<CameraException>()
                .having((error) => error.message, 'message', 'Failed to set camera zoom ratio to 2.0: Camera closed')
                .having((error) => error.details, 'details', isNull)
                .having((error) => error.stacktrace, 'native stack', 'native trace'),
          ),
        );
      });

      test('decodes other known native error categories', () async {
        h.handler = (call) async => throw PlatformException(code: '4', message: 'Device has no flash');

        await expectLater(
          MlKitChannel().updateCameraSettings(captureId: 'capture', torchEnabled: true),
          throwsA(
            isA<FlashUnavailableException>()
                .having((error) => error.code, 'code', '4')
                .having((error) => error is CameraException, 'camera error', false),
          ),
        );
      });
    });

    final channel = MlKitChannel();
    final commands = <String, Future<void> Function()>{
      'stopCamera': () => channel.stopCamera(captureId: 'capture'),
      'capture':
          () => channel.capture(
            viewId: 42,
            configuration: const ScannerConfiguration(),
            captureId: 'capture',
            geometry: const Size(100, 100),
          ),
      'updateCameraSettings': () => channel.updateCameraSettings(captureId: 'capture', torchEnabled: true),
      'setScanDelay': () => channel.setScanDelay(0, captureId: 'capture'),
      'startScan': () => channel.startScan(0, captureId: 'capture', subscriptionId: 'scan'),
      'cancelScan': () => channel.cancelScan(captureId: 'capture'),
      'release': () => channel.release('capture'),
      'disposeScanner': channel.disposeScanner,
      'subscribePreview': channel.subscribePreview,
      'unsubscribePreview': () => channel.unsubscribePreview('preview'),
      'updatePreviewGeometry': () => channel.updatePreviewGeometry('capture', const Size(100, 100)),
      'focus': () => channel.focus('capture', true),
      'getIosAvailableCameras': channel.getIosAvailableCameras,
    };

    for (final command in commands.entries) {
      test('${command.key} exposes typed permission failures', () async {
        if (command.key == 'unsubscribePreview') await channel.subscribePreview(subscriptionId: 'preview');
        h.handler = (_) async => throw PlatformException(code: '2', message: 'Permission denied');

        await expectLater(
          command.value(),
          throwsA(isA<CameraPermissionException>().having((error) => error.message, 'message', 'Permission denied')),
        );
      });

      test('${command.key} exposes unknown failures without losing their code', () async {
        if (command.key == 'unsubscribePreview') await channel.subscribePreview(subscriptionId: 'preview');
        h.handler = (_) async => throw PlatformException(code: 'new-code', message: 'Unexpected failure');

        await expectLater(command.value(), throwsA(isA<UnknownScannerException>().having((error) => error.code, 'code', 'new-code')));
      });
    }

    test('channel streams expose all view-tagged events before any capture', () async {
      final scanViews = <int>[];
      final torchViews = <int>[];
      expect(identical(MlKitChannel(), MlKitChannel()), isTrue);
      addTearDown(MlKitChannel().scanResults.listen((e) => scanViews.add(e.viewId)).cancel);
      addTearDown(MlKitChannel().torchToggleStream.listen((e) => torchViews.add(e.viewId)).cancel);
      await h.event(1, 'first');
      await h.event(2, 'second');
      expect(scanViews, [1, 2]);
      expect(torchViews, [1, 2]);
    });

    group('preview decoding', () {
      Map<String, Object> description(int id) => {
        'textureId': id,
        'width': 1280,
        'height': 720,
        'rotationDegrees': 90,
        'mirrored': false,
        'state': 'streaming',
      };

      test('one native update reaches independent listeners until each unsubscribes', () async {
        final events = <String>[];
        addTearDown(channel.previewEvents.listen((event) => events.add(event.subscriptionId)).cancel);
        final a = await channel.subscribePreview();
        final b = await channel.subscribePreview();
        final source = h.previewId;
        final update = MethodCall('onPreviewState', {'subscriptionId': source, 'description': description(1)});

        await h.send(update);
        await channel.unsubscribePreview(a.subscriptionId);
        await h.send(update);
        await channel.unsubscribePreview(b.subscriptionId);
        await h.send(update);

        expect(a.subscriptionId, isNot(b.subscriptionId));
        expect(events, [a.subscriptionId, b.subscriptionId, b.subscriptionId]);
        expect(h.methods.where((method) => method == 'unsubscribePreview'), hasLength(1));
        expect(h.calls.last.arguments, containsPair('subscriptionId', source));
      });

      test('unsubscribing during a preview callback suppresses remaining deliveries', () async {
        final a = await channel.subscribePreview();
        final b = await channel.subscribePreview();
        final events = <String>[];
        addTearDown(
          channel.previewEvents.listen((event) {
            events.add(event.subscriptionId);
            channel.unsubscribePreview(b.subscriptionId);
          }).cancel,
        );

        await h.send(MethodCall('onPreviewState', {'subscriptionId': h.previewId, 'description': null}));
        await channel.unsubscribePreview(a.subscriptionId);

        expect(events, [a.subscriptionId]);
      });

      test('failed preview cleanup preserves the startup error and permits a fresh subscription', () async {
        h.handler = (call) async {
          if (call.method == 'subscribePreview') throw PlatformException(code: '1', message: 'startup');
          if (call.method == 'unsubscribePreview') throw PlatformException(code: '8', message: 'cleanup');
          return null;
        };
        await expectLater(
          channel.subscribePreview(subscriptionId: 'retry'),
          throwsA(isA<CameraInitializationException>().having((e) => e.message, 'message', 'startup')),
        );
        expect(h.errors, isEmpty);
        h.handler = null;
        await channel.subscribePreview(subscriptionId: 'retry');
        await channel.unsubscribePreview('retry');
        expect(h.methods, ['subscribePreview', 'unsubscribePreview', 'subscribePreview', 'unsubscribePreview']);
      });

      test('invalid initial preview metadata releases its allocated endpoint', () async {
        h.handler = (call) async {
          if (call.method == 'subscribePreview') {
            return {'description': description(9)..['width'] = 0};
          }
          return null;
        };

        await expectLater(MlKitChannel().subscribePreview(), throwsFormatException);

        final cleanup = h.calls.where((call) => call.method == 'unsubscribePreview');
        expect(cleanup, hasLength(1));
        expect(cleanup.single.arguments, containsPair('subscriptionId', h.previewId));
      });
    });
  });
}
