import CoreVideo

/// Receives preview frames and owns their presentation resources.
protocol CameraPreviewOutput: AnyObject {
    /// Replaces the listener for preview metadata changes. The listener receives nil when the output is withdrawn.
    func setPreviewListener(_ listener: @escaping (CameraPreviewDescription?) -> Void)

    /// Presents the latest frame on the main thread.
    func present(_ buffer: CVPixelBuffer)

    /// Marks output paused while retaining its latest frame.
    func pause()

    /// Drops the retained frame and withdraws preview metadata without disposing the camera.
    func clear()

    /// Releases presentation resources and withdraws the output.
    func dispose()
}
