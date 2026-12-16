import Flutter
import CoreVideo
import Foundation

/// Flutter texture with synchronized pixel-buffer storage and preview metadata.
/// Each output stream registers its texture when the first frame arrives.
final class CameraTextureOutput: NSObject, FlutterTexture, CameraPreviewOutput {
    /// Flutter texture registry belonging to this engine.
    private let registry: FlutterTextureRegistry
    /// Protects pixel-buffer storage and disposal across main and raster threads.
    private let lock = NSLock()
    /// Most recent preview buffer available for rasterization.
    private var pixelBuffer: CVPixelBuffer?
    /// Whether texture disposal has made the retained frame unavailable.
    private var closed = false
    /// Registered Flutter texture identifier while a preview is available.
    private var textureId: Int64?
    /// Latest preview metadata published on main.
    private var lastDescription: CameraPreviewDescription?
    /// Called on the main thread with changed preview metadata, or nil when the texture is withdrawn.
    private var publish: (CameraPreviewDescription?) -> Void = { _ in }

    init(registry: FlutterTextureRegistry) {
        self.registry = registry
        super.init()
    }

    /// Replaces the listener for future preview changes without replaying the current state.
    /// The listener receives nil when the texture is withdrawn.
    func setPreviewListener(_ listener: @escaping (CameraPreviewDescription?) -> Void) {
        publish = listener
    }

    /// Returns a retained preview buffer for Flutter rasterization.
    func copyPixelBuffer() -> Unmanaged<CVPixelBuffer>? {
        lock.lock()
        defer { lock.unlock() }
        guard !closed, let buffer = pixelBuffer else { return nil }
        return Unmanaged.passRetained(buffer)
    }

    /// Presents a frame on the main thread and notifies the listener of any metadata change.
    func present(_ buffer: CVPixelBuffer) {
        lock.lock()
        guard !closed else {
            lock.unlock()
            return
        }
        pixelBuffer = buffer
        lock.unlock()
        let textureId = self.textureId ?? registry.register(self)
        self.textureId = textureId
        registry.textureFrameAvailable(textureId)
        let width = CVPixelBufferGetWidth(buffer)
        let height = CVPixelBufferGetHeight(buffer)
        let description = CameraPreviewDescription(textureId: textureId, width: width, height: height, state: .streaming)
        guard description != lastDescription else { return }
        lastDescription = description
        publish(description)
    }

    /// Publishes a paused state while keeping the latest preview frame.
    func pause() {
        guard var description = lastDescription else { return }
        description.pause()
        lastDescription = description
        publish(description)
    }

    /// Retires the texture before the output changes or preview is disabled.
    func clear() {
        lock.lock()
        pixelBuffer = nil
        lock.unlock()
        if let textureId = textureId { registry.unregisterTexture(textureId) }
        textureId = nil
        lastDescription = nil
        publish(nil)
    }

    /// Unregisters the texture, releases its frame and notifies the listener that the output is unavailable.
    func dispose() {
        lock.lock()
        guard !closed else {
            lock.unlock()
            return
        }
        closed = true
        lock.unlock()
        clear()
    }
}
