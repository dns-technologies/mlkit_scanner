import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mlkit_scanner/models/camera_position.dart';
import 'package:mlkit_scanner/models/camera_type.dart';
import 'package:mlkit_scanner/utils/mlkit_utils.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const channel = MethodChannel('mlkit_channel');
  final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;

  group('$MLKitUtils', () {
    tearDown(() => messenger.setMockMethodCallHandler(channel, null));

    test('negative camera shutdown delay is rejected without changing the setting', () {
      final original = MLKitUtils.cameraShutdownDelay;
      addTearDown(() => MLKitUtils.cameraShutdownDelay = original);
      MLKitUtils.cameraShutdownDelay = const Duration(seconds: 1);

      expect(() => MLKitUtils.cameraShutdownDelay = const Duration(microseconds: -1), throwsArgumentError);
      expect(MLKitUtils.cameraShutdownDelay, const Duration(seconds: 1));
    });

    test('concurrent camera requests use one query and refresh after completion', () async {
      var calls = 0;
      messenger.setMockMethodCallHandler(channel, (call) async {
        calls++;
        return [
          {'position': 1, 'id': 'camera-$calls', 'type': 0},
        ];
      });

      final (first, second) = await (MLKitUtils.getAvailableCameras(), MLKitUtils.getAvailableCameras()).wait;
      expect(calls, 1);
      expect(first, same(second));
      expect((await MLKitUtils.getAvailableCameras()).single.id, 'camera-2');
      expect(calls, 2);
    });

    test('concurrent callers share the failure and the next camera query can retry', () async {
      var calls = 0;
      messenger.setMockMethodCallHandler(channel, (call) async {
        if (++calls == 1) throw PlatformException(code: '2');
        return [
          {'position': 2, 'id': 'front', 'type': 0},
        ];
      });
      final first = expectLater(MLKitUtils.getAvailableCameras(), throwsA(isA<PlatformException>()));
      final second = expectLater(MLKitUtils.getAvailableCameras(), throwsA(isA<PlatformException>()));
      await Future.wait([first, second]);
      expect(calls, 1);
      expect((await MLKitUtils.getAvailableCameras()).single.id, 'front');
      expect(calls, 2);
    });

    test('discovery returns an empty list when no cameras are available', () async {
      messenger.setMockMethodCallHandler(channel, (_) async => []);
      expect(await MLKitUtils.getAvailableCameras(), isEmpty);
    });

    test('discovery keeps standalone cameras and exposes physical lenses only under their group', () async {
      final main = {'id': '0', 'type': 0, 'position': 1, 'hasTorch': true, 'supportsPointFocus': true};
      final tele = {'id': '2', 'type': 1, 'position': 1};
      messenger.setMockMethodCallHandler(
        channel,
        (call) async => [
          {
            'id': '0',
            'type': 2,
            'position': 1,
            'lenses': [main, tele],
            'minZoomRatio': 0.5,
            'maxZoomRatio': 5,
          },
          {'id': '1', 'type': 0, 'position': 2},
        ],
      );
      final cameras = await MLKitUtils.getAvailableCameras();
      expect(cameras.map((camera) => camera.id), ['0', '1']);
      expect(cameras.first.lenses.map((lens) => lens.id), ['0', '2']);
      expect(cameras.first.mainLens, same(cameras.first.lenses.first));
      expect(cameras.first.minZoomRatio, 0.5);
      expect(cameras.first.maxZoomRatio, 5);
      expect(cameras.first.mainLens.hasTorch, isTrue);
      expect(cameras.first.mainLens.supportsPointFocus, isTrue);
      expect(cameras.last.lenses, isEmpty);
      expect(cameras.last.mainLens, same(cameras.last));
    });

    test('getAvailableCameras preserves standalone Android camera IDs', () async {
      messenger.setMockMethodCallHandler(channel, (call) async {
        expect(call.method, 'getAvailableCameras');
        return [
          {'position': 1, 'id': '3', 'type': 6},
          {'position': 2, 'id': '1', 'type': 6},
        ];
      });
      final cameras = await MLKitUtils.getAvailableCameras();
      expect(cameras.first.id, '3');
      expect(cameras.first.type, CameraType.unknown);
      expect(cameras.last.position, CameraPosition.front);
      expect(cameras.last.selection, {'position': 2, 'id': '1', 'type': 6, 'isLogical': false});
    });

    test('getAvailableCameras delegates to the channel and decodes iOS values', () async {
      final calls = <MethodCall>[];
      messenger.setMockMethodCallHandler(channel, (call) async {
        calls.add(call);
        return <Object?>[
          <String, Object?>{'id': 'back-wide', 'type': 0, 'position': 1},
          <String, Object?>{'id': 'front-ultra', 'type': 3, 'position': 2},
        ];
      });

      final cameras = await MLKitUtils.getAvailableCameras();

      expect(calls.map((call) => call.method), ['getAvailableCameras']);
      expect(cameras, hasLength(2));
      expect(cameras.first.type, CameraType.wideAngle);
      expect(cameras.first.position, CameraPosition.back);
      expect(cameras.last.type, CameraType.ultraWide);
      expect(cameras.last.position, CameraPosition.front);
    });
  });
}
