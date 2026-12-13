/// Physical position of an iOS camera.
enum IosCameraPosition {
  /// Camera position is not specified.
  unspecified,

  /// Camera faces away from the user.
  back,

  /// Camera faces the user.
  front,
}

/// Converts between [IosCameraPosition] values and native platform codes.
extension IosCameraPositionCode on IosCameraPosition {
  /// AVFoundation position codes sent over the platform channel.
  static final _positionToCode = {IosCameraPosition.unspecified: 0, IosCameraPosition.back: 1, IosCameraPosition.front: 2};

  /// Camera positions indexed by their native discovery codes.
  static final _codeToPosition = {for (final entry in _positionToCode.entries) entry.value: entry.key};

  /// Platform code of this camera position.
  int get code => _positionToCode[this]!;

  /// Decodes a camera position from a supported platform [code].
  static IosCameraPosition fromCode(int code) => _codeToPosition[code]!;
}
