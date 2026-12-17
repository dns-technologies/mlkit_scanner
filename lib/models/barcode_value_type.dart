/// Kind of information encoded in a barcode.
enum BarcodeValueType {
  /// The native content type is absent or not recognized by this plugin version.
  unknown,

  /// Contact information.
  contactInfo,

  /// Email message details.
  email,

  /// ISBN.
  isbn,

  /// Phone number.
  phone,

  /// Product code.
  product,

  /// SMS details.
  sms,

  /// Plain text.
  text,

  /// URLs/bookmarks.
  url,

  /// WiFi access point details.
  wifi,

  /// Geographic coordinates.
  geo,

  /// Calendar event.
  calendarEvent,

  /// Driver's license data.
  driverLicense,
}

/// Converts between [BarcodeValueType] values and native platform codes.
extension BarcodeValueTypeCode on BarcodeValueType {
  /// Content types indexed by their native barcode result codes.
  static final _codeToType = {for (final type in BarcodeValueType.values) type.code: type};

  /// Platform code of this barcode content type.
  int get code => switch (this) {
    BarcodeValueType.unknown => 0,
    BarcodeValueType.contactInfo => 1,
    BarcodeValueType.email => 2,
    BarcodeValueType.isbn => 3,
    BarcodeValueType.phone => 4,
    BarcodeValueType.product => 5,
    BarcodeValueType.sms => 6,
    BarcodeValueType.text => 7,
    BarcodeValueType.url => 8,
    BarcodeValueType.wifi => 9,
    BarcodeValueType.geo => 10,
    BarcodeValueType.calendarEvent => 11,
    BarcodeValueType.driverLicense => 12,
  };

  /// Decodes a barcode content type from its platform code.
  static BarcodeValueType fromCode(int code) => _codeToType[code] ?? BarcodeValueType.unknown;
}
