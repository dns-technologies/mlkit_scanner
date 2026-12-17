import Foundation

/// Frame dimensions, rate and preview delivery for a camera stream.
struct CameraStreamOptions: Equatable {
    /// Target dimensions in sensor pixels.
    var resolution: CGSize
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

    /// Replaces adjusted settings with their accepted values and preserves all other fields.
    mutating func acknowledge(_ report: CameraSettingsReport) {
        apply(zoomRatio: report.zoomRatio, torchEnabled: report.torchEnabled, fps: report.fps)
        if let size = report.resolution { stream.resolution = size }
    }
}

/// Adjustments and rejection details for a single settings request.
/// A recoverable rejection leaves the remaining controls available.
/// Operations throw if the session is lost or the accepted value is unknown.
final class CameraSettingsReport {
    /// Absolute zoom factor retained after a rejected change, or nil if no correction is needed.
    private(set) var zoomRatio: Double?
    /// Torch state retained after a rejected change, or nil if no correction is needed.
    private(set) var torchEnabled: Bool?
    /// Accepted target in frames per second when the requested rate was rejected or adjusted.
    private(set) var fps: Int32?
    /// Accepted frame dimensions in sensor pixels when the requested size was adjusted.
    private(set) var resolution: CGSize?
    /// Accepted values and optional device diagnostics for affected controls only.
    private var changes: [String: Any] = [:]
    /// Settings result for the platform channel, or nil when all controls matched the request.
    var reply: [String: Any]? { changes.isEmpty ? nil : changes }

    /// Requests an absolute zoom factor and records the current factor on rejection.
    func zoom(_ requested: Double, camera: CameraPreviewing) throws {
        do { try camera.setZoomRatio(requested) }
        catch {
            let kind = error as? MlKitPluginError
            guard kind == .invalidArguments || kind == .deviceHasNotZoom || error is CameraError,
                  let actual = camera.currentZoomRatio else { throw error }
            zoomRatio = actual
            changes["zoomRatio"] = actual
            changes["zoomRatioMessage"] = error.localizedDescription
        }
    }

    /// Requests a torch state and distinguishes an unavailable torch from other rejections.
    func torch(_ requested: Bool, camera: CameraPreviewing) throws {
        do { try camera.setFlash(requested) }
        catch {
            let unsupported = (error as? MlKitPluginError) == .deviceHasNotFlash
            guard unsupported || error is CameraError else { throw error }
            let actual = camera.isTorchActive
            torchEnabled = actual
            changes["torchEnabled"] = actual
            changes["flashUnsupported"] = unsupported && requested && !actual
            changes["torchEnabledMessage"] = error.localizedDescription
        }
    }

    /// Requests the stream's target rate and records the retained rate on rejection.
    func frameRate(_ stream: CameraStreamOptions, camera: CameraPreviewing) throws {
        do { try camera.setFrameRate(stream) }
        catch {
            guard error is CameraError, let actual = camera.targetFps else { throw error }
            fps = actual
            changes["fps"] = actual
            changes["fpsMessage"] = error.localizedDescription
        }
    }

    /// Records any differences between the active and requested frame dimensions and target rates.
    func recordStream(_ stream: CameraStreamOptions, camera: CameraPreviewing) {
        if let size = camera.streamSize, size != stream.resolution {
            resolution = size
            changes["resolution"] = ["width": Int(size.width), "height": Int(size.height)]
        }
        if let actual = camera.targetFps, actual > 0, actual != stream.fps {
            fps = actual
            changes["fps"] = actual
        }
    }
}
