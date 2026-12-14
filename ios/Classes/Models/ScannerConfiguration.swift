import Foundation

/// Camera selection and settings for capture activation.
struct ScannerConfiguration: Equatable {
    /// Absolute zoom factor requested for this capture.
    private(set) var zoomRatio: Double
    /// Desired torch state for this capture.
    private(set) var torchEnabled: Bool
    /// Normalized recognition and focus area.
    private(set) var cropRect: CropRect
    /// Selected camera or physical lens for this capture.
    let camera: CameraData
    /// Bit mask of the 13 supported formats, or zero to recognize all formats.
    let barcodeFormats: Int

    init(arguments: Any?) throws {
        let values = try ArgumentUtils.requireMap(arguments)
        zoomRatio = try values.requireFiniteDouble("zoomRatio")
        torchEnabled = try values.requireBoolean("torchEnabled")
        if values["barcodeFormats"] != nil {
            barcodeFormats = try values.requireInt("barcodeFormats")
            guard (0...0x1FFF).contains(barcodeFormats) else { throw MlKitPluginError.invalidArguments }
        } else {
            barcodeFormats = 0
        }
        cropRect = try CropRect(arguments: values.optionalMap("cropRect") ?? [:])
        camera = try CameraData(arguments: values.requireMap("camera"))
    }

    /// Records only settings acknowledged by the camera.
    mutating func apply(zoomRatio: Double? = nil, torchEnabled: Bool? = nil, cropRect: CropRect? = nil) {
        if let zoomRatio = zoomRatio { self.zoomRatio = zoomRatio }
        if let torchEnabled = torchEnabled { self.torchEnabled = torchEnabled }
        if let cropRect = cropRect { self.cropRect = cropRect }
    }
}
