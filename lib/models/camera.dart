import 'package:flutter/foundation.dart';

import 'camera_position.dart';
import 'camera_type.dart';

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

  /// Physical lenses of a group, with the primary lens first. Empty for individual cameras.
  final List<Camera> lenses;

  /// Whether this camera combines multiple physical lenses.
  bool get isLogical => lenses.isNotEmpty;

  /// Main physical lens, or this camera for an individual lens.
  Camera get mainLens => lenses.firstOrNull ?? this;

  /// Identity of the device or lens for capture.
  Map<String, Object> get selection => {'id': id, 'position': position.code, 'type': type.code, if (isLogical) 'isLogical': true};

  /// Encodes the camera identity and supported controls.
  Map<String, Object> toJson() => {
    'id': id,
    'position': position.code,
    'type': type.code,
    'hasTorch': hasTorch,
    'supportsPointFocus': supportsPointFocus,
    'minZoomRatio': minZoomRatio,
    'maxZoomRatio': maxZoomRatio,
    'lenses': lenses.map((lens) => lens.toJson()).toList(),
  };

  @override
  bool operator ==(Object other) =>
      other is Camera &&
      id == other.id &&
      position == other.position &&
      type == other.type &&
      listEquals(lenses, other.lenses) &&
      hasTorch == other.hasTorch &&
      supportsPointFocus == other.supportsPointFocus &&
      minZoomRatio == other.minZoomRatio &&
      maxZoomRatio == other.maxZoomRatio;

  @override
  int get hashCode => Object.hash(id, position, type, Object.hashAll(lenses), hasTorch, supportsPointFocus, minZoomRatio, maxZoomRatio);
}
