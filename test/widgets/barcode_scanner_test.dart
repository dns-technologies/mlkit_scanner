import 'dart:async';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mlkit_scanner/mlkit_scanner.dart';
import 'package:mlkit_scanner/platform/ml_kit_channel.dart';
import 'package:mlkit_scanner/platform/scanner_runtime.dart';
import 'package:mlkit_scanner/src/widgets/frozen_preview.dart';
import 'package:mlkit_scanner/widgets/camera_preview.dart';
import 'package:mlkit_scanner/widgets/scanner_overlay.dart';
import '../support/runtime_harness.dart';

void main() => group('$BarcodeScanner', () {
  final blackPlaceholder = find.byWidgetPredicate((widget) => widget is ColoredBox && widget.color == Colors.black);
  group('lifecycle', () {
    TestWidgetsFlutterBinding.ensureInitialized();
    late RuntimeHarness h;
    setUp(() => h = RuntimeHarness());
    tearDown(() => h.dispose());
    Widget app(Widget child) => MaterialApp(home: Scaffold(body: child));
    Widget scanner({Key? key, ValueChanged<Object>? error}) => BarcodeScanner(camera: testCamera, key: key, onScan: (_) {}, onError: error);

    testWidgets('default settings start a live preview without recognition', (tester) async {
      await tester.pumpWidget(app(scanner()));
      await tester.pump();

      final capture = h.calls.singleWhere((call) => call.method == 'capture').arguments as Map;
      expect(capture['configuration'], testConfiguration.toCaptureArguments());
      expect(capture['delay'], 0);
      expect(capture['subscriptionId'], isNull);
      expect(h.methods, isNot(contains('startScan')));

      await tester.pumpWidget(const SizedBox());
      await tester.pump(MLKitUtils.cameraShutdownDelay);
    });

    testWidgets('live FPS changes preserve the preview texture and recognition subscription', (tester) async {
      final results = <String?>[];
      Widget page(int fps) =>
          app(BarcodeScanner(camera: testCamera, scanning: true, fps: fps, onScan: (code) => results.add(code.rawValue)));
      await tester.pumpWidget(page(30));
      await tester.pump();
      final capture = h.calls.singleWhere((call) => call.method == 'capture').arguments;
      expect(capture['configuration']['fps'], 30);
      final previewId = h.previewId;
      await h.send(
        MethodCall('onPreviewState', {
          'subscriptionId': previewId,
          'description': {'textureId': 77, 'width': 1280, 'height': 720, 'rotationDegrees': 90, 'mirrored': false, 'state': 'streaming'},
        }),
      );
      await tester.pump();
      for (final fps in [24, 30]) {
        h.calls.clear();
        await tester.pumpWidget(page(fps));
        await tester.pump();
        expect(h.methods, ['updateCameraSettings']);
        expect(h.calls.single.arguments, {'captureId': capture['captureId'], 'fps': fps});
        expect(h.previewId, previewId);
        expect(tester.widget<Texture>(find.byType(Texture)).textureId, 77);
        expect(blackPlaceholder, findsNothing);
      }
      await h.event(capture['viewId'], 'same stream');
      expect(results, ['same stream']);
      await tester.pumpWidget(const SizedBox());
      await tester.pump(MLKitUtils.cameraShutdownDelay);
    });

    for (final switchCamera in [false, true]) {
      testWidgets('a visible ${switchCamera ? 'camera' : 'resolution'} change holds the frame until the replacement streams', (
        tester,
      ) async {
        Widget page(CameraResolution resolution, {Camera camera = testCamera}) =>
            app(BarcodeScanner(camera: camera, resolution: resolution, onScan: (_) {}));
        await tester.pumpWidget(page(CameraResolution.hd));
        await tester.pump();
        Future<void> frame(int id, String state) async {
          await h.send(
            MethodCall('onPreviewState', {
              'subscriptionId': h.previewId,
              'description': {'textureId': id, 'width': 640, 'height': 480, 'rotationDegrees': 0, 'mirrored': false, 'state': state},
            }),
          );
          await tester.pump();
        }

        await frame(77, 'streaming');
        final preview = tester.state<FrozenPreviewState>(find.byType(FrozenPreview));
        h.calls.clear();
        const front = Camera(id: 'front', position: CameraPosition.front);
        await tester.pumpWidget(switchCamera ? page(CameraResolution.hd, camera: front) : page(CameraResolution.sd));
        await tester.runAsync(preview.retainFrame);
        await tester.pump();
        expect(h.methods, contains('capture'));
        await frame(77, 'paused');
        final image = tester.widget<RawImage>(find.byType(RawImage)).image!;
        await frame(88, 'starting');
        expect(blackPlaceholder, findsNothing);
        expect(tester.widget<RawImage>(find.byType(RawImage)).image, same(image));
        await frame(88, 'streaming');
        expect(find.byType(RawImage), findsNothing);
        expect(image.debugDisposed, isTrue);
        expect(tester.widget<Texture>(find.byType(Texture)).textureId, 88);
        await tester.pumpWidget(const SizedBox());
        await tester.pump(MLKitUtils.cameraShutdownDelay);
      });
    }

    testWidgets('without preview or recognition the camera waits, stops and keeps its resources until release', (tester) async {
      final results = <String?>[];
      Widget page({bool scan = false, bool preview = false, int fps = 30}) => app(
        BarcodeScanner(
          camera: testCamera,
          previewEnabled: preview,
          scanning: scan,
          fps: fps,
          onScan: (barcode) => results.add(barcode.rawValue),
        ),
      );

      await tester.pumpWidget(page());
      await tester.pump();
      expect(h.calls, isEmpty);
      await tester.pumpWidget(page(scan: true));
      await tester.pump();
      expect(h.methods, ['capture']);
      final view = h.leases.keys.single;
      final oldCapture = h.leases[view]!;
      final oldScan = h.scans[oldCapture]!;
      h.calls.clear();

      await tester.pumpWidget(page());
      await tester.pump();
      await tester.pump(MLKitUtils.cameraShutdownDelay * 2);
      await tester.tap(find.byType(ScannerOverlay));
      await tester.pumpWidget(page(fps: 15));
      await tester.pump();
      expect(h.methods, ['pauseCameraMethod']);
      await tester.pumpWidget(page(scan: true, fps: 15));
      await tester.pump();
      expect(h.methods, ['pauseCameraMethod', 'capture']);
      expect(h.calls.last.arguments['configuration']['fps'], 15);
      await h.event(view, 'stale', captureId: oldCapture, subscriptionId: oldScan);
      await h.event(view, 'fresh');
      expect(results, ['fresh']);

      h.calls.clear();
      await tester.pumpWidget(page(preview: true));
      await tester.pump();
      expect(h.methods, isNot(contains('pauseCameraMethod')));
      h.calls.clear();
      await tester.pumpWidget(page());
      await tester.pump();
      expect(h.methods, containsAll(['pauseCameraMethod', 'unsubscribePreview']));
      expect(h.methods, isNot(contains('capture')));
      await tester.pumpWidget(const SizedBox());
      await tester.pump(MLKitUtils.cameraShutdownDelay);
      expect(h.methods, containsAllInOrder(['release', 'disposeScanner']));
    });

    testWidgets('analysis-only camera stays stopped when manual pause ends with scanning disabled', (tester) async {
      Widget page({bool paused = false, bool scanning = true}) =>
          app(BarcodeScanner(camera: testCamera, previewEnabled: false, cameraPaused: paused, scanning: scanning, onScan: (_) {}));

      await tester.pumpWidget(page(paused: true));
      await tester.pump();
      expect(h.calls, isEmpty);
      await tester.pumpWidget(page());
      await tester.pump();
      expect(h.methods, ['capture']);

      await tester.pumpWidget(page(paused: true));
      await tester.pump();
      await tester.pump(MLKitUtils.cameraShutdownDelay * 2);
      expect(h.methods, ['capture', 'pauseCameraMethod']);
      expect(find.byType(RawImage), findsNothing);
      await tester.pumpWidget(page(scanning: false));
      await tester.pump();
      expect(h.methods, ['capture', 'pauseCameraMethod']);

      await tester.pumpWidget(page());
      await tester.pump();
      expect(h.methods, ['capture', 'pauseCameraMethod', 'capture']);
      expect(h.calls.last.arguments['subscriptionId'], isNotNull);
      await tester.pumpWidget(const SizedBox());
      await tester.pump(MLKitUtils.cameraShutdownDelay);
    });

    testWidgets('analysis without preview keeps the visor, focus and recognition through stream changes', (tester) async {
      final results = <String?>[];
      Widget page(bool preview, {int fps = 30, CameraResolution resolution = CameraResolution.hd}) => app(
        BarcodeScanner(
          camera: testCamera,
          scanning: true,
          fps: fps,
          resolution: resolution,
          previewEnabled: preview,
          onScan: (barcode) => results.add(barcode.rawValue),
        ),
      );
      Map settings() => h.calls.lastWhere((call) => call.method == 'capture').arguments['configuration'] as Map;
      await tester.pumpWidget(page(false, fps: 15, resolution: CameraResolution.sd));
      await tester.pump();
      expect(find.byType(CameraPreview), findsNothing);
      expect(blackPlaceholder, findsOneWidget);
      expect(find.byType(ScannerVisor), findsOneWidget);
      expect(h.methods, isNot(contains('subscribePreview')));
      expect(settings()['fps'], 15);
      expect(settings()['resolution'], {'width': 640, 'height': 480});
      expect(settings()['previewEnabled'], isFalse);
      await tester.tap(find.byType(ScannerOverlay));
      await tester.pump();
      expect(h.methods, contains('focus'));
      await h.event(h.leases.keys.single, 'first');
      await tester.pump();
      await tester.pumpWidget(page(true, fps: 15, resolution: CameraResolution.sd));
      await tester.pump();
      expect(find.byType(CameraPreview), findsOneWidget);
      expect(h.methods, contains('subscribePreview'));
      expect(settings()['previewEnabled'], isTrue);
      await tester.pumpWidget(page(false));
      await tester.pump();
      expect(h.methods, contains('unsubscribePreview'));
      expect(settings()['fps'], 30);
      expect(settings()['resolution'], {'width': 1280, 'height': 720});
      await h.event(h.leases.keys.single, 'second');
      await tester.pump();
      expect(results, ['first', 'second']);
      await tester.pumpWidget(const SizedBox());
      await tester.pump(MLKitUtils.cameraShutdownDelay);
      expect(h.methods, contains('disposeScanner'));
    });

    testWidgets('a custom mask fills the preview without affecting the visor or focus gestures', (tester) async {
      const crop = CropRect.fromLTRB(.375, .25, .125, .25);
      const maskKey = ValueKey('custom-mask');
      late Rect opening;
      await tester.pumpWidget(
        app(
          BarcodeScanner(
            camera: testCamera,
            cropRect: crop,
            onScan: (_) {},
            maskBuilder: (area) {
              opening = area;
              return GestureDetector(
                key: maskKey,
                behavior: HitTestBehavior.opaque,
                onTap: () => fail('The mask intercepted a focus tap'),
                onLongPress: () => fail('The mask intercepted a focus lock'),
                child: ScannerMask(area, color: Colors.indigo),
              );
            },
          ),
        ),
      );
      await tester.pump();
      final preview = tester.getRect(find.byType(ScannerOverlay));
      final visor = find.byType(ScannerVisor);
      expect(tester.getRect(find.byKey(maskKey)), preview);
      expect(opening.shift(preview.topLeft), tester.getRect(visor));
      expect(find.byType(ScannerMask), paints..rect(color: Colors.indigo));
      await tester.tapAt(preview.topLeft + const Offset(10, 10));
      await tester.longPressAt(preview.topLeft + const Offset(10, 10));
      await tester.pump();
      final focus = h.calls.where((call) => call.method == 'focus');
      expect(focus.map((call) => (call.arguments as Map)['locked']), [false, true]);

      await tester.pumpWidget(
        app(BarcodeScanner(camera: testCamera, cropRect: crop, onScan: (_) {}, maskBuilder: (_) => const SizedBox.shrink())),
      );
      expect(find.byType(ScannerMask), findsNothing);
      expect(tester.getRect(visor), opening.shift(preview.topLeft));
      expect(tester.widget<ScannerFocus>(find.byType(ScannerFocus)).details.locked, isTrue);
      await tester.pumpWidget(const SizedBox());
      await tester.pump(const Duration(milliseconds: 300));
    });

    testWidgets('the default visor changes color with recognition and can be hidden', (tester) async {
      final visor = find.byType(ScannerVisor);
      final corners = find.descendant(of: visor, matching: find.byType(CustomPaint));
      await tester.pumpWidget(app(BarcodeScanner(camera: testCamera, scanning: true, onScan: (_) {})));
      await tester.pump();
      expect(corners, paints..path(color: const Color(0xff43a047)));

      await tester.pumpWidget(app(scanner()));
      await tester.pump();
      expect(corners, paints..path(color: const Color(0xff616161)));

      await tester.pumpWidget(app(BarcodeScanner(camera: testCamera, visorBuilder: (_) => const SizedBox.shrink(), onScan: (_) {})));
      expect(visor, findsNothing);
      expect(find.byType(ScannerOverlay), findsOneWidget);
      await tester.pumpWidget(const SizedBox());
      await tester.pump(const Duration(milliseconds: 300));
    });

    testWidgets('a custom visor receives the active state and preserves focus gestures', (tester) async {
      Widget page(bool scanning, {bool cameraPaused = false}) => app(
        BarcodeScanner(
          camera: testCamera,
          scanning: scanning,
          cameraPaused: cameraPaused,
          onScan: (_) {},
          visorBuilder:
              (active) => GestureDetector(
                behavior: HitTestBehavior.opaque,
                onTap: () => fail('The visor intercepted a focus tap'),
                onLongPress: () => fail('The visor intercepted a focus lock'),
                child: Center(child: Text(active ? 'active' : 'idle')),
              ),
        ),
      );

      await tester.pumpWidget(page(true));
      await tester.pump();
      expect(find.byType(ScannerVisor), findsNothing);
      expect(find.text('active'), findsOneWidget);
      await tester.tap(find.byType(ScannerOverlay));
      await tester.longPress(find.byType(ScannerOverlay));
      await tester.pump();
      final focus = h.calls.where((call) => call.method == 'focus');
      expect(focus.map((call) => (call.arguments as Map)['locked']), [false, true]);

      await tester.pumpWidget(page(false));
      await tester.pump();
      expect(find.text('idle'), findsOneWidget);

      await tester.pumpWidget(page(true, cameraPaused: true));
      await tester.pump();
      expect(find.text('idle'), findsOneWidget);

      await tester.pumpWidget(page(true));
      await tester.pump();
      expect(find.text('active'), findsOneWidget);
      await tester.pumpWidget(const SizedBox());
      await tester.pump(const Duration(milliseconds: 300));
    });

    testWidgets('an empty focus widget hides feedback without disabling gestures or clearing the lock', (tester) async {
      Widget page({required bool showFocus}) => app(
        BarcodeScanner(camera: testCamera, onScan: (_) {}, focusBuilder: showFocus ? ScannerFocus.new : (_) => const SizedBox.shrink()),
      );
      final overlay = find.byType(ScannerOverlay);
      await tester.pumpWidget(page(showFocus: false));
      await tester.pump();
      await tester.tap(overlay);
      await tester.pump(const Duration(milliseconds: 500));
      expect(find.byType(ScannerFocus), findsNothing);
      expect(overlay, isNot(paints..circle()));
      await tester.longPress(overlay);
      await tester.pump(const Duration(seconds: 1));
      expect(find.byType(ScannerFocus), findsNothing);
      expect(find.byType(ScannerVisor), findsOneWidget);

      await tester.pumpWidget(page(showFocus: true));
      expect(tester.widget<ScannerFocus>(find.byType(ScannerFocus)).details.locked, isTrue);
      expect(overlay, paints..translate(x: 19.2, y: 19.2));

      await tester.pumpWidget(page(showFocus: false));
      await tester.tap(overlay);
      await tester.pump();
      await tester.pumpWidget(page(showFocus: true));
      expect(tester.widget<ScannerFocus>(find.byType(ScannerFocus)).details.locked, isFalse);
      expect(overlay, isNot(paints..circle()));
      expect(overlay, isNot(paints..translate()));
      final focus = h.calls.where((call) => call.method == 'focus');
      expect(focus.map((call) => (call.arguments as Map)['locked']), [false, true, false]);
      await tester.pumpWidget(const SizedBox());
      await tester.pump(const Duration(milliseconds: 300));
    });

    testWidgets('custom focus feedback can persist without animations and receives repeated gestures', (tester) async {
      const key = ValueKey('custom-focus');
      late ScannerFocusDetails focus;
      var builds = 0;
      await tester.pumpWidget(
        app(
          BarcodeScanner(
            camera: testCamera,
            onScan: (_) {},
            cropRect: const CropRect.fromLTRB(.375, .125, .125, .375),
            focusBuilder: (details) {
              builds++;
              focus = details;
              return GestureDetector(
                key: key,
                behavior: HitTestBehavior.opaque,
                onTap: () => fail('The focus indicator intercepted a tap'),
                onLongPress: () => fail('The focus indicator intercepted a long press'),
                child: Align(alignment: Alignment.bottomCenter, child: Text(details.locked ? 'Locked' : 'Autofocus')),
              );
            },
          ),
        ),
      );
      await tester.pump();
      final overlay = find.byType(ScannerOverlay);
      final feedback = find.byKey(key);
      expect(focus.requestId, 0);
      expect(find.text('Autofocus'), findsOneWidget);
      expect(find.byType(ScannerFocus), findsNothing);
      expect(tester.getRect(feedback), tester.getRect(overlay));
      expect(focus.center, tester.getCenter(find.byType(ScannerVisor)) - tester.getTopLeft(overlay));
      await tester.tap(overlay);
      await tester.pump();
      expect(focus.requestId, 1);
      expect(focus.locked, isFalse);

      await tester.longPress(overlay);
      await tester.pump();
      expect(focus.requestId, 2);
      expect(find.text('Locked'), findsOneWidget);
      final lockedBuilds = builds;
      await tester.pump(const Duration(milliseconds: 300));
      expect(builds, lockedBuilds);
      expect(overlay, isNot(paints..circle()));
      await tester.longPress(overlay);
      await tester.pump();
      expect(focus.requestId, 3);
      expect(focus.locked, isTrue);

      await tester.tap(overlay);
      await tester.pump();
      expect(focus.requestId, 4);
      await tester.pump(const Duration(seconds: 5));
      expect(find.text('Autofocus'), findsOneWidget);
      final requests = h.calls.where((call) => call.method == 'focus');
      expect(requests.map((call) => (call.arguments as Map)['locked']), [false, true, true, false]);
      await tester.pumpWidget(const SizedBox());
      await tester.pump(const Duration(milliseconds: 300));
    });

    testWidgets('one frame yields the first barcode by default or a single custom selection', (tester) async {
      final results = <Barcode>[];
      final frames = <List<Barcode>>[];
      const frame = [
        {'raw_value': 'link', 'format': 256, 'value_type': 8},
        {
          'raw_value': '123',
          'format': 32,
          'value_type': 5,
          'display_value': 'product',
          'bounding_box': [0.1, 0.2, 0.7, 0.8],
        },
      ];
      await tester.pumpWidget(app(BarcodeScanner(camera: testCamera, scanning: true, onScan: results.add)));
      await tester.pump();
      final view = h.leases.keys.single;
      await h.frame(view, frame);
      await tester.pump();
      expect(results.single.rawValue, 'link');

      await tester.pumpWidget(
        app(
          BarcodeScanner(
            camera: testCamera,
            scanning: true,
            onScan: results.add,
            selectBarcode: (barcodes) {
              frames.add(barcodes);
              return barcodes.firstWhere(
                (code) => code.format == BarcodeFormat.ean13 && RegExp(r'^123').hasMatch(code.rawValue),
                orElse: () => barcodes.first,
              );
            },
          ),
        ),
      );
      await h.frame(view, frame);
      await tester.pump();
      expect(frames.single.map((code) => code.rawValue), ['link', '123']);
      expect(() => frames.single.clear(), throwsUnsupportedError);
      expect(results.last, same(frames.single.last));
      expect(results.last.valueType, BarcodeValueType.product);
      expect(results.last.displayValue, 'product');
      expect(results.last.boundingBox, const Rect.fromLTRB(0.1, 0.2, 0.7, 0.8));

      await h.frame(view, [frame.first]);
      await h.frame(view, []);
      await h.frame(view, frame, subscriptionId: 'stale');
      await tester.pump();
      expect(frames, hasLength(2));
      expect(results.map((code) => code.rawValue), ['link', '123', 'link']);
      expect(h.methods.where((method) => method == 'capture'), hasLength(1));
      await tester.pumpWidget(const SizedBox());
      await tester.pump(const Duration(milliseconds: 300));
    });

    testWidgets('format filtering precedes selection and a selector error skips only that frame', (tester) async {
      final errors = <Object>[];
      final results = <Barcode>[];
      var attempts = 0;
      await tester.pumpWidget(
        app(
          BarcodeScanner(
            camera: testCamera,
            scanning: true,
            barcodeFormats: const {BarcodeFormat.ean13},
            onScan: results.add,
            onError: errors.add,
            selectBarcode: (barcodes) {
              if (++attempts == 1) throw StateError('selection failed');
              return barcodes.single;
            },
          ),
        ),
      );
      await tester.pump();
      final view = h.leases.keys.single;
      await h.event(view, 'excluded QR');
      for (final value in ['first', 'second']) {
        await h.frame(view, [
          {'raw_value': 'excluded QR', 'format': 256, 'value_type': 7},
          {'raw_value': value, 'format': 32, 'value_type': 5},
        ]);
        await tester.pump();
      }
      expect(attempts, 2);
      expect(errors, isEmpty);
      expect(tester.takeException(), isA<StateError>());
      expect(results.single.rawValue, 'second');
      await tester.pumpWidget(const SizedBox());
      await tester.pump(const Duration(milliseconds: 300));
    });

    testWidgets('widget registers once while camera startup is pending', (tester) async {
      final start = Completer<void>();
      h.handler = (call) async {
        if (call.method == 'capture') await start.future;
        return null;
      };
      await tester.pumpWidget(app(scanner()));
      await tester.pump();
      expect(h.methods, contains('capture'));
      expect(blackPlaceholder, findsOneWidget);
      expect(h.methods.where((m) => m == 'capture'), hasLength(1));
      start.complete();
      await tester.pump();
      await tester.pumpWidget(const SizedBox());
      await tester.pump(const Duration(milliseconds: 300));
      await h.dispose();
    });

    testWidgets('first live frame reveals preview before startup and settings complete', (tester) async {
      final activation = Completer<void>();
      final settings = Completer<void>();
      h.handler = (call) async {
        if (call.method == 'capture') await activation.future;
        if (call.method == 'updateCameraSettings') await settings.future;
        return null;
      };
      Widget page(double zoom) => app(BarcodeScanner(camera: testCamera, onScan: (_) {}, zoomRatio: zoom));
      await tester.pumpWidget(page(1));
      await tester.pump();
      expect(h.methods, contains('capture'));
      for (final state in ['paused', 'starting', 'streaming']) {
        await h.send(
          MethodCall('onPreviewState', {
            'subscriptionId': h.previewId,
            'description': {'textureId': 77, 'width': 1280, 'height': 720, 'rotationDegrees': 0, 'mirrored': false, 'state': state},
          }),
        );
        await tester.pump();
        expect(blackPlaceholder, state == 'streaming' ? findsNothing : findsOneWidget);
        expect(find.byType(Texture), state == 'streaming' ? findsOneWidget : findsNothing);
      }

      await tester.pumpWidget(page(2));
      activation.complete();
      await tester.pump();
      expect(h.methods, contains('updateCameraSettings'));
      expect(blackPlaceholder, findsNothing);
      expect(tester.widget<Texture>(find.byType(Texture)).textureId, 77);
      settings.complete();
      await tester.pump();
      await tester.pumpWidget(const SizedBox());
      await tester.pump(const Duration(milliseconds: 300));
      await h.dispose();
    });

    testWidgets('warm navigation hides the previous owner texture until the new capture is ready', (tester) async {
      final navigator = GlobalKey<NavigatorState>();
      const firstKey = ValueKey('first-scanner');
      const nextKey = ValueKey('next-scanner');
      await tester.pumpWidget(MaterialApp(navigatorKey: navigator, home: Scaffold(body: scanner(key: firstKey))));
      await tester.pump();
      await h.send(
        MethodCall('onPreviewState', {
          'subscriptionId': h.previewId,
          'description': {'textureId': 77, 'width': 1280, 'height': 720, 'rotationDegrees': 90, 'mirrored': false, 'state': 'streaming'},
        }),
      );
      await tester.pump();
      h.calls.clear();
      final started = Completer<void>();
      h.handler = (call) async {
        if (call.method == 'capture') await started.future;
        return null;
      };
      unawaited(navigator.currentState!.push(MaterialPageRoute<void>(builder: (_) => Scaffold(body: scanner(key: nextKey)))));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 350));
      final nextCover = find.descendant(of: find.byKey(nextKey), matching: blackPlaceholder);
      final nextTexture = find.descendant(of: find.byKey(nextKey), matching: find.byType(Texture));
      expect(nextCover, findsOneWidget);
      expect(nextTexture, findsNothing);
      expect(h.methods, contains('capture'));
      started.complete();
      await tester.pump();
      await tester.pump();
      expect(nextCover, findsNothing);
      expect(tester.widget<Texture>(nextTexture).textureId, 77);
      expect(h.methods, isNot(contains('pauseCameraMethod')));
      final returned = Completer<void>();
      h.handler = (call) async {
        if (call.method == 'capture') await returned.future;
        return null;
      };
      h.calls.clear();
      navigator.currentState!.pop();
      await tester.pump();
      final firstCover = find.descendant(of: find.byKey(firstKey), matching: blackPlaceholder);
      final firstTexture = find.descendant(of: find.byKey(firstKey), matching: find.byType(Texture));
      expect(firstCover, findsOneWidget);
      expect(firstTexture, findsNothing);
      await tester.pump(const Duration(milliseconds: 350));
      expect(h.methods, contains('capture'));
      expect(h.methods, isNot(contains('pauseCameraMethod')));
      expect(firstCover, findsOneWidget);
      expect(firstTexture, findsNothing);
      returned.complete();
      await tester.pump();
      await tester.pump();
      expect(tester.widget<Texture>(firstTexture).textureId, 77);
      await tester.pumpWidget(const SizedBox());
      await tester.pump(const Duration(milliseconds: 300));
      await h.dispose();
    });

    testWidgets('failed capture on a new route never reveals a stopped texture', (tester) async {
      final navigator = GlobalKey<NavigatorState>();
      const nextKey = ValueKey('failed-scanner');
      final errors = <Object>[];
      await tester.pumpWidget(MaterialApp(navigatorKey: navigator, home: Scaffold(body: scanner())));
      await tester.pump();
      await h.send(
        MethodCall('onPreviewState', {
          'subscriptionId': h.previewId,
          'description': {'textureId': 77, 'width': 1280, 'height': 720, 'rotationDegrees': 0, 'mirrored': false, 'state': 'paused'},
        }),
      );
      await tester.pump();
      h.handler = (call) async {
        if (call.method == 'capture') throw PlatformException(code: 'start-failed');
        return null;
      };
      unawaited(
        navigator.currentState!.push(MaterialPageRoute<void>(builder: (_) => Scaffold(body: scanner(key: nextKey, error: errors.add)))),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 350));

      expect(errors, hasLength(1));
      expect(find.descendant(of: find.byKey(nextKey), matching: blackPlaceholder), findsOneWidget);
      expect(find.descendant(of: find.byKey(nextKey), matching: find.byType(Texture)), findsNothing);

      await tester.pumpWidget(const SizedBox());
      await tester.pump(const Duration(milliseconds: 300));
      await h.dispose();
    });

    testWidgets('each tab restores its formats and changing the active filter replaces the subscription', (tester) async {
      final results = <String>[];
      Widget tabs(int selected, {Set<BarcodeFormat> first = const {BarcodeFormat.qrCode}}) => app(
        IndexedStack(
          index: selected,
          children: [
            for (final index in [0, 1])
              TickerMode(
                enabled: selected == index,
                child: BarcodeScanner(
                  camera: testCamera,
                  scanning: true,
                  barcodeFormats: index == 0 ? first : const {BarcodeFormat.ean13, BarcodeFormat.code128},
                  onScan: (barcode) => results.add(barcode.rawValue),
                ),
              ),
          ],
        ),
      );

      final captures = h.calls.where((call) => call.method == 'capture').map((call) => call.arguments as Map);
      for (final tab in [0, 1, 0]) {
        await tester.pumpWidget(tabs(tab));
        await tester.pump();
        await h.event(captures.last['viewId'] as int, 'QR on tab $tab');
        await tester.pump();
      }
      expect(results, ['QR on tab 0', 'QR on tab 0']);
      results.clear();
      final previous = captures.last;
      await tester.pumpWidget(tabs(0, first: {}));
      await tester.pump();
      expect(captures.map((args) => (args['configuration'] as Map)['barcodeFormats']), [256, 32 | 1, 256, 0]);
      expect(captures.last['captureId'], previous['captureId']);
      final id = previous['viewId'] as int;
      await h.event(id, 'old', subscriptionId: previous['subscriptionId'] as String);
      await h.event(id, 'current');
      await tester.pump();
      expect(results, ['current']);
      await tester.pumpWidget(const SizedBox());
      await tester.pump(const Duration(milliseconds: 300));
    });

    testWidgets('changing zoom on the outgoing tab keeps capture on the selected tab', (tester) async {
      final results = <int>[];
      Widget tabs(int selected, {double secondZoom = 1}) => app(
        IndexedStack(
          index: selected,
          children: [
            for (final index in [0, 1])
              TickerMode(
                enabled: selected == index,
                child: BarcodeScanner(
                  camera: testCamera,
                  scanning: true,
                  zoomRatio: index == 1 ? secondZoom : 1,
                  onScan: (_) => results.add(index),
                ),
              ),
          ],
        ),
      );

      await tester.pumpWidget(tabs(1));
      await tester.pump();
      final second = h.leases.keys.single;
      await tester.pumpWidget(tabs(0, secondZoom: 2));
      await tester.pump();
      for (final id in h.leases.keys) {
        await h.event(id, 'first tab');
      }
      await tester.pump();
      expect(results, [0]);

      await tester.pumpWidget(tabs(1, secondZoom: 2));
      await tester.pump();
      await h.event(second, 'second tab');
      await tester.pump();
      expect(results, [0, 1]);
      final captures = h.calls.where((call) => call.method == 'capture');
      expect(captures, hasLength(3));
      expect((captures.last.arguments as Map)['configuration'], containsPair('zoomRatio', 2.0));
      expect(h.methods, isNot(contains('disposeScanner')));
      await tester.pumpWidget(const SizedBox());
      await tester.pump(const Duration(milliseconds: 300));
    });

    testWidgets('hidden registered widget allows resources to expire', (tester) async {
      final key = GlobalKey();
      Widget page(bool enabled) => app(TickerMode(enabled: enabled, child: BarcodeScanner(camera: testCamera, key: key, onScan: (_) {})));
      await tester.pumpWidget(page(true));
      await tester.pump();
      await tester.pumpWidget(page(false));
      await tester.pump(const Duration(seconds: 1));
      expect(h.methods, isNot(contains('pauseCameraMethod')));
      expect(h.methods, contains('disposeScanner'));
      await tester.pumpWidget(const SizedBox());
      await tester.pump(const Duration(milliseconds: 300));
      await h.dispose();
    });

    for (final cold in [false, true]) {
      testWidgets('new scanner after an intervening plain page uses only live output (cold=$cold)', (tester) async {
        final navigator = GlobalKey<NavigatorState>();
        const nextKey = ValueKey('new-scanner');
        Route<void> route(Widget child) => PageRouteBuilder<void>(
          transitionDuration: Duration.zero,
          reverseTransitionDuration: Duration.zero,
          pageBuilder: (_, _, _) => Scaffold(body: child),
        );
        await tester.pumpWidget(MaterialApp(navigatorKey: navigator, home: Scaffold(body: scanner())));
        await tester.pump();
        await h.send(
          MethodCall('onPreviewState', {
            'subscriptionId': h.previewId,
            'description': {'textureId': 77, 'width': 1280, 'height': 720, 'rotationDegrees': 0, 'mirrored': false, 'state': 'streaming'},
          }),
        );
        await tester.pump();
        final oldPreview = tester.state<FrozenPreviewState>(find.byType(FrozenPreview));
        unawaited(navigator.currentState!.push(route(const Text('No scanner'))));
        await tester.pump();
        await tester.pump();
        await tester.runAsync(oldPreview.retainFrame);
        await tester.pump(Duration(milliseconds: cold ? 301 : 100));
        expect(h.methods.where((method) => method == 'disposeScanner'), hasLength(cold ? 1 : 0));
        expect(h.methods, isNot(contains('pauseCameraMethod')));

        final activation = Completer<void>();
        h.handler = (call) async {
          if (call.method == 'capture') await activation.future;
          return null;
        };
        unawaited(navigator.currentState!.push(route(scanner(key: nextKey))));
        await tester.pump();
        await tester.pump();
        final next = find.byKey(nextKey);
        expect(find.descendant(of: next, matching: blackPlaceholder), findsOneWidget);
        expect(find.descendant(of: next, matching: find.byType(RawImage)), findsNothing);
        expect(find.descendant(of: next, matching: find.byType(Texture)), findsNothing);
        await tester.pump(const Duration(seconds: 1));
        expect(h.methods.where((method) => method == 'disposeScanner'), hasLength(cold ? 1 : 0));
        activation.complete();
        await tester.pump();
        await tester.pumpWidget(const SizedBox());
        await tester.pump(const Duration(milliseconds: 300));
        await h.dispose();
      });
    }

    testWidgets('settings changed on a different route never expose the old snapshot on return', (tester) async {
      final navigator = GlobalKey<NavigatorState>();
      final resolution = ValueNotifier(CameraResolution.hd);
      addTearDown(resolution.dispose);
      await tester.pumpWidget(
        MaterialApp(
          navigatorKey: navigator,
          home: Scaffold(
            body: ValueListenableBuilder(
              valueListenable: resolution,
              builder: (_, size, _) => BarcodeScanner(camera: testCamera, resolution: size, onScan: (_) {}),
            ),
          ),
        ),
      );
      await tester.pump();
      Future<void> showFrame(int textureId) => h.send(
        MethodCall('onPreviewState', {
          'subscriptionId': h.previewId,
          'description': {
            'textureId': textureId,
            'width': 1280,
            'height': 720,
            'rotationDegrees': 0,
            'mirrored': false,
            'state': 'streaming',
          },
        }),
      );
      await showFrame(77);
      await tester.pump();
      final preview = tester.state<FrozenPreviewState>(find.byType(FrozenPreview));
      unawaited(
        navigator.currentState!.push(
          PageRouteBuilder<void>(
            transitionDuration: Duration.zero,
            reverseTransitionDuration: Duration.zero,
            pageBuilder: (_, _, _) => const Scaffold(body: Text('No scanner')),
          ),
        ),
      );
      await tester.pump();
      await tester.pump();
      await tester.runAsync(preview.retainFrame);
      await tester.pump();
      final snapshot = tester.widget<RawImage>(find.byType(RawImage, skipOffstage: false)).image;
      expect(snapshot, isNotNull);
      resolution.value = CameraResolution.sd;
      await tester.pump(const Duration(milliseconds: 301));
      await tester.pump();
      expect(h.methods, contains('disposeScanner'));

      final activation = Completer<void>();
      h.handler = (call) async {
        if (call.method == 'capture') await activation.future;
        return null;
      };
      navigator.currentState!.pop();
      await tester.pump();
      expect(find.byType(RawImage), findsNothing);
      expect(find.byType(Texture), findsNothing);
      await tester.pump(const Duration(milliseconds: 350));
      expect(find.byType(RawImage), findsNothing);
      expect(snapshot!.debugDisposed, isTrue);
      final resumed = h.calls.lastWhere((call) => call.method == 'capture');
      expect(resumed.arguments['configuration']['resolution'], {'width': 640, 'height': 480});
      expect(blackPlaceholder, findsOneWidget);
      await showFrame(88);
      await tester.pump();
      expect(find.byType(RawImage), findsNothing);
      expect(tester.widget<Texture>(find.byType(Texture)).textureId, 88);
      activation.complete();
      await tester.pump();
      await tester.pumpWidget(const SizedBox());
      await tester.pump(const Duration(milliseconds: 300));
      await h.dispose();
    });
  });

  group('parameters', () {
    late RuntimeHarness harness;
    setUp(() => harness = RuntimeHarness());
    tearDown(() async {
      debugDefaultTargetPlatformOverride = null;
      await harness.dispose();
    });

    Widget page({
      Key? key,
      double zoom = 1,
      bool flash = false,
      CropRect? crop,
      Camera camera = testCamera,
      bool allowLensSwitching = true,
      bool paused = false,
      bool scanning = false,
      int delay = 0,
      ValueChanged<Object>? onError,
      VoidCallback? onSettingsStart,
      ValueChanged<List<CameraSettingFailure<Object?>>>? onSettingsResult,
      ValueChanged<Barcode>? onScan,
    }) => MaterialApp(
      home: SizedBox(
        width: 300,
        height: 400,
        child: BarcodeScanner(
          key: key,
          zoomRatio: zoom,
          flashEnabled: flash,
          cropRect: crop,
          camera: camera,
          allowLensSwitching: allowLensSwitching,
          cameraPaused: paused,
          scanning: scanning,
          scanDelay: delay,
          onScan: onScan ?? (_) {},
          onError: onError,
          onSettingsStart: onSettingsStart,
          onSettingsResult: onSettingsResult,
        ),
      ),
    );

    Future<void> close(WidgetTester tester) async {
      await tester.pumpWidget(const SizedBox());
      await tester.pump(const Duration(milliseconds: 300));
      await harness.dispose();
    }

    testWidgets('widget parameters configure capture and recognition without a controller', (tester) async {
      await tester.pumpWidget(page(zoom: 2, flash: true, scanning: true, delay: 200, crop: const CropRect.symmetric(horizontal: .2)));
      await tester.pump();
      final resume = harness.calls.singleWhere((call) => call.method == 'capture');
      expect((resume.arguments as Map)['configuration'], allOf(containsPair('zoomRatio', 2.0), containsPair('torchEnabled', true)));
      expect((resume.arguments as Map)['configuration'], containsPair('cropRect', const CropRect.symmetric(horizontal: .2).toJson()));
      final previewSize = tester.getSize(find.byType(BarcodeScanner));
      expect((resume.arguments as Map)['geometry'], {'width': previewSize.width, 'height': previewSize.height});
      expect(resume.arguments, containsPair('delay', 200));
      expect(harness.methods, isNot(contains('startScan')));
      expect(find.byType(ScannerOverlay), findsOneWidget);
      await close(tester);
    });

    testWidgets('didUpdateWidget applies settings without registering or recapturing', (tester) async {
      await tester.pumpWidget(page());
      await tester.pump();
      harness.calls.clear();
      await tester.pumpWidget(page(zoom: 3, flash: true, scanning: true, delay: 150, crop: const CropRect.symmetric(horizontal: .25)));
      await tester.pump();
      expect(harness.methods, ['updateCameraSettings', 'startScan']);
      expect(harness.calls.first.arguments, {
        'captureId': harness.leases.values.single,
        'zoomRatio': 3.0,
        'torchEnabled': true,
        'cropRect': const CropRect.symmetric(horizontal: .25).toJson(),
      });
      expect(harness.methods, isNot(contains('setScanDelay')));
      expect(harness.calls.singleWhere((call) => call.method == 'startScan').arguments, containsPair('delay', 150));
      expect(harness.methods, isNot(contains('registerScanner')));
      expect(harness.methods, isNot(contains('capture')));
      harness.calls.clear();
      await tester.pumpWidget(page(zoom: 3, flash: true, scanning: true, delay: 150, crop: const CropRect.symmetric(horizontal: .25)));
      await tester.pump();
      expect(harness.calls, isEmpty);
      await close(tester);
    });

    testWidgets('null crop restores the full preview', (tester) async {
      await tester.pumpWidget(page(crop: const CropRect.symmetric(horizontal: .25)));
      await tester.pump();
      harness.calls.clear();
      await tester.pumpWidget(page());
      await tester.pump();
      final crop = harness.calls.singleWhere((call) => call.method == 'updateCameraSettings');
      expect((crop.arguments as Map)['cropRect'], const CropRect().toJson());
      await close(tester);
    });

    testWidgets('initial pause allocates no capture and later resume uses latest settings', (tester) async {
      await tester.pumpWidget(page(paused: true, zoom: 2, scanning: true));
      await tester.pump();
      expect(harness.methods, isNot(contains('capture')));
      await tester.pumpWidget(page(paused: false, zoom: 3, scanning: true, delay: 50));
      await tester.pump();
      final resume = harness.calls.singleWhere((call) => call.method == 'capture');
      expect((resume.arguments as Map)['configuration'], containsPair('zoomRatio', 3.0));
      expect(harness.methods, contains('capture'));
      await tester.pumpWidget(page(paused: true, zoom: 3, scanning: true, delay: 50));
      await tester.pump();
      expect(harness.methods, contains('pauseCameraMethod'));
      expect(harness.methods, contains('unsubscribePreview'));
      expect(harness.methods, isNot(contains('release')));
      expect(harness.methods, isNot(contains('disposeScanner')));
      await close(tester);
    });

    testWidgets('scan cancellation during a blocked zoom revokes results immediately', (tester) async {
      final values = <Barcode>[];
      await tester.pumpWidget(page(scanning: true, onScan: values.add));
      await tester.pump();
      final viewId = harness.leases.keys.single;
      final zoom = Completer<void>();
      harness.handler = (call) async {
        if (call.method == 'updateCameraSettings') await zoom.future;
        return null;
      };
      await tester.pumpWidget(page(zoom: 2, scanning: true, onScan: values.add));
      await tester.pump();
      await tester.pumpWidget(page(zoom: 2, scanning: false, onScan: values.add));
      await harness.event(viewId, 'stale');
      await tester.pump();
      expect(values, isEmpty);
      zoom.complete();
      await tester.pump();
      expect(harness.methods, contains('cancelScan'));
      expect(harness.methods, isNot(contains('pauseCameraMethod')));
      await close(tester);
    });

    testWidgets('one loading interval covers capture, overlapping changes and only the latest failures', (tester) async {
      final events = <Object>[];
      final capture = Completer<Object?>();
      final update = Completer<Object?>();
      harness.handler = (call) async {
        if (call.method == 'capture') return capture.future;
        if (call.method == 'updateCameraSettings') return update.future;
        return null;
      };
      Widget scanner(double zoom, bool flash) => page(
        zoom: zoom,
        flash: flash,
        scanning: true,
        onSettingsStart: () => events.add('start'),
        onSettingsResult: events.add,
        onError: events.add,
      );
      await tester.pumpWidget(scanner(3, false));
      await tester.pumpWidget(scanner(4, true));
      expect(events, ['start']);
      capture.complete({'zoomRatio': 1.0, 'fps': 24});
      await tester.pump();
      expect(events, ['start']);
      expect(harness.calls.last.arguments, containsPair('zoomRatio', 4.0));
      update.complete({'torchEnabled': false, 'torchEnabledMessage': 'Busy'});
      await tester.pump();
      expect(events, [
        'start',
        [isA<FpsUnsupported>(), isA<FlashRejected>()],
      ]);
      final failures = events.last as List<CameraSettingFailure<Object?>>;
      expect(failures.first.actual, 24);
      expect(failures.last.message, 'Busy');
      expect(failures.last.actual, false);
      harness.calls.clear();
      await tester.pumpWidget(scanner(4, false));
      await tester.pump();
      expect(harness.calls, isEmpty);
      expect(events, hasLength(2));
      await close(tester);
    });

    testWidgets('accepting a new resolution does not retry the rejected FPS or restart loading', (tester) async {
      final events = <Object>[];
      harness.handler =
          (call) async =>
              call.method == 'capture'
                  ? {
                    'resolution': {'width': 640, 'height': 480},
                    'fps': 24,
                  }
                  : null;
      Widget scanner(CameraResolution resolution, int fps) => MaterialApp(
        home: BarcodeScanner(
          camera: testCamera,
          resolution: resolution,
          fps: fps,
          onScan: (_) {},
          onSettingsStart: () => events.add('start'),
          onSettingsResult: events.add,
        ),
      );
      await tester.pumpWidget(scanner(CameraResolution.hd, 30));
      await tester.pump();
      expect(events, [
        'start',
        [isA<ResolutionUnsupported>(), isA<FpsUnsupported>()],
      ]);
      harness.calls.clear();
      await tester.pumpWidget(scanner(CameraResolution.sd, 30));
      await tester.pumpWidget(scanner(CameraResolution.sd, 24));
      await tester.pump();
      expect(events, hasLength(2));
      expect(harness.calls, isEmpty);
      await close(tester);
    });

    testWidgets('changes to an idle camera wait until resume to report a settings result', (tester) async {
      final events = <Object>[];
      Widget scanner(bool paused, double zoom) =>
          page(paused: paused, zoom: zoom, onSettingsStart: () => events.add('start'), onSettingsResult: events.add);
      await tester.pumpWidget(scanner(false, 1));
      await tester.pump();
      await tester.pumpWidget(scanner(true, 1));
      await tester.pump();
      events.clear();
      await tester.pumpWidget(scanner(true, 0));
      await tester.pump();
      expect(events, isEmpty);
      await tester.pumpWidget(scanner(false, 0));
      await tester.pump();
      expect(events, [
        'start',
        [isA<ZoomOutOfRange>()],
      ]);
      await close(tester);
    });

    testWidgets('a failed startup ends loading once and reports the critical error separately', (tester) async {
      final events = <Object>[];
      harness.handler = (call) async {
        if (call.method == 'capture') throw PlatformException(code: '2');
        return null;
      };
      await tester.pumpWidget(page(onSettingsStart: () => events.add('start'), onSettingsResult: events.add, onError: events.add));
      await tester.pump();
      expect(events, [
        'start',
        [isA<SettingsInterrupted>()],
        isA<CameraPermissionException>(),
      ]);
      await close(tester);
    });

    testWidgets('only settings commands trigger the loading callbacks, and both can rebuild their parent', (tester) async {
      final states = <bool>[];
      var zoom = 1.0;
      late StateSetter update;
      await tester.pumpWidget(
        MaterialApp(
          home: StatefulBuilder(
            builder: (context, setState) {
              update = setState;
              return BarcodeScanner(
                camera: testCamera,
                zoomRatio: zoom,
                onScan: (_) {},
                onSettingsStart: () => setState(() => states.add(true)),
                onSettingsResult: (failures) {
                  expect(failures, isEmpty);
                  setState(() => states.add(false));
                },
              );
            },
          ),
        ),
      );
      await tester.pump();
      expect(states, [true, false]);
      await tester.tap(find.byType(ScannerOverlay));
      await tester.pump();
      expect(states, [true, false]);
      final pending = Completer<void>();
      harness.handler = (call) async {
        if (call.method == 'updateCameraSettings') await pending.future;
        return null;
      };
      update(() => zoom = 2);
      await tester.pump();
      expect(states, [true, false, true]);
      pending.complete();
      await tester.pump();
      await tester.pump();
      expect(states, [true, false, true, false]);
      await close(tester);
    });

    testWidgets('changed error callback receives a typed control failure once', (tester) async {
      final first = <Object>[];
      final latest = <Object>[];
      await tester.pumpWidget(page(onError: first.add));
      await tester.pump();
      harness.handler = (call) async {
        if (call.method == 'updateCameraSettings') {
          throw PlatformException(code: '9', message: 'Failed to set camera zoom ratio to 2.0');
        }
        return null;
      };
      await tester.pumpWidget(page(zoom: 2, onError: latest.add));
      await tester.pump();
      expect(first, isEmpty);
      expect(latest, hasLength(1));
      expect(latest.single, isA<CameraException>());
      expect((latest.single as CameraException).message, contains('zoom'));
      expect(harness.errors, isEmpty);
      await close(tester);
    });

    testWidgets('validation errors allow parent replacement without setState during build', (tester) async {
      final errors = <Object>[];
      var broken = false;
      await tester.pumpWidget(
        MaterialApp(
          home: StatefulBuilder(
            builder: (context, setState) {
              if (broken) return const Text('Scanner failed');
              return BarcodeScanner(
                camera: testCamera,
                zoomRatio: 0,
                onScan: (_) {},
                onSettingsResult: (failures) {
                  errors.addAll(failures);
                  setState(() => broken = true);
                },
              );
            },
          ),
        ),
      );
      await tester.pump();
      expect(errors, hasLength(1));
      expect(errors.single, isA<ZoomOutOfRange>());
      expect(find.text('Scanner failed'), findsOneWidget);
      expect(harness.methods, contains('capture'));
      expect(harness.errors, isEmpty);
      await close(tester);
    });

    for (final method in ['capture', 'focus', 'pauseCameraMethod']) {
      testWidgets('$method failure reaches only this widget onError once', (tester) async {
        final errors = <Object>[];
        harness.handler = (call) async {
          if (call.method == method) throw PlatformException(code: method);
          return null;
        };
        await tester.pumpWidget(page(onError: errors.add));
        await tester.pump();
        if (method == 'focus') {
          await tester.tap(find.byType(ScannerOverlay));
          await tester.pump();
        } else if (method == 'pauseCameraMethod') {
          tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
          await tester.pump();
        }
        expect(errors, hasLength(1));
        expect((errors.single as PlatformException).code, method);
        expect(harness.errors, isEmpty);
        harness.handler = null;
        await close(tester);
        if (method == 'pauseCameraMethod') {
          tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
        }
      });
    }

    testWidgets('disposed scanner ignores a late camera startup error', (tester) async {
      final errors = <Object>[];
      final start = Completer<void>();
      harness.handler = (call) async {
        if (call.method == 'capture') await start.future;
        return null;
      };
      await tester.pumpWidget(page(onError: errors.add));
      await tester.pump();
      await tester.pumpWidget(const SizedBox());
      start.completeError(PlatformException(code: 'late'));
      await tester.pump();
      expect(errors, isEmpty);
      expect(harness.errors, isEmpty);
      await close(tester);
    });

    testWidgets('pending startup applies only the latest widget settings', (tester) async {
      final start = Completer<void>();
      harness.handler = (call) async {
        if (call.method == 'capture') await start.future;
        return null;
      };
      await tester.pumpWidget(page());
      await tester.pump();
      await tester.pumpWidget(page(zoom: 2, scanning: true, delay: 100));
      await tester.pumpWidget(page(zoom: 4, scanning: false, delay: 250));
      start.complete();
      await tester.pump();
      final zoom = harness.calls.singleWhere((call) => call.method == 'updateCameraSettings');
      expect((zoom.arguments as Map)['zoomRatio'], 4.0);
      expect(harness.methods, isNot(contains('startScan')));
      expect(harness.methods.where((method) => method == 'capture'), hasLength(1));
      await close(tester);
    });

    testWidgets('invalid delay does not block zoom and flash', (tester) async {
      final errors = <Object>[];
      await tester.pumpWidget(page(zoom: 2, onSettingsResult: errors.addAll));
      await tester.pump();
      harness.calls.clear();
      await tester.pumpWidget(page(zoom: 3, flash: true, delay: -1, onSettingsResult: errors.addAll));
      await tester.pump();
      expect(errors.single, isA<InvalidScanDelay>());
      expect(harness.calls.single.arguments, containsPair('zoomRatio', 3.0));
      await tester.pumpWidget(page(zoom: 3, flash: true, delay: 100, onSettingsResult: errors.addAll));
      await tester.pump();
      expect(harness.methods, ['updateCameraSettings']);
      expect(harness.methods, isNot(contains('setScanDelay')));
      expect(harness.methods, isNot(contains('capture')));
      await close(tester);
    });

    testWidgets('invalid input keeps the accepted crop, live preview and recognition indicator', (tester) async {
      const crop = CropRect.symmetric(horizontal: .25);
      final errors = <Object>[];
      await tester.pumpWidget(page(crop: crop, scanning: true, onSettingsResult: errors.addAll));
      await tester.pump();

      await tester.pumpWidget(page(crop: const CropRect.all(.5), scanning: true, delay: -1, onSettingsResult: errors.addAll));
      await tester.pump();

      final overlay = tester.widget<ScannerOverlay>(find.byType(ScannerOverlay));
      expect(errors, [isA<InvalidCropRect>(), isA<InvalidScanDelay>()]);
      expect(overlay.crop, same(crop));
      expect(overlay.scanning, isTrue);
      expect(overlay.focusEnabled, isTrue);
      expect(tester.widget<CameraPreview>(find.byType(CameraPreview)).paused, isFalse);
      await close(tester);
    });

    testWidgets('a failed capture leaves the scanning indicator and focus disabled', (tester) async {
      final errors = <Object>[];
      harness.handler = (call) async {
        if (call.method == 'capture') throw PlatformException(code: 'camera');
        return null;
      };
      await tester.pumpWidget(page(scanning: true, onError: errors.add));
      await tester.pump();

      final overlay = tester.widget<ScannerOverlay>(find.byType(ScannerOverlay));
      expect(errors, hasLength(1));
      expect(overlay.scanning, isFalse);
      expect(overlay.focusEnabled, isFalse);
      expect(tester.widget<CameraPreview>(find.byType(CameraPreview)).paused, isTrue);
      await close(tester);
    });

    testWidgets('rebuilding with the same NaN settings reports one error and starts once', (tester) async {
      final errors = <Object>[];
      for (var i = 0; i < 3; i++) {
        await tester.pumpWidget(page(zoom: double.nan, onSettingsResult: errors.addAll));
      }
      expect(errors, [isA<ZoomOutOfRange>()]);
      expect(harness.methods.where((m) => m == 'capture'), hasLength(1));
      await close(tester);
    });

    testWidgets('a native zoom rejection restores the confirmed value across visibility changes', (tester) async {
      final errors = <Object>[];
      harness.handler = (call) async {
        if (call.method == 'capture' && (call.arguments as Map)['configuration']['zoomRatio'] == 20) throw PlatformException(code: '6');
        return null;
      };
      await tester.pumpWidget(page(zoom: 20, onSettingsResult: errors.addAll));
      await tester.pump();
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
      await tester.pump();
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await tester.pump();
      expect(errors, [isA<ZoomRejected>()]);
      expect(harness.methods.where((method) => method == 'capture'), hasLength(3));

      harness.handler = null;
      await tester.pumpWidget(page(zoom: 2, onError: errors.add));
      await tester.pump();
      expect(harness.methods.last, 'updateCameraSettings');
      await close(tester);
    });

    testWidgets('correcting invalid initial settings to defaults reuses the existing capture', (tester) async {
      final errors = <Object>[];
      await tester.pumpWidget(page(zoom: 0, onSettingsResult: errors.addAll));
      await tester.pump();
      expect(errors, hasLength(1));
      expect(harness.methods, contains('capture'));
      await tester.pumpWidget(page(onSettingsResult: errors.addAll));
      await tester.pump();
      expect(harness.methods.where((m) => m == 'capture'), hasLength(1));
      await close(tester);
    });

    testWidgets('a new scan callback replaces the old one without recapturing', (tester) async {
      final oldScans = <Barcode>[];
      final newScans = <Barcode>[];
      await tester.pumpWidget(page(scanning: true, onScan: oldScans.add));
      await tester.pump();
      harness.calls.clear();
      await tester.pumpWidget(page(scanning: true, onScan: newScans.add));
      await harness.event(harness.leases.keys.single, 'updated callback');
      expect(oldScans, isEmpty);
      expect(newScans.single.rawValue, 'updated callback');
      expect(harness.calls, isEmpty);
      await close(tester);
    });

    testWidgets('a selected group can pin its main lens without querying cameras', (tester) async {
      const group = Camera(
        id: 'group',
        position: CameraPosition.back,
        lenses: [Camera(id: 'main', position: CameraPosition.back), Camera(id: 'tele', position: CameraPosition.back)],
      );
      Map selected() {
        final call = harness.calls.lastWhere((call) => call.method == 'capture');
        return (call.arguments as Map)['configuration']['camera'] as Map;
      }

      await tester.pumpWidget(page(camera: group));
      await tester.pump();
      expect(selected(), group.selection);
      expect(selected()['isLogical'], true);
      await tester.pumpWidget(page(camera: group, allowLensSwitching: false));
      await tester.pump();
      expect(selected(), group.mainLens.selection);
      await tester.pumpWidget(page(camera: group));
      await tester.pump();
      expect(selected(), group.selection);
      await tester.pumpWidget(page(camera: group.lenses.last));
      await tester.pump();
      expect(selected()['id'], 'tele');
      expect(harness.methods, isNot(contains('getAvailableCameras')));
      harness.calls.clear();
      await tester.pumpWidget(page(camera: group.lenses.last, allowLensSwitching: false));
      await tester.pump();
      expect(harness.methods, isNot(contains('capture')));
      await close(tester);
    });

    testWidgets('disabling lens switching on a single camera keeps the capture', (tester) async {
      await tester.pumpWidget(page());
      await tester.pump();
      await tester.pumpWidget(page(allowLensSwitching: false));
      await tester.pump();
      expect(harness.methods.where((method) => method == 'capture'), hasLength(1));
      await close(tester);
    });

    testWidgets('switching cameras refreshes focus without rebuilding the preview on acknowledgement', (tester) async {
      await tester.pumpWidget(page());
      await tester.pump();
      final lease = harness.leases.values.single;
      final switched = Completer<void>();
      harness.handler = (call) async {
        if (call.method == 'capture') await switched.future;
        return null;
      };

      const front = Camera(id: 'front', position: CameraPosition.front);
      await tester.pumpWidget(page(camera: front));
      await tester.pump();
      expect(find.byType(ScannerFocus), findsOneWidget);
      final preview = tester.widget<CameraPreview>(find.byType(CameraPreview));

      switched.complete();
      await tester.pump();
      await tester.pump();
      expect(harness.leases.values.single, lease);
      expect(find.byType(ScannerFocus), findsNothing);
      final updatedPreview = tester.widget<CameraPreview>(find.byType(CameraPreview));
      await close(tester);
      expect(updatedPreview, same(preview));
    });

    testWidgets('unsupported torch reports each enable request once and keeps scanning', (tester) async {
      const front = Camera(id: 'front', position: CameraPosition.front);
      final errors = <Object>[];
      final values = <Barcode>[];
      Widget scanner(bool flash) => page(camera: front, flash: flash, scanning: true, onSettingsResult: errors.addAll, onScan: values.add);

      await tester.pumpWidget(scanner(true));
      await tester.pump();
      final args = harness.calls.singleWhere((call) => call.method == 'capture').arguments as Map;
      expect(args['configuration']['torchEnabled'], false);
      expect(errors.single, isA<FlashUnsupported>().having((error) => error.actual, 'actual', false));

      await tester.pumpWidget(scanner(true));
      await tester.pumpWidget(scanner(false));
      expect(errors, hasLength(1));
      await tester.pumpWidget(scanner(true));
      await tester.pump();
      expect(errors, [isA<FlashUnsupported>(), isA<FlashUnsupported>()]);
      expect(harness.methods, isNot(contains('updateCameraSettings')));
      await harness.event(harness.leases.keys.single, 'still scanning');
      expect(values.single.rawValue, 'still scanning');
      await close(tester);
    });

    testWidgets('a failed focus gesture leaves scanning active without error or settings callbacks', (tester) async {
      final events = <Object>[];
      final values = <Barcode>[];
      await tester.pumpWidget(
        page(
          scanning: true,
          onScan: values.add,
          onError: events.add,
          onSettingsStart: () => events.add('start'),
          onSettingsResult: events.add,
        ),
      );
      await tester.pump();
      events.clear();
      harness.calls.clear();
      harness.handler = (call) async {
        if (call.method == 'focus') throw PlatformException(code: '9', message: 'Focus failed');
        return null;
      };

      await tester.tap(find.byType(ScannerOverlay));
      await tester.pump();
      expect(harness.methods, ['focus']);
      expect(events, isEmpty);
      await harness.event(harness.leases.keys.single, 'still scanning');
      expect(values.single.rawValue, 'still scanning');
      await close(tester);
    });

    testWidgets('a camera without point focus disables gestures and feedback without errors', (tester) async {
      const front = Camera(id: 'front', position: CameraPosition.front);
      final errors = <Object>[];
      await tester.pumpWidget(page(camera: front, scanning: true, onError: errors.add));
      await tester.pump();
      expect(tester.widget<ScannerOverlay>(find.byType(ScannerOverlay)).onFocus, isNull);
      await tester.tap(find.byType(ScannerOverlay));
      await tester.longPress(find.byType(ScannerOverlay));
      await tester.pump();
      expect(find.byType(ScannerFocus), findsNothing);
      expect(harness.methods, isNot(contains('focus')));
      expect(errors, isEmpty);
      await tester.pumpWidget(page(scanning: true, onError: errors.add));
      await tester.pump();
      expect(find.byType(ScannerFocus), findsOneWidget);
      await close(tester);
    });

    testWidgets('Android lens changes travel through capture', (tester) async {
      debugDefaultTargetPlatformOverride = TargetPlatform.android;
      const rear = Camera(position: CameraPosition.back, id: '2');
      await tester.pumpWidget(page(camera: rear));
      await tester.pump();
      final lease = harness.leases.values.single;
      Map captureSettings() {
        final args = harness.calls.singleWhere((call) => call.method == 'capture').arguments as Map;
        expect(args['captureId'], lease);
        return args['configuration'] as Map;
      }

      expect(captureSettings()['camera'], {'position': 1, 'id': '2', 'type': 6, 'isLogical': false});
      harness.calls.clear();
      await tester.pumpWidget(page(camera: Camera.fromJson(rear.toJson())));
      await tester.pump();
      expect(harness.methods, isNot(contains('capture')));
      await tester.pumpWidget(page(camera: const Camera(position: CameraPosition.back, id: '3')));
      await tester.pump();
      expect(captureSettings()['camera'], containsPair('id', '3'));
      harness.calls.clear();
      await tester.pumpWidget(page(camera: const Camera(position: CameraPosition.front, id: '1')));
      await tester.pump();
      expect(captureSettings()['camera'], {'position': 2, 'id': '1', 'type': 6, 'isLogical': false});
      harness.calls.clear();
      await tester.pumpWidget(page());
      await tester.pump();
      expect(captureSettings()['camera'], containsPair('id', testCamera.id));
      await close(tester);
      debugDefaultTargetPlatformOverride = null;
    });

    testWidgets('iOS can switch from front to rear on the same lease', (tester) async {
      debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
      await tester.pumpWidget(page(camera: const Camera(id: 'front-wide', position: CameraPosition.front, type: CameraType.wideAngle)));
      await tester.pump();
      final lease = harness.leases.values.single;
      harness.calls.clear();
      await tester.pumpWidget(page());
      await tester.pump();
      final resume = harness.calls.singleWhere((call) => call.method == 'capture');
      expect(((resume.arguments as Map)['configuration'] as Map)['camera'], containsPair('id', testCamera.id));
      expect(harness.calls.single.arguments, containsPair('captureId', lease));
      await close(tester);
      debugDefaultTargetPlatformOverride = null;
    });

    testWidgets('failed registration reports once and a new session can start', (tester) async {
      final errors = <Object>[];
      final closed = ScannerRuntime(MlKitChannel());
      await closed.dispose();
      ScannerRuntime.instance = closed;
      harness.calls.clear();

      await tester.pumpWidget(page(key: const ValueKey(0), onError: errors.add));
      await tester.pumpWidget(page(key: const ValueKey(0), zoom: 2, onError: errors.add));
      expect(errors, [isA<StateError>()]);
      expect(harness.errors, isEmpty);
      expect(harness.calls, isEmpty);
      expect(blackPlaceholder, findsOneWidget);

      ScannerRuntime.instance = harness.runtime;
      await tester.pumpWidget(page(key: const ValueKey(1), zoom: 2, onError: errors.add));
      await tester.pump();
      final capture = harness.calls.singleWhere((call) => call.method == 'capture');
      expect((capture.arguments as Map)['configuration'], containsPair('zoomRatio', 2.0));
      expect(errors, hasLength(1));
      expect(harness.errors, isEmpty);
      await close(tester);
    });

    testWidgets('unchanged rebuild after startup failure does not retry automatically', (tester) async {
      final errors = <Object>[];
      harness.handler = (call) async {
        if (call.method == 'capture') {
          throw PlatformException(code: 'camera');
        }
        return null;
      };
      await tester.pumpWidget(page(onError: errors.add));
      await tester.pump();
      expect(errors, hasLength(1));
      harness.calls.clear();
      await tester.pumpWidget(page(onError: errors.add));
      await tester.pump();
      expect(harness.calls, isEmpty);
      expect(errors, hasLength(1));
      await close(tester);
    });

    testWidgets('changing the key retries startup after an error with the current settings', (tester) async {
      final errors = <Object>[];
      final values = <Barcode>[];
      harness.handler = (call) async {
        if (call.method == 'capture') throw PlatformException(code: 'camera');
        return null;
      };
      await tester.pumpWidget(page(key: const ValueKey(0), onError: errors.add));
      await tester.pump();
      expect(errors, hasLength(1));
      harness.handler = null;
      harness.calls.clear();

      await tester.pumpWidget(
        page(key: const ValueKey(1), zoom: 2, flash: true, scanning: true, delay: 150, onError: errors.add, onScan: values.add),
      );
      await tester.pump();

      final capture = harness.calls.singleWhere((call) => call.method == 'capture');
      expect((capture.arguments as Map)['configuration'], allOf(containsPair('zoomRatio', 2.0), containsPair('torchEnabled', true)));
      expect(capture.arguments, containsPair('delay', 150));
      await harness.event(harness.leases.keys.last, 'recovered');
      await tester.pump();
      expect(values.map((value) => value.rawValue), ['recovered']);
      expect(errors, hasLength(1));
      expect(harness.errors, isEmpty);
      await close(tester);
    });

    testWidgets('equal keys preserve the session when settings change', (tester) async {
      await tester.pumpWidget(page(key: ValueKey('test-session')));
      await tester.pump();
      harness.calls.clear();

      await tester.pumpWidget(page(key: ValueKey('test-session'), zoom: 2));
      await tester.pump();

      expect(harness.methods, ['updateCameraSettings']);
      expect(harness.calls.single.arguments, containsPair('zoomRatio', 2.0));
      await close(tester);
    });

    testWidgets('a new session applies corrected zoom incrementally', (tester) async {
      final errors = <Object>[];
      await tester.pumpWidget(page(key: const ValueKey(0), zoom: 2));
      await tester.pump();
      harness.calls.clear();

      await tester.pumpWidget(page(key: const ValueKey(1), zoom: 0, onSettingsResult: errors.addAll));
      await tester.pump();

      expect(errors, [isA<ZoomOutOfRange>()]);
      expect(harness.methods, contains('capture'));

      await tester.pumpWidget(page(key: const ValueKey(1), zoom: 3, onSettingsResult: errors.addAll));
      await tester.pump();

      final capture = harness.calls.singleWhere((call) => call.method == 'capture');
      expect((capture.arguments as Map)['configuration'], containsPair('zoomRatio', 1.0));
      expect(harness.calls.last.arguments, containsPair('zoomRatio', 3.0));
      expect(errors, hasLength(1));
      expect(harness.errors, isEmpty);
      await close(tester);
    });

    for (final wasPaused in [false, true]) {
      testWidgets('a new key starts paused without the previous ${wasPaused ? 'frozen' : 'live'} frame', (tester) async {
        await tester.pumpWidget(page(key: const ValueKey(0)));
        await tester.pump();
        await harness.send(
          MethodCall('onPreviewState', {
            'subscriptionId': harness.previewId,
            'description': {'textureId': 77, 'width': 1280, 'height': 720, 'rotationDegrees': 0, 'mirrored': false, 'state': 'streaming'},
          }),
        );
        await tester.pump();
        expect(find.byType(Texture), findsOneWidget);
        if (wasPaused) {
          await tester.pumpWidget(page(key: const ValueKey(0), paused: true));
          await tester.pump();
          expect(find.byType(RawImage), findsOneWidget);
        }
        harness.calls.clear();

        await tester.pumpWidget(page(key: const ValueKey(1), paused: true));
        await tester.pumpWidget(page(key: const ValueKey(1), paused: true, zoom: 3));
        await tester.pump();

        expect(find.byType(RawImage), findsNothing);
        expect(find.byType(Texture), findsNothing);
        expect(blackPlaceholder, findsOneWidget);
        expect(harness.methods, ['release']);

        await tester.pumpWidget(page(key: const ValueKey(1), zoom: 3));
        await tester.pump();

        final capture = harness.calls.singleWhere((call) => call.method == 'capture');
        expect((capture.arguments as Map)['configuration'], containsPair('zoomRatio', 3.0));
        expect(harness.errors, isEmpty);
        await close(tester);
      });
    }

    testWidgets('changing the key drops events from previous sessions, including a null key', (tester) async {
      final values = <Barcode>[];
      for (final key in const [null, ValueKey('test-session'), null]) {
        await tester.pumpWidget(page(key: key, scanning: true, onScan: values.add));
        await tester.pump();
      }

      final viewIds = harness.leases.keys.toList();
      expect(viewIds, hasLength(3));
      await harness.event(viewIds[0], 'stale-first');
      await harness.event(viewIds[1], 'stale-second');
      await harness.event(viewIds[2], 'current');
      await tester.pump();

      expect(values.map((value) => value.rawValue), ['current']);
      expect(harness.errors, isEmpty);
      await close(tester);
    });

    testWidgets('a new session starts before the previous one finishes and ignores its late error', (tester) async {
      final start = Completer<void>();
      final errors = <Object>[];
      harness.handler = (call) async {
        if (call.method == 'capture') await start.future;
        return null;
      };
      await tester.pumpWidget(page(key: const ValueKey(0), onError: errors.add));
      await tester.pump();
      harness.handler = null;
      harness.calls.clear();

      await tester.pumpWidget(page(key: const ValueKey(1), onError: errors.add));
      await tester.pump();
      expect(harness.methods.where((method) => method == 'capture'), hasLength(1));
      start.completeError(PlatformException(code: 'late'));
      await tester.pump();

      expect(errors, isEmpty);
      expect(harness.errors, isEmpty);
      await close(tester);
    });

    testWidgets('missing error callback preserves Flutter error reporting', (tester) async {
      await tester.pumpWidget(page());
      await tester.pump();
      harness.handler = (call) async {
        if (call.method == 'updateCameraSettings') throw PlatformException(code: 'torch');
        return null;
      };
      await tester.pumpWidget(page(flash: true));
      await tester.pump();
      expect((tester.takeException() as PlatformException).code, 'torch');
      expect(tester.takeException(), isNull);
      await close(tester);
    });
  });

  group('error delivery', () {
    late RuntimeHarness harness;
    setUp(() => harness = RuntimeHarness());
    tearDown(() => harness.dispose());

    Future<void> close(WidgetTester tester) async {
      await tester.pumpWidget(const SizedBox());
      await tester.pump(const Duration(milliseconds: 300));
      await harness.dispose();
    }

    testWidgets('failed pause belongs to A while B waits to capture', (tester) async {
      final errorsA = <Object>[];
      final errorsB = <Object>[];
      final pause = Completer<void>();
      var visibleA = true;
      var visibleB = false;
      late StateSetter update;
      harness.handler = (call) async {
        if (call.method == 'pauseCameraMethod') await pause.future;
        return null;
      };
      await tester.pumpWidget(
        MaterialApp(
          home: StatefulBuilder(
            builder: (context, setState) {
              update = setState;
              return Row(
                children: [
                  Expanded(
                    child: TickerMode(enabled: visibleA, child: BarcodeScanner(camera: testCamera, onScan: (_) {}, onError: errorsA.add)),
                  ),
                  Expanded(
                    child: TickerMode(enabled: visibleB, child: BarcodeScanner(camera: testCamera, onScan: (_) {}, onError: errorsB.add)),
                  ),
                ],
              );
            },
          ),
        ),
      );
      await tester.pump();
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
      await tester.pump();
      expect(harness.methods.where((method) => method == 'pauseCameraMethod'), hasLength(1));
      update(() {
        visibleA = false;
        visibleB = true;
      });
      await tester.pump();
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await tester.pump();
      expect(harness.methods.where((method) => method == 'capture'), hasLength(1));

      pause.completeError(PlatformException(code: 'pause-A'));
      await tester.pump();
      expect(errorsA, hasLength(1));
      expect((errorsA.single as PlatformException).code, 'pause-A');
      expect(errorsB, isEmpty);
      expect(harness.errors, isEmpty);
      expect(harness.methods.where((method) => method == 'capture'), hasLength(2));
      await close(tester);
    });

    testWidgets('focus and settings sharing a failing drain report once', (tester) async {
      final errors = <Object>[];
      final zoom = Completer<void>();
      Widget page(double value) =>
          MaterialApp(home: BarcodeScanner(camera: testCamera, zoomRatio: value, onScan: (_) {}, onError: errors.add));
      await tester.pumpWidget(page(1));
      await tester.pump();
      harness.handler = (call) async {
        if (call.method == 'updateCameraSettings') await zoom.future;
        return null;
      };
      await tester.pumpWidget(page(2));
      await tester.pump();
      await tester.tap(find.byType(ScannerOverlay));
      await tester.pump();
      zoom.completeError(PlatformException(code: '9', message: 'Failed to set camera zoom ratio to 2.0'));
      await tester.pump();
      expect(errors, hasLength(1));
      expect(errors.single, isA<CameraException>());
      expect(harness.errors, isEmpty);
      await close(tester);
    });

    testWidgets('active initial scan delivers results before start reply', (tester) async {
      final results = <Barcode>[];
      final startScan = Completer<void>();
      harness.handler = (call) async {
        if (call.method == 'capture') await startScan.future;
        return null;
      };
      await tester.pumpWidget(MaterialApp(home: BarcodeScanner(camera: testCamera, scanning: true, onScan: results.add)));
      await tester.pump();
      expect(harness.methods, contains('capture'));
      await harness.event(harness.leases.keys.single, 'first');
      startScan.complete();
      await tester.pump();
      expect(results.map((barcode) => barcode.rawValue), ['first']);
      await close(tester);
    });
  });

  group('modal routes', () {
    late RuntimeHarness harness;
    setUp(() => harness = RuntimeHarness());
    tearDown(() => harness.dispose());

    Future<void> close(WidgetTester tester) async {
      await tester.pumpWidget(const SizedBox());
      await tester.pump(const Duration(milliseconds: 300));
      await harness.dispose();
    }

    testWidgets('a successful route pop cancels recognition before its exit frame', (tester) async {
      final navigator = GlobalKey<NavigatorState>();
      final values = <Barcode>[];
      await tester.pumpWidget(MaterialApp(navigatorKey: navigator, home: const Scaffold(body: Text('Document'))));
      unawaited(
        navigator.currentState!.push(
          PageRouteBuilder<void>(
            reverseTransitionDuration: const Duration(milliseconds: 350),
            pageBuilder: (_, _, _) => BarcodeScanner(camera: testCamera, scanning: true, onScan: values.add),
          ),
        ),
      );
      await tester.pumpAndSettle();
      final viewId = harness.leases.keys.single;
      harness.calls.clear();

      navigator.currentState!.pop();
      await tester.idle();
      await harness.event(viewId, 'queued after pop');

      expect(harness.methods.where((method) => method == 'cancelScan'), hasLength(1));
      expect(harness.methods, isNot(contains('release')));
      expect(values, isEmpty);
      await tester.pumpAndSettle();
      await close(tester);
    });

    testWidgets('delay dropdown pauses recognition without replacing the camera session', (tester) async {
      var delay = 0;
      final values = <Barcode>[];
      await tester.pumpWidget(
        MaterialApp(
          home: StatefulBuilder(
            builder:
                (context, setState) => Scaffold(
                  body: BarcodeScanner(
                    camera: testCamera,
                    onScan: values.add,
                    scanning: true,
                    zoomRatio: 2,
                    flashEnabled: true,
                    scanDelay: delay,
                  ),
                  floatingActionButton: PopupMenuButton<int>(
                    tooltip: 'Delay',
                    onSelected: (value) => setState(() => delay = value),
                    itemBuilder: (_) => [const PopupMenuItem(value: 200, child: Text('200 ms'))],
                  ),
                ),
          ),
        ),
      );
      await tester.pump();
      final viewId = harness.leases.keys.single;
      final lease = harness.leases[viewId];
      harness.calls.clear();

      await tester.tap(find.byTooltip('Delay'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 600));
      await tester.pump();
      expect(harness.methods, contains('cancelScan'));
      expect(harness.methods, isNot(contains('pauseCameraMethod')));
      expect(harness.methods, isNot(contains('release')));
      await harness.event(viewId, 'behind dropdown');
      expect(values, isEmpty);

      await tester.tap(find.text('200 ms'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 600));
      await tester.pump();
      expect(harness.calls.singleWhere((call) => call.method == 'startScan').arguments, containsPair('delay', 200));
      expect(harness.methods, isNot(contains('setScanDelay')));
      expect(harness.methods, isNot(contains('capture')));
      expect(harness.methods, isNot(contains('updateCameraSettings')));
      expect(harness.leases[viewId], lease);
      await harness.event(viewId, 'after dropdown');
      expect(values.single.rawValue, 'after dropdown');
      await close(tester);
    });

    testWidgets('dialog scanner takes ownership and returns it to the page on close', (tester) async {
      final navigator = GlobalKey<NavigatorState>();
      final mainValues = <Barcode>[];
      final modalValues = <Barcode>[];
      late StateSetter rebuild;
      var mainZoom = 2.0;
      await tester.pumpWidget(
        MaterialApp(
          navigatorKey: navigator,
          home: StatefulBuilder(
            builder: (context, setState) {
              rebuild = setState;
              return Scaffold(body: BarcodeScanner(camera: testCamera, onScan: mainValues.add, scanning: true, zoomRatio: mainZoom));
            },
          ),
        ),
      );
      await tester.pump();
      final mainView = harness.leases.keys.single;
      final oldLease = harness.leases[mainView];
      harness.calls.clear();

      unawaited(
        showDialog<void>(
          context: navigator.currentContext!,
          builder:
              (_) => Dialog(
                child: SizedBox(
                  width: 250,
                  height: 300,
                  child: BarcodeScanner(camera: testCamera, onScan: modalValues.add, scanning: true, zoomRatio: 3),
                ),
              ),
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 600));
      await tester.pump();
      final modalView = harness.leases.keys.singleWhere((id) => id != mainView);
      expect(harness.methods, contains('capture'));
      expect(harness.methods, isNot(contains('pauseCameraMethod')));
      await harness.event(mainView, 'stale page', captureId: oldLease);
      await harness.event(modalView, 'in dialog');
      expect(mainValues, isEmpty);
      expect(modalValues.single.rawValue, 'in dialog');

      harness.calls.clear();
      rebuild(() => mainZoom = 4);
      await tester.pump();
      expect(harness.methods, isNot(contains('capture')));
      expect(harness.methods, isNot(contains('updateCameraSettings')));

      navigator.currentState!.pop();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 600));
      await tester.pump();
      final resume = harness.calls.singleWhere((call) => call.method == 'capture');
      expect((resume.arguments as Map)['captureId'], harness.leases[mainView]);
      expect((resume.arguments as Map)['configuration'], containsPair('zoomRatio', 4.0));
      expect(harness.methods, isNot(contains('pauseCameraMethod')));
      await harness.event(modalView, 'stale dialog');
      await harness.event(mainView, 'back on page');
      expect(mainValues.single.rawValue, 'back on page');
      expect(modalValues, hasLength(1));
      await close(tester);
    });

    testWidgets('stacked ordinary dialogs keep the session and scanning resumes only after both close', (tester) async {
      final navigator = GlobalKey<NavigatorState>();
      await tester.pumpWidget(
        MaterialApp(navigatorKey: navigator, home: Scaffold(body: BarcodeScanner(camera: testCamera, onScan: (_) {}, scanning: true))),
      );
      await tester.pump();
      harness.calls.clear();
      for (var i = 0; i < 2; i++) {
        unawaited(showDialog<void>(context: navigator.currentContext!, builder: (_) => const AlertDialog(content: Text('Modal'))));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 600));
        await tester.pump();
      }
      expect(harness.methods.where((method) => method == 'cancelScan'), hasLength(1));
      navigator.currentState!.pop();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 600));
      await tester.pump();
      expect(harness.methods, isNot(contains('startScan')));
      navigator.currentState!.pop();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 600));
      await tester.pump();
      expect(harness.methods.where((method) => method == 'startScan'), hasLength(1));
      expect(harness.methods, isNot(contains('release')));
      expect(harness.methods, isNot(contains('capture')));
      await close(tester);
    });

    testWidgets('opaque page without a scanner releases capture then expires resources', (tester) async {
      final navigator = GlobalKey<NavigatorState>();
      await tester.pumpWidget(
        MaterialApp(navigatorKey: navigator, home: Scaffold(body: BarcodeScanner(camera: testCamera, onScan: (_) {}, scanning: true))),
      );
      await tester.pump();
      harness.calls.clear();
      unawaited(navigator.currentState!.push(MaterialPageRoute<void>(builder: (_) => const Scaffold(body: Text('Another page')))));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 600));
      await tester.pump();
      expect(harness.methods, isNot(contains('pauseCameraMethod')));
      expect(harness.methods, contains('release'));
      expect(harness.methods, isNot(contains('disposeScanner')));
      await tester.pump(const Duration(milliseconds: 300));
      expect(harness.methods, contains('disposeScanner'));
      navigator.currentState!.pop();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 600));
      await tester.pump();
      expect(harness.methods, contains('capture'));
      await close(tester);
    });
  });

  group('background with a modal', () {
    late RuntimeHarness harness;
    setUp(() => harness = RuntimeHarness());
    tearDown(() => harness.dispose());

    Future<void> openPopup(WidgetTester tester, GlobalKey<NavigatorState> navigator) async {
      unawaited(showDialog<void>(context: navigator.currentContext!, builder: (_) => const AlertDialog(content: Text('Popup'))));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 600));
      await tester.pump();
    }

    Future<void> close(WidgetTester tester) async {
      await tester.pumpWidget(const SizedBox());
      await tester.pump(const Duration(milliseconds: 300));
      await harness.dispose();
    }

    testWidgets('returning to the app restores preview beneath an ordinary popup', (tester) async {
      final navigator = GlobalKey<NavigatorState>();
      final values = <Barcode>[];
      await tester.pumpWidget(
        MaterialApp(navigatorKey: navigator, home: Scaffold(body: BarcodeScanner(camera: testCamera, scanning: true, onScan: values.add))),
      );
      await tester.pump();
      final viewId = harness.leases.keys.single;
      await openPopup(tester, navigator);
      expect(harness.methods, contains('cancelScan'));

      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
      await tester.pump();
      expect(harness.methods, contains('pauseCameraMethod'));
      harness.calls.clear();
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await tester.pump();

      expect(find.text('Popup'), findsOneWidget);
      final resumes = harness.calls.where((call) => call.method == 'capture');
      expect(resumes, hasLength(1));
      expect((resumes.single.arguments as Map)['captureId'], harness.leases[viewId]);
      expect(((resumes.single.arguments as Map)['configuration'] as Map).keys, isNot(contains('scanEnabled')));
      expect(harness.methods, isNot(contains('startScan')));
      await harness.event(viewId, 'behind popup');
      expect(values, isEmpty);

      navigator.currentState!.pop();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 600));
      await tester.pump();
      expect(harness.methods, contains('capture'));
      await harness.event(viewId, 'after popup');
      expect(values.single.rawValue, 'after popup');
      await close(tester);
    });

    testWidgets('invalid settings cannot prevent a popup from stopping recognition', (tester) async {
      final navigator = GlobalKey<NavigatorState>();
      final values = <Barcode>[];
      final errors = <Object>[];
      var zoom = 1.0;
      late StateSetter update;
      await tester.pumpWidget(
        MaterialApp(
          navigatorKey: navigator,
          home: StatefulBuilder(
            builder: (context, setState) {
              update = setState;
              return Scaffold(
                body: BarcodeScanner(
                  camera: testCamera,
                  zoomRatio: zoom,
                  scanning: true,
                  onScan: values.add,
                  onSettingsResult: errors.addAll,
                ),
              );
            },
          ),
        ),
      );
      await tester.pump();
      final viewId = harness.leases.keys.single;
      update(() => zoom = 0);
      await tester.pump();
      expect(errors, contains(isA<ZoomOutOfRange>()));
      harness.calls.clear();

      await openPopup(tester, navigator);

      expect(harness.methods, contains('cancelScan'));
      expect(harness.methods, isNot(contains('pauseCameraMethod')));
      expect(harness.methods, isNot(contains('release')));
      await harness.event(viewId, 'behind popup');
      expect(values, isEmpty);
      expect(harness.errors, isEmpty);
      await close(tester);
    });
  });

  group('warm pause', () {
    late RuntimeHarness harness;
    setUp(() => harness = RuntimeHarness());
    tearDown(() => harness.dispose());

    Widget page({bool paused = false, bool scanning = true, bool preview = true, double zoom = 2, bool flash = true}) => MaterialApp(
      home: BarcodeScanner(
        camera: testCamera,
        cameraPaused: paused,
        previewEnabled: preview,
        scanning: scanning,
        zoomRatio: zoom,
        flashEnabled: flash,
        onScan: (_) {},
      ),
    );

    Future<void> showPreview(WidgetTester tester) async {
      await harness.send(
        MethodCall('onPreviewState', {
          'subscriptionId': harness.previewId,
          'description': {'textureId': 77, 'width': 1280, 'height': 720, 'rotationDegrees': 90, 'mirrored': false, 'state': 'streaming'},
        }),
      );
      await tester.pump();
    }

    Future<void> close(WidgetTester tester) async {
      await tester.pumpWidget(const SizedBox());
      await tester.pump(const Duration(milliseconds: 300));
      await harness.dispose();
    }

    testWidgets('returning to a paused page keeps its image without requesting frames before resume', (tester) async {
      final original = MLKitUtils.cameraShutdownDelay;
      addTearDown(() => MLKitUtils.cameraShutdownDelay = original);
      MLKitUtils.cameraShutdownDelay = const Duration(seconds: 1);
      final navigator = GlobalKey<NavigatorState>();
      late StateSetter updatePage;
      var paused = false;
      final results = <Barcode>[];
      await tester.pumpWidget(
        MaterialApp(
          navigatorKey: navigator,
          home: StatefulBuilder(
            builder: (context, setState) {
              updatePage = setState;
              return Scaffold(
                body: BarcodeScanner(camera: testCamera, cameraPaused: paused, scanning: true, zoomRatio: 3, onScan: results.add),
              );
            },
          ),
        ),
      );
      await tester.pump();
      await showPreview(tester);
      final firstView = harness.leases.keys.single;
      updatePage(() => paused = true);
      await tester.pump();
      await tester.pump();
      final pausedImage = tester.widget<RawImage>(find.byType(RawImage)).image;
      expect(pausedImage, isNotNull);
      unawaited(
        navigator.currentState!.push(
          MaterialPageRoute<void>(
            builder: (_) => Scaffold(body: BarcodeScanner(camera: testCamera, scanning: true, zoomRatio: 2, onScan: (_) {})),
          ),
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 600));
      await tester.pump();
      harness.calls.clear();

      navigator.currentState!.pop();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 600));
      await tester.pump();
      expect(harness.methods, isNot(contains('pauseCameraMethod')));
      expect(harness.methods, isNot(contains('capture')));
      expect(harness.methods, isNot(contains('startScan')));
      expect(blackPlaceholder, findsNothing);
      expect(tester.widget<RawImage>(find.byType(RawImage)).image, same(pausedImage));
      await harness.event(firstView, 'paused result');
      expect(results, isEmpty);
      final returnedLease = harness.leases[firstView];
      harness.calls.clear();

      updatePage(() => paused = false);
      await tester.pump();
      final capture = harness.calls.singleWhere((call) => call.method == 'capture');
      expect(capture.arguments['configuration'], containsPair('zoomRatio', 3.0));
      expect(harness.leases[firstView], isNot(returnedLease));
      await showPreview(tester);
      expect(tester.widget<Texture>(find.byType(Texture)).freeze, isFalse);
      expect(blackPlaceholder, findsNothing);
      await harness.event(firstView, 'resumed result');
      expect(results.single.rawValue, 'resumed result');
      await close(tester);
    });

    for (final scanning in [false, true]) {
      testWidgets('disabling preview discards the frame and waits for fresh pixels on return (scanning $scanning)', (tester) async {
        await tester.pumpWidget(page(scanning: scanning));
        await tester.pump();
        await showPreview(tester);
        final old = harness.previewId;
        harness.calls.clear();

        await tester.pumpWidget(page(scanning: scanning, preview: false));
        await tester.pump();
        expect(find.byType(Texture), findsNothing);
        expect(find.byType(RawImage), findsNothing);
        if (!scanning) {
          expect(harness.calls.first.arguments, containsPair('retainPreview', false));
        } else {
          expect(harness.methods, isNot(contains('pauseCameraMethod')));
        }

        await tester.pumpWidget(page(scanning: scanning));
        await tester.pump();
        expect(harness.previewId, isNot(old));
        await harness.send(
          MethodCall('onPreviewState', {
            'subscriptionId': old,
            'description': {'textureId': 77, 'width': 1280, 'height': 720, 'rotationDegrees': 90, 'mirrored': false, 'state': 'streaming'},
          }),
        );
        await tester.pump();
        expect(blackPlaceholder, findsOneWidget);
        expect(find.byType(Texture), findsNothing);
        expect(find.byType(RawImage), findsNothing);
        await showPreview(tester);
        expect(find.byType(Texture), findsOneWidget);
        await close(tester);
      });
    }

    testWidgets('manual pause keeps a snapshot and resumes on the same native texture', (tester) async {
      await tester.pumpWidget(page());
      await tester.pump();
      await showPreview(tester);
      final subscription = harness.previewId;
      harness.calls.clear();

      await tester.pumpWidget(page(paused: true));
      await tester.pump();
      expect(find.byType(RawImage), findsOneWidget);
      expect(harness.methods, ['pauseCameraMethod', 'unsubscribePreview']);
      expect(harness.calls.first.arguments, containsPair('retainPreview', true));
      expect(blackPlaceholder, findsNothing);
      await showPreview(tester);
      expect(find.byType(RawImage), findsOneWidget);

      await tester.pumpWidget(page());
      await tester.pump();
      expect(harness.previewId, isNot(subscription));
      expect(find.byType(RawImage), findsOneWidget);
      await showPreview(tester);
      final texture = tester.widget<Texture>(find.byType(Texture));
      expect(texture.freeze, isFalse);
      expect(texture.textureId, 77);
      expect(harness.methods, ['pauseCameraMethod', 'unsubscribePreview', 'subscribePreview', 'capture']);
      expect(blackPlaceholder, findsNothing);
      await close(tester);
    });

    testWidgets('long manual pause keeps its image until a fresh frame is available without disposal', (tester) async {
      await tester.pumpWidget(page());
      await tester.pump();
      await showPreview(tester);
      await tester.pumpWidget(page(paused: true));
      await tester.pump();
      final image = tester.widget<RawImage>(find.byType(RawImage)).image;
      expect(image, isNotNull);
      final activation = Completer<void>();
      harness.handler = (call) async {
        if (call.method == 'subscribePreview') return {'description': null};
        if (call.method == 'capture') await activation.future;
        return null;
      };
      harness.calls.clear();
      await tester.pump(const Duration(minutes: 10));
      await tester.pump();
      expect(harness.calls, isEmpty);
      expect(tester.widget<RawImage>(find.byType(RawImage)).image, same(image));
      await tester.pumpWidget(page(paused: true, zoom: 4, flash: false));
      expect(harness.methods, isNot(contains('capture')));
      await tester.pumpWidget(page(zoom: 4, flash: false));
      await tester.pump();
      expect(harness.methods, ['subscribePreview', 'capture']);
      final resume = harness.calls.singleWhere((call) => call.method == 'capture');
      expect((resume.arguments as Map)['configuration'], allOf(containsPair('zoomRatio', 4.0), containsPair('torchEnabled', false)));
      expect(tester.widget<RawImage>(find.byType(RawImage)).image, same(image));
      expect(blackPlaceholder, findsNothing);
      await harness.send(
        MethodCall('onPreviewState', {
          'subscriptionId': harness.previewId,
          'description': {'textureId': 88, 'width': 1280, 'height': 720, 'rotationDegrees': 90, 'mirrored': false, 'state': 'streaming'},
        }),
      );
      await tester.pump();
      expect(find.byType(RawImage), findsNothing);
      expect(tester.widget<Texture>(find.byType(Texture)).textureId, 88);
      activation.complete();
      await tester.pump();
      expect(harness.methods, contains('capture'));
      await close(tester);
    });

    testWidgets('paused control changes retain the original image until resume', (tester) async {
      await tester.pumpWidget(page());
      await tester.pump();
      await showPreview(tester);
      final lease = harness.leases.values.single;
      await tester.pumpWidget(page(paused: true));
      await tester.pump();
      final pausedImage = tester.widget<RawImage>(find.byType(RawImage)).image;
      expect(pausedImage, isNotNull);
      harness.calls.clear();

      await tester.pumpWidget(page(paused: true, zoom: 3, flash: false));
      await tester.pump();
      expect(harness.calls, isEmpty);
      expect(harness.leases.values.single, lease);
      await showPreview(tester);
      expect(tester.widget<RawImage>(find.byType(RawImage)).image, same(pausedImage));
      expect(blackPlaceholder, findsNothing);
      harness.calls.clear();

      await tester.pumpWidget(page(zoom: 3, flash: false));
      await tester.pump();
      expect(harness.calls.last.arguments['configuration'], containsPair('zoomRatio', 3.0));
      expect(harness.calls.last.arguments['configuration'], containsPair('torchEnabled', false));
      await showPreview(tester);
      expect(find.byType(RawImage), findsNothing);
      expect(tester.widget<Texture>(find.byType(Texture)).freeze, isFalse);
      expect(harness.methods, ['subscribePreview', 'capture']);
      expect(harness.leases.values.single, isNot(lease));
      await close(tester);
    });

    testWidgets('pause without recognition also stops preview frames', (tester) async {
      await tester.pumpWidget(page(scanning: false));
      await tester.pump();
      await showPreview(tester);
      harness.calls.clear();
      await tester.pumpWidget(page(paused: true, scanning: false));
      await tester.pump();
      expect(find.byType(RawImage), findsOneWidget);
      await tester.pumpWidget(page(scanning: false));
      await tester.pump();
      await showPreview(tester);
      expect(tester.widget<Texture>(find.byType(Texture)).freeze, isFalse);
      expect(harness.methods, ['pauseCameraMethod', 'unsubscribePreview', 'subscribePreview', 'capture']);
      await close(tester);
    });

    testWidgets('backgrounding a paused scanner releases ownership without stopping twice', (tester) async {
      await tester.pumpWidget(page());
      await tester.pump();
      await tester.pumpWidget(page(paused: true));
      await tester.pump();
      harness.calls.clear();
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
      await tester.pump();
      expect(harness.methods, isNot(contains('pauseCameraMethod')));
      expect(harness.methods, contains('release'));
      harness.calls.clear();
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await tester.pump();
      expect(harness.methods, isNot(contains('capture')));
      await tester.pumpWidget(page());
      await tester.pump();
      expect(harness.methods, contains('capture'));
      await close(tester);
    });

    testWidgets('pausing before the first frame keeps a black cover and stops the stream', (tester) async {
      final start = Completer<void>();
      harness.handler = (call) async {
        if (call.method == 'capture') await start.future;
        return null;
      };
      await tester.pumpWidget(page());
      await tester.pump();
      await tester.pumpWidget(page(paused: true));
      await tester.pump();
      start.complete();
      await tester.pump();
      await showPreview(tester);
      await tester.pump();
      expect(find.byType(RawImage), findsNothing);
      expect(blackPlaceholder, findsOneWidget);
      expect(harness.methods, contains('pauseCameraMethod'));
      expect(harness.methods, isNot(contains('startScan')));
      expect(harness.methods, isNot(contains('release')));
      await tester.pumpWidget(page());
      await tester.pump();
      expect(harness.methods.where((method) => method == 'capture'), hasLength(2));
      await close(tester);
    });
  });

  group('focus feedback', () {
    late RuntimeHarness harness;
    late StateSetter updateScanner;
    var cameraPaused = false;
    CropRect crop = const CropRect.only(top: -.1, bottom: .1);
    setUp(() => harness = RuntimeHarness());
    tearDown(() => harness.dispose());

    final overlay = find.byType(ScannerOverlay);
    Object painting(WidgetTester tester) => tester.renderObject(overlay);

    Future<void> mount(WidgetTester tester, {TargetPlatform platform = TargetPlatform.android, bool reduceMotion = false}) async {
      cameraPaused = false;
      crop = const CropRect.only(top: -.1, bottom: .1);
      await tester.pumpWidget(
        MaterialApp(
          theme: ThemeData(platform: platform),
          builder: (context, child) => MediaQuery(data: MediaQuery.of(context).copyWith(disableAnimations: reduceMotion), child: child!),
          home: Center(
            child: SizedBox(
              width: 300,
              height: 400,
              child: StatefulBuilder(
                builder: (context, setState) {
                  updateScanner = setState;
                  return BarcodeScanner(camera: testCamera, cropRect: crop, cameraPaused: cameraPaused, onScan: (_) {});
                },
              ),
            ),
          ),
        ),
      );
      await tester.pump();
    }

    Future<void> close(WidgetTester tester) async {
      await tester.pumpWidget(const SizedBox());
      await tester.pump(const Duration(milliseconds: 300));
      await harness.dispose();
    }

    testWidgets('locked focus circle fades away while the lock stays visible', (tester) async {
      await mount(tester);
      await tester.longPress(overlay);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 500));
      expect(painting(tester), paints..circle(x: 150, y: 160, color: Colors.white));
      await tester.pump(const Duration(milliseconds: 500));
      expect(painting(tester), isNot(paints..circle()));
      final focus = harness.calls.singleWhere((call) => call.method == 'focus');
      expect(focus.arguments, containsPair('locked', true));
      await close(tester);
    });

    testWidgets('another focus tap restarts the circle pulse before it finishes', (tester) async {
      await mount(tester);
      await tester.tap(overlay);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 250));
      expect(painting(tester), paints..circle(color: const Color(0x80ffffff)));
      await tester.tap(overlay);
      await tester.pump();
      expect(painting(tester), isNot(paints..circle()));
      await tester.pump(const Duration(milliseconds: 500));
      expect(painting(tester), paints..circle(color: Colors.white));
      await tester.pump(const Duration(milliseconds: 500));
      expect(painting(tester), isNot(paints..circle()));
      await close(tester);
    });

    for (final platform in [TargetPlatform.android, TargetPlatform.iOS]) {
      testWidgets('$platform lock fades in before flying to the corner', (tester) async {
        await mount(tester, platform: platform);
        const initialX = 74.0;
        const target = 19.2;
        await tester.longPress(overlay);
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 300));
        expect(
          painting(tester),
          paints
            ..circle(radius: 35)
            ..translate(x: initialX, y: 148)
            ..path(color: Colors.white),
        );
        await tester.pump(const Duration(milliseconds: 250));
        expect(painting(tester), paints..translate(x: (initialX + target) / 2, y: (148 + target) / 2));
        await tester.pump(const Duration(milliseconds: 250));
        expect(painting(tester), paints..translate(x: target, y: target));
        await close(tester);
      });
    }

    testWidgets('tap fades the corner lock out in 200ms and restores autofocus', (tester) async {
      await mount(tester);
      await tester.longPress(overlay);
      await tester.pump();
      await tester.pump(const Duration(seconds: 1));
      await tester.tap(overlay);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));
      expect(
        painting(tester),
        paints
          ..translate(x: 19.2, y: 19.2)
          ..path(color: const Color(0x80ffffff)),
      );
      await tester.pump(const Duration(milliseconds: 100));
      expect(painting(tester), isNot(paints..translate()));
      final focus = harness.calls.where((call) => call.method == 'focus');
      expect(focus.map((call) => (call.arguments as Map)['locked']), [true, false]);
      await close(tester);
    });

    testWidgets('repeated long press pulses the circle without moving the settled lock', (tester) async {
      await mount(tester);
      await tester.longPress(overlay);
      await tester.pump();
      await tester.pump(const Duration(seconds: 1));
      await tester.longPress(overlay);
      await tester.pump();
      expect(painting(tester), paints..translate(x: 19.2, y: 19.2));
      await tester.pump(const Duration(milliseconds: 500));
      expect(painting(tester), paints..circle(color: Colors.white));
      await tester.pump(const Duration(milliseconds: 500));
      expect(painting(tester), isNot(paints..circle()));
      await close(tester);
    });

    testWidgets('pause disables focus gestures until camera resume', (tester) async {
      final original = MLKitUtils.cameraShutdownDelay;
      addTearDown(() => MLKitUtils.cameraShutdownDelay = original);
      MLKitUtils.cameraShutdownDelay = const Duration(seconds: 1);
      await mount(tester);
      await tester.longPress(overlay);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 500));
      updateScanner(() => cameraPaused = true);
      await tester.pump();
      expect(tester.widget<ScannerOverlay>(overlay).focusEnabled, isFalse);
      final focusCalls = harness.methods.where((method) => method == 'focus').length;
      await tester.tap(overlay);
      await tester.pump();
      expect(harness.methods.where((method) => method == 'focus'), hasLength(focusCalls));
      updateScanner(() => cameraPaused = false);
      await tester.pump();
      await tester.pump();
      expect(tester.widget<ScannerOverlay>(overlay).focusEnabled, isTrue);
      await tester.tap(overlay);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 500));
      expect(painting(tester), paints..circle(color: Colors.white));
      await close(tester);
    });

    testWidgets('reduced motion places the lock in the corner without flight', (tester) async {
      await mount(tester, reduceMotion: true);
      await tester.longPress(overlay);
      await tester.pump();
      expect(painting(tester), paints..translate(x: 19.2, y: 19.2));
      expect(painting(tester), isNot(paints..circle()));
      await tester.tap(overlay);
      await tester.pump();
      expect(painting(tester), isNot(paints..translate()));
      await close(tester);
    });

    testWidgets('tap during lock flight fades at its current position', (tester) async {
      await mount(tester);
      await tester.longPress(overlay);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 550));
      await tester.tap(overlay);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));
      expect(
        painting(tester),
        paints
          ..translate(x: 46.6, y: 83.6)
          ..path(color: const Color(0x80ffffff)),
      );
      await tester.pump(const Duration(seconds: 1));
      expect(painting(tester), isNot(paints..translate()));
      expect(painting(tester), isNot(paints..circle()));
      await close(tester);
    });

    testWidgets('crop movement keeps the lock in the corner and moves focus feedback', (tester) async {
      await mount(tester);
      await tester.longPress(overlay);
      await tester.pump();
      await tester.pump(const Duration(seconds: 1));
      updateScanner(() => crop = const CropRect.fromLTRB(.1, .1, -.1, -.1));
      await tester.pump();
      expect(
        painting(tester),
        paints
          ..translate(x: 30, y: 40) // Visor follows the visible crop.
          ..translate(x: 19.2, y: 19.2), // Focus lock stays in the preview corner.
      );
      await tester.tap(overlay);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 500));
      expect(painting(tester), paints..circle(x: 180, y: 240, color: Colors.white));
      await close(tester);
    });

    testWidgets('backgrounding resets focus feedback before returning to the scanner', (tester) async {
      await mount(tester);
      await tester.longPress(overlay);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 500));
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
      await tester.pump();
      expect(painting(tester), isNot(paints..circle()));
      expect(painting(tester), isNot(paints..translate()));
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await tester.pump();
      expect(painting(tester), isNot(paints..translate()));
      await close(tester);
    });
  });
});
