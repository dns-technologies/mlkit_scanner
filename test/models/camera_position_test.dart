import 'package:flutter_test/flutter_test.dart';
import 'package:mlkit_scanner/models/camera_position.dart';

void main() {
  group('$CameraPosition', () {
    test('platform codes keep their published values in both directions', () {
      const codes = {CameraPosition.unspecified: 0, CameraPosition.back: 1, CameraPosition.front: 2};

      expect(codes.keys, unorderedEquals(CameraPosition.values));
      for (final entry in codes.entries) {
        expect(entry.key.code, entry.value);
        expect(CameraPositionCode.fromCode(entry.value), entry.key);
      }
    });

    test('unrecognized position codes round trip as unspecified', () {
      expect(CameraPositionCode.fromCode(-1), CameraPosition.unspecified);
      expect(CameraPositionCode.fromCode(99).code, 0);
    });
  });
}
