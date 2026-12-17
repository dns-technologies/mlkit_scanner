import 'package:flutter/foundation.dart';
import 'package:mlkit_scanner/models/camera_position.dart';
import 'package:mlkit_scanner/models/camera_resolution.dart';
import 'package:mlkit_scanner/models/camera_type.dart';

/// Inclusive frame rate limits in FPS. Android exposure ranges have no associated resolution.
/// On iOS each range describes a frame size and its limits are rounded to whole FPS.
typedef CameraFpsRange = ({int min, int max, CameraResolution? resolution});

/// A camera available for barcode scanning.
final class Camera {
  const Camera({
    required this.id,
    required this.position,
    this.type = CameraType.unknown,
    this.hasTorch = false,
    this.supportsPointFocus = false,
    this.minZoomRatio = 1,
    this.maxZoomRatio = 1,
    this.fpsRanges = const [],
    this.lenses = const [],
  });

  factory Camera.fromJson(Map<String, dynamic> json) => Camera(
    id: json['id'] as String,
    position: CameraPositionCode.fromCode(json['position']),
    type: CameraTypeCode.fromCode(json['type']),
    hasTorch: json['hasTorch'] as bool? ?? false,
    supportsPointFocus: json['supportsPointFocus'] as bool? ?? false,
    minZoomRatio: (json['minZoomRatio'] as num?)?.toDouble() ?? 1,
    maxZoomRatio: (json['maxZoomRatio'] as num?)?.toDouble() ?? 1,
    fpsRanges: List.unmodifiable({
      for (final range in (json['fpsRanges'] as List? ?? const []).cast<Map>())
        (
          min: range['min'] as int,
          max: range['max'] as int,
          resolution: range['width'] == null ? null : CameraResolution.custom(width: range['width'] as int, height: range['height'] as int),
        ),
    }),
    lenses: List.unmodifiable((json['lenses'] as List? ?? const []).map((lens) => Camera.fromJson(Map<String, dynamic>.from(lens)))),
  );

  /// Opaque identifier of the device or physical lens on this phone.
  final String id;

  /// Direction the camera faces relative to the user.
  final CameraPosition position;

  /// Lens or camera system type, or [CameraType.unknown] if unspecified.
  final CameraType type;

  /// Whether this camera has a continuous light.
  final bool hasTorch;

  /// Whether this camera can focus on a specific part of the preview.
  final bool supportsPointFocus;

  /// Lowest supported absolute zoom ratio.
  final double minZoomRatio;

  /// Highest supported absolute zoom ratio.
  final double maxZoomRatio;

  /// Available frame rate ranges. Empty when the camera reports no rates.
  final List<CameraFpsRange> fpsRanges;

  /// Sorted integer FPS targets for the closest available frame sizes.
  /// Android targets the upper bound of each exposure range. iOS allows each integer in a range.
  /// Actual FPS can vary with lighting.
  List<int> supportedFpsFor(CameraResolution resolution) {
    final rates = <int>{};
    final selected = <CameraFpsRange>[];
    int? closest;
    for (final range in fpsRanges) {
      final size = range.resolution;
      if (size == null) {
        rates.add(range.max);
        continue;
      }
      final dx = size.width - resolution.width;
      final dy = size.height - resolution.height;
      final distance = dx * dx + dy * dy;
      if (closest != null && distance > closest) continue;
      if (closest != null && distance < closest) selected.clear();
      closest = distance;
      selected.add(range);
    }
    for (final range in selected) {
      for (var fps = range.min; fps <= range.max; fps++) {
        rates.add(fps);
      }
    }
    return List.unmodifiable(rates.toList()..sort());
  }

  /// Physical lenses of a group, with the primary lens first. Empty for individual cameras.
  final List<Camera> lenses;

  /// Whether this camera combines multiple physical lenses.
  bool get isLogical => lenses.isNotEmpty;

  /// Main physical lens, or this camera for an individual lens.
  Camera get mainLens => lenses.firstOrNull ?? this;

  /// Identity of the device or lens for capture.
  Map<String, Object> get selection => {'id': id, 'position': position.code, 'type': type.code, 'isLogical': isLogical};

  /// Encodes the camera identity and supported controls.
  Map<String, Object> toJson() => {
    'id': id,
    'position': position.code,
    'type': type.code,
    'hasTorch': hasTorch,
    'supportsPointFocus': supportsPointFocus,
    'minZoomRatio': minZoomRatio,
    'maxZoomRatio': maxZoomRatio,
    'fpsRanges': [
      for (final range in fpsRanges)
        {
          'min': range.min,
          'max': range.max,
          if (range.resolution case final size?) ...{'width': size.width, 'height': size.height},
        },
    ],
    'lenses': lenses.map((lens) => lens.toJson()).toList(),
  };

  @override
  bool operator ==(Object other) =>
      other is Camera &&
      id == other.id &&
      position == other.position &&
      type == other.type &&
      listEquals(lenses, other.lenses) &&
      listEquals(fpsRanges, other.fpsRanges) &&
      hasTorch == other.hasTorch &&
      supportsPointFocus == other.supportsPointFocus &&
      minZoomRatio == other.minZoomRatio &&
      maxZoomRatio == other.maxZoomRatio;

  @override
  int get hashCode => Object.hash(
    id,
    position,
    type,
    Object.hashAll(lenses),
    Object.hashAll(fpsRanges),
    hasTorch,
    supportsPointFocus,
    minZoomRatio,
    maxZoomRatio,
  );
}
