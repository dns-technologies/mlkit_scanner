import 'package:flutter_test/flutter_test.dart';
import 'package:mlkit_scanner/models/camera.dart';
import 'package:mlkit_scanner/models/camera_position.dart';
import 'package:mlkit_scanner/models/camera_type.dart';

void main() {
  group('$Camera', () {
    test('fromJson decodes camera type and position', () {
      final camera = Camera.fromJson(const {'id': 'front', 'type': 3, 'position': 2});
      expect(camera.id, 'front');

      expect(camera.type, CameraType.ultraWide);
      expect(camera.position, CameraPosition.front);
    });
  });
}
