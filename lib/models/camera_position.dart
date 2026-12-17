/// Direction of a camera on the device.
enum CameraPosition {
  /// Camera position is not specified.
  unspecified,

  /// Camera faces away from the user.
  back,

  /// Camera faces the user.
  front,
}

/// Converts between [CameraPosition] values and native platform codes.
extension CameraPositionCode on CameraPosition {
  /// Camera positions indexed by platform code.
  static final _codeToPosition = {for (final position in CameraPosition.values) position.code: position};

  /// Platform code of this camera position.
  int get code => switch (this) {
    CameraPosition.unspecified => 0,
    CameraPosition.back => 1,
    CameraPosition.front => 2,
  };

  /// Camera position for a platform code.
  static CameraPosition fromCode(int code) => _codeToPosition[code] ?? CameraPosition.unspecified;
}
