import AVFoundation
import CoreGraphics

/// Receives camera state changes and provides focus permission.
protocol CameraPreviewDelegate: AnyObject {
    /// Called when a camera's preview metadata changes, with nil when the output is withdrawn.
    func onPreviewChanged(_ camera: CameraPreviewing, description: CameraPreviewDescription?)

    /// Whether focus controls may currently be applied.
    func canApplyFocus() -> Bool
}

/// Owns session initialization, device controls and preview startup responses.
protocol CameraPreviewing: AnyObject {
    /// Whether the camera is configured, independently of first-frame availability.
    var isInitialized: Bool { get }
    /// Whether the selected camera currently reports its torch as active.
    var isTorchActive: Bool { get }
    /// Current absolute zoom factor, or nil when the device cannot report it.
    var currentZoomRatio: Double? { get }
    /// Configured frame rate limit in whole frames per second, or nil when unknown.
    var targetFps: Int32? { get }
    /// Frame dimensions in sensor pixels before rotation, or nil when the format is unknown.
    var streamSize: CGSize? { get }
    /// Recognition endpoint used for subsequently submitted camera frames.
    var recognitionHandler: RecognitionHandler? { get set }
    /// Delegate for preview metadata and focus permission.
    var cameraPreviewDelegate: CameraPreviewDelegate? { get set }

    /// Configures the session with the selected camera; reports completion on main.
    func initCamera(_ camera: CameraData, completion: @escaping (Error?) -> Void)

    /// Prepares the stream and records recoverable control rejections in `report`.
    /// Read the report after `completion` signals successful preparation.
    func prepare(_ settings: ScannerConfiguration, geometry: CGSize, report: CameraSettingsReport, completion: @escaping (Error?) -> Void)

    /// Cancels the pending setup or first-frame request and reports cancellation to its caller.
    func cancelPendingStart()

    /// Applies the requested torch state or reports unsupported hardware.
    func setFlash(_ enabled: Bool) throws

    /// Best-effort restoration of continuous focus before capture.
    func resetFocus()

    /// Applies autofocus and exposure modes at the recognition-area center.
    func focus(locked: Bool) throws

    /// Starts the stream, waiting for the first visible frame only when preview is enabled.
    func resumeCamera(previewEnabled: Bool, completion: @escaping (Error?) -> Void)

    /// Stops capture and keeps the last frame only for a visible paused preview.
    func pauseCamera(retainPreview: Bool, completion: @escaping () -> Void)

    /// Updates frame timing without disconnecting the active video output.
    func setFrameRate(_ stream: CameraStreamOptions) throws

    /// Applies an absolute zoom factor to the selected camera.
    func setZoomRatio(_ value: Double) throws

    /// Updates the normalized area used for focus and recognition.
    func setCropArea(_ cropRect: CropRect)

    /// Updates the viewport used to map preview coordinates into camera frames.
    func updateGeometry(_ size: CGSize)

    /// Releases camera and preview resources before reporting completion.
    func dispose(completion: @escaping () -> Void)
}
