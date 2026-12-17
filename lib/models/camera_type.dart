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
  /// Camera types indexed by platform code.
  static final _codeToType = {for (final type in CameraType.values) type.code: type};

  /// Platform code of this camera type.
  int get code => switch (this) {
    CameraType.wideAngle => 0,
    CameraType.telephoto => 1,
    CameraType.dual => 2,
    CameraType.ultraWide => 3,
    CameraType.dualWide => 4,
    CameraType.triple => 5,
    CameraType.unknown => 6,
    CameraType.trueDepth => 7,
  };

  /// Camera type for a platform code.
  static CameraType fromCode(int code) => _codeToType[code] ?? CameraType.unknown;
}
