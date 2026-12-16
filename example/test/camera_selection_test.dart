import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mlkit_scanner/mlkit_scanner.dart';
import 'package:mlkit_scanner_example/main.dart';

void main() {
  const channel = MethodChannel('mlkit_channel');
  late Completer<List<Map<String, Object>>> discovery;
  late List<String> captures;
  late int queries;

  List<Map<String, int>> rates(List<int> values) => [
    for (final value in values) {'min': value, 'max': value},
  ];

  Future<void> launch(WidgetTester tester) async {
    final messenger = tester.binding.defaultBinaryMessenger;
    discovery = Completer<List<Map<String, Object>>>();
    captures = [];
    queries = 0;
    messenger.setMockMethodCallHandler(channel, (call) async {
      if (call.method == 'getAvailableCameras') {
        queries++;
        return discovery.future;
      }
      if (call.method == 'subscribePreview') return {'description': null};
      if (call.method == 'capture') captures.add(call.arguments['configuration']['camera']['id'] as String);
      return null;
    });
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));

    await tester.pumpWidget(const MyApp());
    expect(find.byType(BarcodeScanner), findsNothing);
    expect(captures, isEmpty);
  }

  Future<void> close(WidgetTester tester) async {
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(MLKitUtils.cameraShutdownDelay);
  }

  testWidgets('related actions stay paired and framing controls stay together across screen widths', (tester) async {
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await launch(tester);
    discovery.complete([
      {
        'id': '0',
        'type': 6,
        'position': 1,
        'hasTorch': true,
        'maxZoomRatio': 10,
        'fpsRanges': rates([12, 15, 22, 30, 48]),
      },
    ]);
    await tester.pumpAndSettle();

    void expectPair(String left, String right) {
      final first = tester.getCenter(find.text(left));
      final second = tester.getCenter(find.text(right));
      expect(first.dy, closeTo(second.dy, 1));
      expect(first.dx, lessThan(second.dx));
    }

    for (final width in [320.0, 412.0, 800.0]) {
      await tester.binding.setSurfaceSize(Size(width, 800));
      await tester.pumpAndSettle();
      expectPair('Start scan', 'Cancel scan');
      expectPair('Pause camera', 'Resume camera');
      expectPair('Use full frame', 'Delay: 0 ms');
      if (width >= 412) expectPair('Flash: off', 'Preview');
      expect(tester.getCenter(find.text('Start scan')).dy, lessThan(tester.getCenter(find.text('Pause camera')).dy));
      expect(tester.getCenter(find.text('Pause camera')).dy, lessThan(tester.getCenter(find.text('Camera 0')).dy));
      final settings = find.widgetWithText(Card, 'Zoom');
      expect(find.descendant(of: settings, matching: find.text('Flash: off')), findsOneWidget);
      expect(find.descendant(of: settings, matching: find.text('Use full frame')), findsOneWidget);
      expect(find.descendant(of: settings, matching: find.text('Delay: 0 ms')), findsOneWidget);
      final stream = find.widgetWithText(Card, 'Frame rate (FPS)');
      expect(find.descendant(of: stream, matching: find.text('Resolution')), findsOneWidget);
      expect(find.descendant(of: stream, matching: find.byType(ChoiceChip)), findsNWidgets(9));
      expect(tester.takeException(), isNull);
    }
    await close(tester);
  });

  testWidgets('stream controls change capture settings independently of recognition', (tester) async {
    await launch(tester);
    discovery.complete([
      {
        'id': '0',
        'type': 6,
        'position': 1,
        'fpsRanges': rates([15, 30]),
      },
    ]);
    await tester.pumpAndSettle();
    BarcodeScanner scanner() => tester.widget<BarcodeScanner>(find.byType(BarcodeScanner));
    Future<void> tap(String label) async {
      final target = find.text(label).last;
      await tester.ensureVisible(target);
      await tester.tap(target);
      await tester.pumpAndSettle();
    }

    bool selected(String label) => tester.widget<ChoiceChip>(find.widgetWithText(ChoiceChip, label)).selected;
    expect(selected('30'), isTrue);
    expect(selected('1280×720'), isTrue);
    await tap('Start scan');
    await tap('15');
    expect(scanner().fps, 15);
    expect(selected('15'), isTrue);
    expect(selected('30'), isFalse);
    await tap('960×540');
    expect(scanner().resolution, const CameraResolution.custom(width: 960, height: 540));
    expect(selected('960×540'), isTrue);
    expect(selected('1280×720'), isFalse);
    await tap('Preview');
    expect(scanner().previewEnabled, isFalse);
    expect(scanner().scanning, isTrue);
    await tap('30');
    expect(scanner().fps, 30);
    await close(tester);
  });

  testWidgets('continuous FPS choices follow resolution and preserve the preferred value', (tester) async {
    await launch(tester);
    discovery.complete([
      {
        'id': '0',
        'type': 6,
        'position': 1,
        'fpsRanges': [
          {'min': 1, 'max': 60, 'width': 1280, 'height': 720},
          {'min': 23, 'max': 24, 'width': 640, 'height': 480},
        ],
      },
    ]);
    await tester.pumpAndSettle();
    int fps() => tester.widget<BarcodeScanner>(find.byType(BarcodeScanner)).fps;
    Future<void> tap(Finder target) async {
      await tester.ensureVisible(target);
      await tester.tap(target);
      await tester.pumpAndSettle();
    }

    expect(fps(), 30);
    expect(find.byType(Slider), findsOneWidget);
    await tap(find.byTooltip('Increase FPS'));
    expect(fps(), 31);
    await tap(find.text('640×480'));
    expect(fps(), 24);
    expect(find.byType(Slider), findsNothing);
    expect(find.text('23'), findsOneWidget);
    await tap(find.text('1280×720'));
    expect(fps(), 31);
    await close(tester);
  });

  testWidgets('scan and camera actions track their states independently', (tester) async {
    await launch(tester);
    discovery.complete([
      {'id': '0', 'type': 6, 'position': 1},
    ]);
    await tester.pumpAndSettle();

    void expectActions({required bool scanning, required bool paused}) {
      final scanner = tester.widget<BarcodeScanner>(find.byType(BarcodeScanner));
      expect(scanner.scanning, scanning);
      expect(scanner.cameraPaused, paused);
      bool enabled(String label) => tester.widget<FilledButton>(find.widgetWithText(FilledButton, label)).enabled;
      expect(enabled('Start scan'), !scanning);
      expect(enabled('Cancel scan'), scanning);
      expect(enabled('Pause camera'), !paused);
      expect(enabled('Resume camera'), paused);
    }

    expectActions(scanning: false, paused: false);
    await tester.tap(find.text('Start scan'));
    await tester.pumpAndSettle();
    expectActions(scanning: true, paused: false);
    await tester.tap(find.text('Pause camera'));
    await tester.pumpAndSettle();
    expectActions(scanning: true, paused: true);
    await tester.tap(find.text('Resume camera'));
    await tester.pumpAndSettle();
    expectActions(scanning: true, paused: false);
    await tester.tap(find.text('Cancel scan'));
    await tester.pumpAndSettle();
    expectActions(scanning: false, paused: false);
    await close(tester);
  });

  testWidgets('capture opens the first rear group and controls follow the pinned lens', (tester) async {
    await launch(tester);
    discovery.complete([
      {
        'id': 'front',
        'type': 2,
        'position': 2,
        'lenses': [
          {'id': 'front-wide', 'type': 0, 'position': 2},
        ],
      },
      {'id': 'rear', 'type': 0, 'position': 1},
      {
        'id': 'group',
        'fpsRanges': rates([18, 30]),
        'type': 2,
        'position': 1,
        'hasTorch': true,
        'supportsPointFocus': true,
        'maxZoomRatio': 3,
        'lenses': [
          {
            'id': 'main',
            'type': 0,
            'position': 1,
            'fpsRanges': rates([12, 26]),
          },
          {'id': 'tele', 'type': 1, 'position': 1},
        ],
      },
      {
        'id': 'another-group',
        'type': 4,
        'position': 1,
        'lenses': [
          {'id': 'wide', 'type': 0, 'position': 1},
        ],
      },
    ]);
    await tester.pumpAndSettle();
    expect(captures, ['group']);
    expect(find.text('18'), findsOneWidget);
    expect(find.text('26'), findsNothing);
    expect(find.textContaining('Flash:'), findsOneWidget);
    expect(find.text('Zoom'), findsOneWidget);
    expect(find.textContaining('Tap to focus'), findsOneWidget);

    final switching = find.byType(SwitchListTile);
    await tester.ensureVisible(switching);
    await tester.tap(switching);
    await tester.pumpAndSettle();
    expect(captures, ['group', 'main']);
    expect(find.text('18'), findsNothing);
    expect(find.text('26'), findsOneWidget);
    expect(tester.widget<BarcodeScanner>(find.byType(BarcodeScanner)).fps, 26);
    expect(queries, 1);
    expect(find.textContaining('Flash:'), findsNothing);
    expect(find.text('Zoom'), findsNothing);
    expect(find.textContaining('Tap to focus'), findsNothing);

    await close(tester);
  });

  testWidgets('a camera and its lenses are separately selectable even with matching IDs', (tester) async {
    await tester.binding.setSurfaceSize(const Size(320, 700));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await launch(tester);
    discovery.complete([
      {
        'id': '0',
        'type': 6,
        'position': 1,
        'lenses': [
          {'id': '0', 'type': 6, 'position': 1},
          {'id': '5', 'type': 6, 'position': 1},
        ],
      },
    ]);
    await tester.pumpAndSettle();
    expect(find.text('Camera 5'), findsNothing);
    expect(find.text('Lens 5'), findsOneWidget);
    final toggle = find.byType(SwitchListTile);
    final camera = find.widgetWithText(ChoiceChip, 'Camera 0');
    expect(tester.getCenter(toggle).dy, closeTo(tester.getCenter(camera).dy, 1));
    expect(tester.getTopLeft(toggle).dx, greaterThanOrEqualTo(tester.getTopRight(camera).dx));
    expect(tester.getCenter(find.text('Lens 0')).dy, greaterThan(tester.getBottomLeft(toggle).dy));

    await tester.tap(find.text('Lens 0'));
    await tester.pumpAndSettle();
    expect(find.byType(SwitchListTile), findsNothing);
    expect(tester.widget<BarcodeScanner>(find.byType(BarcodeScanner)).camera.isLogical, isFalse);
    await tester.tap(find.text('Lens 5'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Camera 0'));
    await tester.pumpAndSettle();
    expect(find.byType(SwitchListTile), findsOneWidget);
    expect(captures, ['0', '0', '5', '0']);
    expect(queries, 1);
    await close(tester);
  });

  testWidgets('zoom presets and flash follow the selected lens and reset on camera changes', (tester) async {
    await launch(tester);
    discovery.complete([
      {
        'id': '0',
        'type': 6,
        'position': 1,
        'minZoomRatio': 0.5,
        'maxZoomRatio': 8,
        'hasTorch': true,
        'lenses': [
          {'id': '5', 'type': 6, 'position': 1, 'minZoomRatio': 2, 'maxZoomRatio': 6},
        ],
      },
      {'id': '1', 'type': 6, 'position': 2},
    ]);
    await tester.pumpAndSettle();
    BarcodeScanner scanner() => tester.widget<BarcodeScanner>(find.byType(BarcodeScanner));
    Future<void> select(String label) async {
      final choice = find.text(label);
      await tester.ensureVisible(choice);
      await tester.tap(choice);
      await tester.pumpAndSettle();
    }

    expect(find.text('0.5×'), findsOneWidget);
    expect(find.text('8×'), findsOneWidget);
    final cameraWidth = tester.getSize(find.widgetWithText(ChoiceChip, 'Camera 0')).width;
    await select('4.25×');
    expect(scanner().zoomRatio, 4.25);
    await select('Flash: off');
    expect(scanner().flashEnabled, isTrue);
    await select('Camera 1');
    expect(tester.getSize(find.widgetWithText(ChoiceChip, 'Camera 0')).width, cameraWidth);
    expect(find.textContaining('Flash:'), findsNothing);
    expect(find.text('Zoom'), findsNothing);
    expect(scanner().flashEnabled, isFalse);
    expect(scanner().zoomRatio, 1);
    await select('Lens 5');
    expect(find.textContaining('Flash:'), findsNothing);
    expect(find.text('4.25×'), findsNothing);
    expect(scanner().zoomRatio, 2);
    await select('4×');
    expect(scanner().zoomRatio, 4);
    await select('6×');
    expect(scanner().zoomRatio, 6);
    expect(captures, ['0', '1', '5']);
    await close(tester);
  });

  testWidgets('the first rear camera opens when there are no rear groups', (tester) async {
    await launch(tester);
    discovery.complete([
      {'id': 'front', 'type': 0, 'position': 2},
      {'id': 'first', 'type': 0, 'position': 1},
      {'id': 'second', 'type': 1, 'position': 1},
    ]);
    await tester.pumpAndSettle();
    expect(captures, ['first']);
    expect(find.text('Frame rate (FPS)'), findsNothing);
    expect(tester.widget<BarcodeScanner>(find.byType(BarcodeScanner)).fps, 30);
    expect(find.byType(SwitchListTile), findsNothing);
    await close(tester);
  });

  testWidgets('a front-only device waits for a manual choice', (tester) async {
    await launch(tester);
    discovery.complete([
      {'id': 'front', 'type': 0, 'position': 2},
    ]);
    await tester.pumpAndSettle();
    expect(captures, isEmpty);
    await tester.tap(find.text('Wide angle'));
    await tester.pumpAndSettle();
    expect(captures, ['front']);
    await close(tester);
  });
}
