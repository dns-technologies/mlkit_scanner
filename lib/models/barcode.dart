import 'dart:ui';

import 'package:mlkit_scanner/models/barcode_format.dart';
import 'package:mlkit_scanner/models/barcode_value_type.dart';

/// Represents a single recognized barcode and its value.
class Barcode {
  const Barcode({required this.rawValue, required this.valueType, required this.format, this.displayValue, this.boundingBox});

  factory Barcode.fromJson(Map<String, dynamic> json) {
    return Barcode(
      rawValue: json['raw_value'],
      displayValue: json['display_value'],
      valueType: BarcodeValueTypeCode.fromCode(json['value_type']),
      format: BarcodeFormatCode.fromCode(json['format']),
      boundingBox: switch (json['bounding_box']) {
        [num left, num top, num right, num bottom] => Rect.fromLTRB(left.toDouble(), top.toDouble(), right.toDouble(), bottom.toDouble()),
        _ => null,
      },
    );
  }

  /// Original text encoded in the barcode.
  final String rawValue;

  /// Text formatted for display, if available.
  final String? displayValue;

  /// Bounds relative to the upright recognition area, or null when unavailable.
  /// The top left is (0, 0) and the bottom right is (1, 1). A box may extend beyond the edges.
  final Rect? boundingBox;

  /// Encoding symbology, independent of the decoded content type.
  final BarcodeFormat format;

  /// Semantic classification of the decoded contents.
  final BarcodeValueType valueType;
}
