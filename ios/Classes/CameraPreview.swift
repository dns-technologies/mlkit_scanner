import AVFoundation
import UIKit

/// Manages an AVFoundation session, camera controls and preview frame delivery.
/// Keeps preview orientation aligned with the interface.
final class CameraPreview: NSObject, CameraPreviewing {
    /// Preview output receiving frames on main.
    private let output: CameraPreviewOutput
    /// Serial owner of AVFoundation session configuration and camera controls.
    private let queue = DispatchQueue(label: "mlkit_scanner.camera_session", qos: .userInitiated)
    /// Serial queue for incoming camera sample buffers.
    private let analysisQueue = DispatchQueue(label: "mlkit_scanner.analysis", qos: .userInitiated)
    /// Dispatch key identifying work already running on the camera session queue.
    private let queueKey = DispatchSpecificKey<Void>()
    /// Capture session accessed on the session queue.
    private var session: AVCaptureSession?
    /// Selected capture device accessed on the session queue.
    private var camera: AVCaptureDevice?
    /// Video output configured on the session queue.
    private var videoOutput: AVCaptureVideoDataOutput?
    /// Active frame receiver shared by the session and main queues, protected by lifetimeLock.
    private var frameReceiver: CameraFrameReceiver?
    /// Thread-safe access to the receiver for the current video stream.
    private var receiver: CameraFrameReceiver? {
        get {
            lifetimeLock.lock()
            defer {
                lifetimeLock.unlock()
            }
            return frameReceiver
        }
        set {
            lifetimeLock.lock()
            frameReceiver = newValue
            lifetimeLock.unlock()
        }
    }
    /// Camera request awaiting configuration or the first preview frame, owned by the main thread.
    private var pendingRequest: CameraRequest?
    /// Protects disposal state, the frame receiver and the recognition handler across queues.
    private let lifetimeLock = NSLock()
    /// Permanent disposal state shared across camera queues, protected by lifetimeLock.
    private var isClosed = false
    /// Whether the camera has been permanently closed to further work.
    private var closed: Bool {
        get {
            lifetimeLock.lock()
            defer {
                lifetimeLock.unlock()
            }
            return isClosed
        }
        set {
            lifetimeLock.lock()
            isClosed = newValue
            lifetimeLock.unlock()
        }
    }
    /// Current viewport geometry owned by the session queue.
    private var viewport: CGSize?
    /// Current normalized focus area owned by the session queue.
    private var crop: CropRect?
    /// Physical video orientation applied on the session queue.
    private var orientation: AVCaptureVideoOrientation = .portrait
    /// Torch observation installed and invalidated on main.
    private var torchObserver: NSKeyValueObservation?
    /// Camera whose torch changes are currently eligible for delivery on the main thread.
    private weak var observedDevice: AVCaptureDevice?
    /// Session notification tokens removed during disposal on main.
    private var observers: [NSObjectProtocol] = []
    /// Main-thread interface-orientation notification token.
    private var orientationObserver: NSObjectProtocol?
    /// Recognition handler shared across queues, protected by lifetimeLock.
    private var frameHandler: RecognitionHandler?
    /// Recognition endpoint for current and future frame receivers.
    var recognitionHandler: RecognitionHandler? {
        get {
            lifetimeLock.lock()
            defer {
                lifetimeLock.unlock()
            }
            return frameHandler
        }
        set {
            lifetimeLock.lock()
            frameHandler = newValue
            lifetimeLock.unlock()
            receiver?.setHandler(newValue)
        }
    }
    /// Delegate for preview metadata, torch changes and focus permission.
    weak var cameraPreviewDelegate: CameraPreviewDelegate?
    /// Whether native session initialization has completed.
    private(set) var isInitialized = false
    /// Whether the selected camera currently reports its torch as active.
    var isTorchActive: Bool { sync { camera?.isTorchActive ?? false } }

    init(output: CameraPreviewOutput) {
        self.output = output
        super.init()
        output.setPreviewListener { [weak self] description in
            guard let self = self else { return }
            self.cameraPreviewDelegate?.onPreviewChanged(self, description: description)
        }
        queue.setSpecific(key: queueKey, value: ())
        orientationObserver = NotificationCenter.default.addObserver(forName: UIDevice.orientationDidChangeNotification,
            object: nil, queue: .main) { [weak self] _ in self?.updateOrientation() }
    }

    /// Initializes the native camera session and reports completion on main.
    func initCamera(_ data: CameraData, completion: @escaping (Error?) -> Void) {
        guard !closed else {
            completion(MlKitPluginError.cameraSessionDisposed)
            return
        }
        updateOrientation()
        queue.async { [weak self] in
            guard let self = self, !self.closed else {
                DispatchQueue.main.async {
                    completion(MlKitPluginError.cameraSessionDisposed)
                }
                return
            }
            do {
                let camera = try CameraUtil.resolve(data)
                let input = try AVCaptureDeviceInput(device: camera)
                let video = AVCaptureVideoDataOutput()
                video.alwaysDiscardsLateVideoFrames = true
                // BGRA avoids a YUV color conversion in Flutter's external texture renderer.
                video.videoSettings = [kCVPixelBufferPixelFormatTypeKey as String: Int(kCVPixelFormatType_32BGRA)]
                let session = AVCaptureSession()
                session.beginConfiguration()
                do {
                    defer { session.commitConfiguration() }
                    guard session.canAddInput(input) else { throw MlKitPluginError.initCameraError }
                    session.addInput(input)
                    guard session.canAddOutput(video) else { throw MlKitPluginError.initCameraError }
                    session.addOutput(video)
                }
                self.session = session
                self.camera = camera
                self.videoOutput = video
                DispatchQueue.main.async {
                    guard !self.closed else {
                        completion(MlKitPluginError.cameraSessionDisposed)
                        return
                    }
                    self.observeSession(session)
                    self.isInitialized = true
                    self.observeTorch(camera)
                    completion(nil)
                }
            } catch { DispatchQueue.main.async { completion(error) } }
        }
    }

    /// Selects the capture device while preserving the session on failure.
    private func setCamera(_ data: CameraData) throws {
        let device = try sync {
            guard let session = session, !closed else { throw MlKitPluginError.cameraIsNotInitialized }
            let device = try CameraUtil.resolve(data)
            if camera?.uniqueID == device.uniqueID { return device }
            let input = try AVCaptureDeviceInput(device: device)
            let previous = session.inputs
            session.beginConfiguration()
            defer { session.commitConfiguration() }
            previous.forEach(session.removeInput)
            guard session.canAddInput(input) else {
                previous.filter(session.canAddInput).forEach(session.addInput)
                throw MlKitPluginError.initCameraError
            }
            session.addInput(input)
            camera = device
            return device
        }
        DispatchQueue.main.async { [weak self] in if self?.closed == false { self?.observeTorch(device) } }
    }

    /// Starts frame delivery for the current stream and discards pending frames from the previous receiver.
    private func installReceiver(for start: CameraRequest, viewport: CGSize, previewEnabled: Bool) {
        receiver?.close()
        let present: (CameraFrameReceiver, CVPixelBuffer) -> Void = { [weak self, weak start] receiver, buffer in
            guard let self = self, !self.closed, self.receiver === receiver else { return }
            self.output.present(buffer)
            if let start = start { self.finish(start, error: nil) }
        }
        let receiver = CameraFrameReceiver(viewport: viewport, onPreview: previewEnabled ? present : nil)
        self.receiver = receiver
        receiver.setHandler(recognitionHandler)
        videoOutput?.setSampleBufferDelegate(receiver, queue: analysisQueue)
        configureOrientation()
    }

    /// Waits for the first visible frame only when the capture has a preview.
    func resumeCamera(previewEnabled: Bool, completion: @escaping (Error?) -> Void) {
        let request = beginRequest(completion)
        queue.async { [weak self, weak request] in
            guard let self = self, let request = request else { return }
            guard request.active, !self.closed, let session = self.session, let viewport = self.viewport else {
                DispatchQueue.main.async {
                    self.finish(request, error: MlKitPluginError.cameraIsNotInitialized)
                }
                return
            }
            self.installReceiver(for: request, viewport: viewport, previewEnabled: previewEnabled)
            if !session.isRunning { session.startRunning() }
            if !session.isRunning {
                DispatchQueue.main.async { self.finish(request, error: MlKitPluginError.initCameraError) }
            } else if !previewEnabled {
                DispatchQueue.main.async {
                    guard request.active else { return }
                    self.output.clear()
                    self.finish(request, error: nil)
                }
            }
        }
    }

    /// Starts a preparation or first-frame request and cancels any unfinished request.
    private func beginRequest(_ completion: @escaping (Error?) -> Void) -> CameraRequest {
        let request = CameraRequest(completion)
        let previous = pendingRequest
        pendingRequest = request
        previous?.finish(MlKitPluginError.cameraSessionDisposed)
        return request
    }

    /// Delivers the current request's result once on the main thread. Late results from earlier requests are ignored.
    private func finish(_ request: CameraRequest, error: Error?) {
        guard pendingRequest === request else { return }
        pendingRequest = nil
        request.finish(error)
    }

    /// Cancels the current preparation or first-frame response.
    func cancelPendingStart() {
        if let request = pendingRequest { finish(request, error: MlKitPluginError.cameraSessionDisposed) }
    }

    /// Applies capture settings and viewport geometry before starting the stream.
    func prepare(_ settings: ScannerConfiguration, geometry: CGSize, completion: @escaping (Error?) -> Void) {
        let request = beginRequest(completion)
        queue.async { [weak self] in
            guard let self = self, request.active, !self.closed else { return }
            var failure: Error?
            do {
                try self.setCamera(settings.camera)
                self.receiver?.close()
                self.receiver = nil
                try self.configureStream(settings.stream)
                self.updateGeometry(geometry)
                self.setCropArea(settings.cropRect)
                self.resetFocus()
                try self.setZoomRatio(settings.zoomRatio)
                try self.setFlash(settings.torchEnabled)
            } catch { failure = error }
            DispatchQueue.main.async {
                guard request.active, !self.closed else { return }
                self.output.clear()
                self.finish(request, error: failure)
            }
        }
    }

    /// Applies a format and its frame duration together on the session queue.
    private func configureStream(_ stream: CameraStreamOptions) throws {
        guard let session = session else { throw MlKitPluginError.cameraIsNotInitialized }
        session.beginConfiguration()
        defer { session.commitConfiguration() }
        try withCamera(message: "Failed to configure camera stream") { device in
            if let format = stream.closestFormat(in: device.formats) {
                device.activeFormat = format
            }
            self.applyFrameDuration(stream, to: device)
        }
    }

    /// Keeps the video output, receiver and preview texture connected during a rate change.
    func setFrameRate(_ stream: CameraStreamOptions) throws {
        try sync {
            guard let camera = camera else { throw MlKitPluginError.cameraIsNotInitialized }
            guard stream.supportsFrameRate(camera.activeFormat) else {
                return try configureStream(stream)
            }
            try withCamera(message: "Failed to update camera frame rate") { device in
                self.applyFrameDuration(stream, to: device)
            }
        }
    }

    /// Expands the allowed duration interval before tightening it to the requested rate.
    private func applyFrameDuration(_ stream: CameraStreamOptions, to device: AVCaptureDevice) {
        let duration = stream.frameDuration(for: device.activeFormat)
        if CMTimeCompare(duration, device.activeVideoMaxFrameDuration) > 0 {
            device.activeVideoMaxFrameDuration = duration
            device.activeVideoMinFrameDuration = duration
        } else {
            device.activeVideoMinFrameDuration = duration
            device.activeVideoMaxFrameDuration = duration
        }
    }

    /// Stops capture and keeps the last frame only for a visible paused preview.
    func pauseCamera(retainPreview: Bool, completion: @escaping () -> Void) {
        cancelPendingStart()
        receiver?.close()
        queue.async { [weak self] in
            self?.receiver?.close()
            if let session = self?.session, session.isRunning { session.stopRunning() }
            DispatchQueue.main.async {
                if retainPreview { self?.output.pause() }
                else { self?.output.clear() }
                completion()
            }
        }
    }

    /// Applies the requested torch state or reports unsupported hardware.
    func setFlash(_ enabled: Bool) throws {
        try withCamera(message: "Failed to set camera torch to \(enabled)") { camera in
            guard camera.hasTorch else {
                if enabled {
                    throw MlKitPluginError.deviceHasNotFlash
                }
                return
            }
            let mode: AVCaptureDevice.TorchMode = enabled ? .on : .off
            guard camera.isTorchModeSupported(mode) else { throw MlKitPluginError.deviceHasNotFlash }
            camera.torchMode = mode
        }
    }

    /// Applies an absolute zoom factor to the selected camera.
    func setZoomRatio(_ value: Double) throws {
        try withCamera(message: "Failed to set camera zoom ratio to \(value)") { camera in
            let zoom = CGFloat(value)
            guard zoom.isFinite, zoom >= camera.minAvailableVideoZoomFactor, zoom <= camera.maxAvailableVideoZoomFactor else { throw MlKitPluginError.invalidArguments }
            camera.videoZoomFactor = zoom
        }
    }

    /// Best-effort restoration of continuous focus before capture.
    func resetFocus() {
        try? focus(locked: false)
    }

    /// Applies autofocus and exposure modes at the recognition-area center.
    func focus(locked: Bool) throws {
        try withCamera(message: locked ? "Failed to lock camera focus" : "Failed to restore continuous camera focus") { camera in
            guard camera.supportsPointFocus else { return }
            guard let crop = crop, let viewport = viewport else { throw MlKitPluginError.cameraIsNotInitialized }
            let dimensions = receiver?.latestSize ?? orientedSize(of: camera.activeFormat)
            let geometry = CameraFrameGeometry(source: dimensions, viewport: viewport)
            var point = geometry.normalizedPoint(CGPoint(x: (1 + crop.offsetX) / 2, y: (1 + crop.offsetY) / 2))
            if camera.position == .front { point.x = 1 - point.x }
            switch orientation {
            case .portrait: point = CGPoint(x: point.y, y: 1 - point.x)
            case .portraitUpsideDown: point = CGPoint(x: 1 - point.y, y: point.x)
            case .landscapeLeft: point = CGPoint(x: 1 - point.x, y: 1 - point.y)
            default: break
            }
            camera.focusPointOfInterest = point
            if camera.isExposurePointOfInterestSupported { camera.exposurePointOfInterest = point }
            let focus: AVCaptureDevice.FocusMode = locked ? .autoFocus : .continuousAutoFocus
            let exposure: AVCaptureDevice.ExposureMode = locked ? .autoExpose : .continuousAutoExposure
            if camera.isFocusModeSupported(focus) { camera.focusMode = focus }
            if camera.isExposureModeSupported(exposure) { camera.exposureMode = exposure }
        }
    }

    /// Frame dimensions for focus before the first oriented buffer arrives.
    private func orientedSize(of format: AVCaptureDevice.Format) -> CGSize {
        let size = CMVideoFormatDescriptionGetDimensions(format.formatDescription)
        switch orientation {
        case .portrait, .portraitUpsideDown: return CGSize(width: Int(size.height), height: Int(size.width))
        default: return CGSize(width: Int(size.width), height: Int(size.height))
        }
    }

    /// Updates the normalized focus area.
    func setCropArea(_ cropRect: CropRect) {
        sync { crop = cropRect }
    }

    /// Updates the viewport used to map preview coordinates into camera frames.
    func updateGeometry(_ size: CGSize) {
        sync {
            viewport = size
            receiver?.setRecognition(recognitionHandler, viewport: size)
        }
    }

    /// Provides exclusive access to the selected camera for device configuration.
    private func withCamera(message: String, _ action: (AVCaptureDevice) throws -> Void) throws {
        do {
            try sync {
                guard !closed, let camera = camera else { throw MlKitPluginError.cameraIsNotInitialized }
                try camera.lockForConfiguration()
                defer { camera.unlockForConfiguration() }
                try action(camera)
            }
        } catch let error as MlKitPluginError {
            throw error
        } catch {
            throw CameraError(message: message, underlyingError: error)
        }
    }

    /// Aligns the camera stream with the interface orientation.
    private func updateOrientation() {
        let value: UIInterfaceOrientation
        if #available(iOS 13.0, *) {
            value = UIApplication.shared.connectedScenes.compactMap { ($0 as? UIWindowScene)?.interfaceOrientation }.first ?? .portrait
        } else { value = UIApplication.shared.statusBarOrientation }
        let next: AVCaptureVideoOrientation
        switch value {
        case .landscapeLeft: next = .landscapeLeft
        case .landscapeRight: next = .landscapeRight
        case .portraitUpsideDown: next = .portraitUpsideDown
        default: next = .portrait
        }
        queue.async { [weak self] in
            self?.orientation = next
            self?.configureOrientation()
        }
    }

    /// Applies orientation and front-camera mirroring to the video connection.
    private func configureOrientation() {
        guard let connection = videoOutput?.connection(with: .video) else { return }
        if connection.isVideoOrientationSupported { connection.videoOrientation = orientation }
        if connection.isVideoMirroringSupported {
            connection.automaticallyAdjustsVideoMirroring = false
            connection.isVideoMirrored = camera?.position == .front
        }
    }

    /// Observes torch changes on the selected device, replacing any previous observation.
    private func observeTorch(_ device: AVCaptureDevice) {
        torchObserver?.invalidate()
        observedDevice = device
        torchObserver = device.observe(\.isTorchActive, options: .new) { [weak self] device, _ in
            DispatchQueue.main.async {
                guard let self = self, !self.closed, self.observedDevice === device else { return }
                self.cameraPreviewDelegate?.onTorchChanged(self, enabled: device.isTorchActive)
            }
        }
    }

    /// Pauses preview delivery when the native session fails or is interrupted.
    private func observeSession(_ session: AVCaptureSession) {
        for name in [NSNotification.Name.AVCaptureSessionRuntimeError, .AVCaptureSessionWasInterrupted] {
            observers.append(NotificationCenter.default.addObserver(forName: name, object: session, queue: .main) { [weak self] _ in
                guard let self = self, !self.closed else { return }
                self.cancelPendingStart()
                self.output.pause()
            })
        }
    }

    /// Releases native session resources and completes after texture disposal.
    func dispose(completion: @escaping () -> Void) {
        guard !closed else {
            completion()
            return
        }
        closed = true
        receiver?.close()
        cancelPendingStart()
        torchObserver?.invalidate()
        torchObserver = nil
        if let observer = orientationObserver { NotificationCenter.default.removeObserver(observer) }
        observers.forEach(NotificationCenter.default.removeObserver)
        observers.removeAll()
        queue.async {
            self.receiver?.close()
            self.receiver = nil
            self.videoOutput?.setSampleBufferDelegate(nil, queue: nil)
            if let session = self.session, session.isRunning { session.stopRunning() }
            self.session = nil
            self.camera = nil
            self.videoOutput = nil
            DispatchQueue.main.async {
                self.output.dispose()
                completion()
            }
        }
    }

    /// Runs a camera operation synchronously on the session queue, including calls from that queue.
    private func sync<T>(_ action: () throws -> T) rethrows -> T {
        if DispatchQueue.getSpecific(key: queueKey) != nil { return try action() }
        return try queue.sync(execute: action)
    }
}

/// A camera preparation or first-frame request that may finish or be cancelled once.
private final class CameraRequest {
    /// Protects access to the pending response from the session and main queues.
    private let lock = NSLock()

    /// Callback that receives the startup error or nil on success, at most once.
    private var completion: ((Error?) -> Void)?

    /// Whether the request still has an unfinished response.
    var active: Bool {
        lock.lock()
        defer {
            lock.unlock()
        }
        return completion != nil
    }

    init(_ completion: @escaping (Error?) -> Void) {
        self.completion = completion
    }

    /// Reports success, failure or cancellation once. Further completion attempts have no effect.
    func finish(_ error: Error?) {
        lock.lock()
        let callback = completion
        completion = nil
        lock.unlock()
        callback?(error)
    }
}
