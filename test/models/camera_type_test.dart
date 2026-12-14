import 'package:flutter_test/flutter_test.dart';
import 'package:mlkit_scanner/models/camera_type.dart';

void main() {
  group('$CameraType', () {
    test('platform codes keep their published values in both directions', () {
      const codes = {
        CameraType.wideAngle: 0,
        CameraType.telephoto: 1,
        CameraType.dual: 2,
        CameraType.ultraWide: 3,
        CameraType.dualWide: 4,
        CameraType.triple: 5,
        CameraType.unknown: 6,
        CameraType.trueDepth: 7,
      };

      expect(codes.keys, unorderedEquals(CameraType.values));
      for (final entry in codes.entries) {
        expect(entry.key.code, entry.value);
        expect(CameraTypeCode.fromCode(entry.value), entry.key);
      }
    });

    test('unrecognized lens codes round trip as unknown', () {
      expect(CameraTypeCode.fromCode(-1), CameraType.unknown);
      expect(CameraTypeCode.fromCode(99).code, 6);
    });
  });
}
