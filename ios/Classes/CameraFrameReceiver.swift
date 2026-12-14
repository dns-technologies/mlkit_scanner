import AVFoundation
import Foundation

/// Delivers the latest preview frame on the main thread and limits recognition to one submission at a time.
final class CameraFrameReceiver: NSObject, AVCaptureVideoDataOutputSampleBufferDelegate {
    /// Protects frame admission, pending preview data and the recognition settings shared across queues.
    private let lock = NSLock()
    /// Whether this receiver has stopped accepting frames and discarded pending preview data.
    private var closed = false
    /// Recognition handler for newly admitted frames.
    private var recognition: RecognitionHandler?
    /// Preview dimensions for mapping newly admitted frames to the visible area.
    private var viewport: CGSize
    /// Dimensions of the most recent camera buffer in pixels.
    private var size: CGSize?
    /// Most recent preview buffer awaiting delivery on the main thread.
    private var pendingBuffer: CVPixelBuffer?
    /// Serial queue for recognition submission, independent of preview delivery.
    private let analysisQueue = DispatchQueue(label: "mlkit_scanner.recognition", qos: .userInitiated)
    /// Whether a recognition submission is queued or running.
    private var analyzing = false
    /// Called on the main thread with this receiver and the latest available preview buffer.
    private let onPreview: ((CameraFrameReceiver, CVPixelBuffer) -> Void)?
    /// Latest received frame dimensions.
    var latestSize: CGSize? {
        lock.lock()
        defer {
            lock.unlock()
        }
        return size
    }

    init(viewport: CGSize, onPreview: ((CameraFrameReceiver, CVPixelBuffer) -> Void)?) {
        self.viewport = viewport
        self.onPreview = onPreview
        super.init()
    }

    /// Replaces the recognition endpoint for future frame submissions.
    func setHandler(_ handler: RecognitionHandler?) {
        lock.lock()
        recognition = handler
        lock.unlock()
    }

    /// Updates the recognition endpoint and viewport atomically.
    func setRecognition(_ handler: RecognitionHandler?, viewport: CGSize) {
        lock.lock()
        recognition = handler
        self.viewport = viewport
        lock.unlock()
    }

    /// Stops frame delivery and discards pending preview frames.
    func close() {
        lock.lock()
        closed = true
        recognition = nil
        pendingBuffer = nil
        lock.unlock()
    }

    /// Coalesces preview frames and admits at most one recognition submission at a time.
    func captureOutput(_ output: AVCaptureOutput, didOutput sampleBuffer: CMSampleBuffer, from connection: AVCaptureConnection) {
        guard let buffer = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }
        lock.lock()
        guard !closed else {
            lock.unlock()
            return
        }
        size = CGSize(width: CVPixelBufferGetWidth(buffer), height: CVPixelBufferGetHeight(buffer))
        let schedule = onPreview != nil && pendingBuffer == nil
        if onPreview != nil { pendingBuffer = buffer }
        let handler = analyzing ? nil : recognition
        if handler != nil { analyzing = true }
        let viewport = self.viewport
        lock.unlock()
        if schedule {
            DispatchQueue.main.async { [weak self] in self?.deliverPreview() }
        }
        if let handler = handler {
            analysisQueue.async { [weak self] in
                guard let self = self else { return }
                self.lock.lock()
                let live = !self.closed
                self.lock.unlock()
                if live { handler.processVideoOutput(sampleBuffer: sampleBuffer, viewport: viewport) }
                self.lock.lock()
                self.analyzing = false
                self.lock.unlock()
            }
        }
    }

    /// Presents the latest available preview frame on the main thread.
    private func deliverPreview() {
        lock.lock()
        let buffer = pendingBuffer
        pendingBuffer = nil
        lock.unlock()
        if let buffer = buffer { onPreview?(self, buffer) }
    }
}
