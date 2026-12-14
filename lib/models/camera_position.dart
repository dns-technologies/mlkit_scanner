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
  /// Platform code for an unspecified direction.
  static const _unspecifiedCode = 0;

  /// Platform codes for camera positions.
  static const _positionToCode = {CameraPosition.unspecified: _unspecifiedCode, CameraPosition.back: 1, CameraPosition.front: 2};

  /// Camera positions indexed by platform code.
  static final _codeToPosition = {for (final entry in _positionToCode.entries) entry.value: entry.key};

  /// Platform code of this camera position.
  int get code => _positionToCode[this] ?? _unspecifiedCode;

  /// Camera position for a platform code.
  static CameraPosition fromCode(int code) => _codeToPosition[code] ?? CameraPosition.unspecified;
}
