import 'package:flutter_test/flutter_test.dart';
import 'package:mlkit_scanner/models/camera.dart';
import 'package:mlkit_scanner/models/camera_position.dart';
import 'package:mlkit_scanner/models/camera_resolution.dart';
import 'package:mlkit_scanner/models/camera_type.dart';

void main() {
  group('$Camera', () {
    test('fromJson decodes camera type and position', () {
      final camera = Camera.fromJson(const {'id': 'front', 'type': 3, 'position': 2});
      expect(camera.id, 'front');

      expect(camera.type, CameraType.ultraWide);
      expect(camera.position, CameraPosition.front);
      expect(camera.supportedFpsFor(CameraResolution.hd), isEmpty);
    });

    test('frame rates round-trip independently for cameras and their lenses', () {
      const camera = Camera(
        id: 'group',
        position: CameraPosition.back,
        fpsRanges: [(min: 30, max: 30, resolution: null), (min: 10, max: 30, resolution: null), (min: 15, max: 15, resolution: null)],
        lenses: [
          Camera(id: 'wide', position: CameraPosition.back, fpsRanges: [(min: 23, max: 25, resolution: CameraResolution.hd)]),
        ],
      );
      final copy = Camera.fromJson(camera.toJson());
      expect(copy, camera);
      expect(copy.hashCode, camera.hashCode);
      expect(copy.supportedFpsFor(CameraResolution.sd), [15, 30]);
      expect(copy.mainLens.supportedFpsFor(CameraResolution.hd), [23, 24, 25]);
      expect(copy.selection.containsKey('fpsRanges'), isFalse);
      expect(copy.fpsRanges, camera.fpsRanges);
      expect(() => copy.fpsRanges.clear(), throwsUnsupportedError);
      expect(() => copy.supportedFpsFor(CameraResolution.sd).add(10), throwsUnsupportedError);
    });

    test('closest sizes combine overlapping ranges without adding rates from more distant formats', () {
      const camera = Camera(
        id: 'front',
        position: CameraPosition.front,
        fpsRanges: [
          (min: 12, max: 12, resolution: null),
          (min: 60, max: 60, resolution: CameraResolution.fullHd),
          (min: 24, max: 25, resolution: CameraResolution.sd),
          (min: 25, max: 26, resolution: CameraResolution.sd),
          (min: 30, max: 30, resolution: CameraResolution.hd),
        ],
      );
      expect(camera.supportedFpsFor(CameraResolution.fullHd), [12, 60]);
      expect(camera.supportedFpsFor(CameraResolution.sd), [12, 24, 25, 26]);
      expect(camera.supportedFpsFor(const CameraResolution.custom(width: 960, height: 600)), [12, 24, 25, 26, 30]);
      expect(camera.supportedFpsFor(const CameraResolution.custom(width: 1280, height: 700)), [12, 30]);
    });
  });
}
