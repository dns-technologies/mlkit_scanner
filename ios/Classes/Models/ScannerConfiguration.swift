import Foundation

/// Frame dimensions, rate and preview delivery for a camera stream.
struct CameraStreamOptions: Equatable {
    /// Target dimensions in sensor pixels.
    let resolution: CGSize
    /// Target camera frames per second.
    var fps: Int32
    /// Whether to forward camera frames to Flutter.
    let previewEnabled: Bool

    init(_ values: [String: Any]) throws {
        let size = try values.requireMap("resolution")
        let width = try size.requireInt("width")
        let height = try size.requireInt("height")
        guard (1...Int(Int32.max)).contains(width), (1...Int(Int32.max)).contains(height) else {
            throw MlKitPluginError.invalidArguments
        }
        resolution = CGSize(width: width, height: height)
        fps = try Self.requireFrameRate(values)
        previewEnabled = try values.requireBoolean("previewEnabled")
    }

    /// Validates the integer target used as a video time scale.
    static func requireFrameRate(_ values: [String: Any]) throws -> Int32 {
        guard let rate = Int32(exactly: try values.requireInt("fps")), rate > 0 else { throw MlKitPluginError.invalidArguments }
        return rate
    }
}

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
    /// Output settings for this capture.
    private(set) var stream: CameraStreamOptions
    /// Bit mask of the 13 supported formats, or zero to recognize all formats.
    let barcodeFormats: Int

    init(arguments: Any?) throws {
        let values = try ArgumentUtils.requireMap(arguments)
        zoomRatio = try values.requireFiniteDouble("zoomRatio")
        torchEnabled = try values.requireBoolean("torchEnabled")
        barcodeFormats = try values.requireInt("barcodeFormats")
        guard (0...0x1FFF).contains(barcodeFormats) else { throw MlKitPluginError.invalidArguments }
        cropRect = try CropRect(arguments: values.requireMap("cropRect"))
        camera = try CameraData(arguments: values.requireMap("camera"))
        stream = try CameraStreamOptions(values)
    }

    /// Records only settings acknowledged by the camera.
    mutating func apply(zoomRatio: Double? = nil, torchEnabled: Bool? = nil, cropRect: CropRect? = nil, fps: Int32? = nil) {
        if let fps = fps { stream.fps = fps }
        if let zoomRatio = zoomRatio { self.zoomRatio = zoomRatio }
        if let torchEnabled = torchEnabled { self.torchEnabled = torchEnabled }
        if let cropRect = cropRect { self.cropRect = cropRect }
    }
}
