/// Recognized barcode contents and classification codes.
struct ScannerBarcode {
    /// Decoded barcode contents.
    let rawValue: String
    /// Optional human-readable representation.
    let displayValue: String?
    /// Stable barcode format code.
    let format: Int
    /// Stable barcode content type code.
    let valueType: Int
    /// Left, top, right and bottom relative to the upright recognition area.
    let boundingBox: [Double]?

    init(rawValue: String, displayValue: String?, format: Int, valueType: Int, boundingBox: [Double]? = nil) {
        self.rawValue = rawValue
        self.displayValue = displayValue
        self.format = format
        self.valueType = valueType
        self.boundingBox = boundingBox
    }

    /// Serializes barcode values into a string-keyed dictionary.
    func toJson() -> [String: Any?] {
        var result: [String: Any?] = ["raw_value": rawValue, "display_value": displayValue,
                                     "format": format, "value_type": valueType]
        if let boundingBox = boundingBox { result["bounding_box"] = boundingBox }
        return result
    }
}
