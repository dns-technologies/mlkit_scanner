/// Type of lens or multi-camera system.
enum CameraType {
  /// Single wide-angle camera.
  wideAngle,

  /// Single telephoto camera.
  telephoto,

  /// Combined dual-camera device.
  dual,

  /// Single ultra-wide camera.
  ultraWide,

  /// Combined wide and ultra-wide camera device.
  dualWide,

  /// Combined wide, ultra-wide, and telephoto camera device.
  triple,

  /// Front camera system with depth sensing.
  trueDepth,

  /// Unidentified lens type.
  unknown,
}

/// Converts between [CameraType] values and native platform codes.
extension CameraTypeCode on CameraType {
  /// Platform code for an unknown camera type.
  static const _unknownCode = 6;

  /// Platform codes for camera types.
  static const _typeToCode = {
    CameraType.wideAngle: 0,
    CameraType.telephoto: 1,
    CameraType.dual: 2,
    CameraType.ultraWide: 3,
    CameraType.dualWide: 4,
    CameraType.triple: 5,
    CameraType.unknown: _unknownCode,
    CameraType.trueDepth: 7,
  };

  /// Camera types indexed by platform code.
  static final _codeToType = {for (final entry in _typeToCode.entries) entry.value: entry.key};

  /// Platform code of this camera type.
  int get code => _typeToCode[this] ?? _unknownCode;

  /// Camera type for a platform code.
  static CameraType fromCode(int code) => _codeToType[code] ?? CameraType.unknown;
}
