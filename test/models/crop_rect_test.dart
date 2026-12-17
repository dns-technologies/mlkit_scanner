import 'package:flutter_test/flutter_test.dart';
import 'package:mlkit_scanner/models/crop_rect.dart';

void main() {
  group('$CropRect', () {
    test('validity permits finite rectangles extending beyond the preview', () {
      expect(const CropRect().isValid, isTrue);
      expect(const CropRect.fromLTRB(-2, 2.25, 1, -1.75).isValid, isTrue);
    });

    test('opposite edges must leave a positive width and height', () {
      expect(const CropRect.all(.5).isValid, isFalse);
      expect(const CropRect.only(left: .75, right: .25).isValid, isFalse);
      expect(const CropRect.only(top: .4, bottom: .7).isValid, isFalse);
      expect(const CropRect.symmetric(horizontal: .49, vertical: .49).isValid, isTrue);
    });

    test('validity rejects nonfinite insets or derived geometry', () {
      for (final value in [double.nan, double.infinity, double.negativeInfinity]) {
        expect(CropRect.only(left: value).isValid, isFalse);
        expect(CropRect.only(top: value).isValid, isFalse);
        expect(CropRect.only(right: value).isValid, isFalse);
        expect(CropRect.only(bottom: value).isValid, isFalse);
      }
      expect(const CropRect.all(-double.maxFinite).isValid, isFalse);
      expect(const CropRect.only(left: double.maxFinite, right: -double.maxFinite).isValid, isFalse);
    });

    test('defaults describe the complete centered preview', () {
      expect(const CropRect().toJson(), {'scaleHeight': 1.0, 'scaleWidth': 1.0, 'offsetX': 0.0, 'offsetY': 0.0});
    });

    test('symmetric insets apply to both edges of each axis', () {
      expect(const CropRect.symmetric(horizontal: .1, vertical: .25).toJson(), {
        'scaleWidth': .8,
        'scaleHeight': .5,
        'offsetX': 0.0,
        'offsetY': 0.0,
      });
      expect(const CropRect.all(.15).toJson(), {'scaleWidth': .7, 'scaleHeight': .7, 'offsetX': 0.0, 'offsetY': 0.0});
    });

    test('asymmetric insets shift the native center away from the inset edges', () {
      expect(const CropRect.only(left: .25, bottom: .5).toJson(), {'scaleWidth': .75, 'scaleHeight': .5, 'offsetX': .25, 'offsetY': -.5});
      expect(const CropRect.fromLTRB(.125, .375, .375, -.125).toJson(), {
        'scaleWidth': .5,
        'scaleHeight': .75,
        'offsetX': -.25,
        'offsetY': .5,
      });
    });
  });
}
