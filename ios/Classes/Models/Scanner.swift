import AVFoundation
import Foundation
import UIKit

/// Coordinates camera ownership, recognition and resource lifetime on the main thread.
/// Suspends camera work while the application is backgrounded.
final class Scanner {
    /// Camera ownership request that retains the desired settings and viewport throughout capture.
    private final class Capture {
        /// Logical owner of this camera request.
        let viewId: Int64
        /// Latest viewport dimensions, including changes during startup.
        private(set) var size: CGSize
        /// Immutable settings captured when ownership was requested.
        let configuration: ScannerConfiguration
        /// Adjustments and rejections specific to this capture attempt.
        let report = CameraSettingsReport()
        /// One-time callback receiving a startup error or nil when capture is ready.
        private var completion: ((Error?) -> Void)?

        /// Whether this capture is still awaiting a startup result.
        var isPending: Bool { completion != nil }

        init(viewId: Int64, size: CGSize, configuration: ScannerConfiguration, completion: @escaping (Error?) -> Void) {
            self.viewId = viewId
            self.size = size
            self.configuration = configuration
            self.completion = completion
        }

        /// Retains geometry for the next camera configuration.
        func updateGeometry(_ size: CGSize) {
            self.size = size
        }

        /// Delivers the response at most once, including during reentrant callbacks.
        func complete(_ error: Error?) {
            let reply = completion
            completion = nil
            reply?(error)
        }
    }

    /// Current camera owner, including a request still waiting for activation.
    private var selected: Capture?
    /// Adjustments for the selected capture, available after successful setup.
    /// An exact match or an absent capture yields nil.
    var captureAdjustments: [String: Any]? { selected?.report.reply }

    /// Shared native camera retained across ownership handoffs.
    private var camera: CameraPreviewing?

    /// Recognition settings and analyzer shared across camera handoffs.
    private let recognition: BarcodeRecognition

    /// Last acknowledged settings of the shared camera.
    private var appliedConfiguration: ScannerConfiguration?
    /// Preview geometry acknowledged with the camera settings.
    private var appliedGeometry: CGSize?
    /// Whether the next capture needs to restore autofocus after a focus gesture or geometry change.
    private var focusNeedsReset = true

    /// In-flight camera disposal and callbacks waiting for it to finish.
    private var disposal: HardwareDisposal?

    /// Whether the scanner has permanently stopped accepting camera work.
    private var isReleased = false

    /// Whether application lifecycle currently prevents capture.
    private var isBackgrounded = UIApplication.shared.applicationState == .background

    /// Called on the main thread with the current consumer ID and a recognized barcode.
    private let onScanResult: (Int64, [ScannerBarcode]) -> Void

    /// Called with new preview metadata, or nil when the current camera output is withdrawn.
    private let onPreviewChanged: (CameraPreviewDescription?) -> Void

    /// Factory for the shared camera session used across captures.
    private let cameraFactory: () -> CameraPreviewing

    /// Called before camera setup to obtain the current permission decision.
    private let requestPermission: (@escaping (Bool) -> Void) -> Void

    /// Notification center used for application lifecycle observation.
    private let notificationCenter: NotificationCenter

    /// Observer tokens for app background and foreground transitions.
    private var observers: [NSObjectProtocol] = []

    init(onScanResult: @escaping (Int64, [ScannerBarcode]) -> Void,
         onPreviewChanged: @escaping (CameraPreviewDescription?) -> Void = { _ in },
         notificationCenter: NotificationCenter = .default,
         cameraFactory: @escaping () -> CameraPreviewing,
         analyzerFactory: @escaping (Int, Int, CropRect) -> BarcodeAnalyzing,
         requestPermission: @escaping (@escaping (Bool) -> Void) -> Void = Scanner.requestCameraPermission) {
        self.onScanResult = onScanResult
        self.onPreviewChanged = onPreviewChanged
        self.cameraFactory = cameraFactory
        recognition = BarcodeRecognition(factory: analyzerFactory)
        self.requestPermission = requestPermission
        self.notificationCenter = notificationCenter
        observers = [notificationCenter.addObserver(forName: UIApplication.didEnterBackgroundNotification,
            object: nil, queue: .main) { [weak self] _ in
                self?.isBackgrounded = true
                self?.pauseCamera(retainPreview: true, completion: {})
            }, notificationCenter.addObserver(forName: UIApplication.willEnterForegroundNotification,
            object: nil, queue: .main) { [weak self] _ in self?.isBackgrounded = false }]
    }

    /// Runs immediately on main or dispatches the action there.
    private static func onMain(_ action: @escaping () -> Void) {
        if Thread.isMainThread { action() } else { DispatchQueue.main.async(execute: action) }
    }

    /// Reports whether the app has camera access, prompting the user when permission is undetermined.
    private static func requestCameraPermission(_ completion: @escaping (Bool) -> Void) {
        switch AVCaptureDevice.authorizationStatus(for: .video) {
        case .authorized: completion(true)
        case .notDetermined: AVCaptureDevice.requestAccess(for: .video, completionHandler: completion)
        default: completion(false)
        }
    }

    /// Updates the preview geometry of the current camera owner.
    func updateGeometry(viewId: Int64, size: CGSize) throws {
        guard let consumer = selected, consumer.viewId == viewId else { throw MlKitPluginError.cameraSessionDisposed }
        if appliedGeometry != size { focusNeedsReset = true }
        consumer.updateGeometry(size)
        camera?.updateGeometry(size)
        appliedGeometry = size
    }

    /// Requests camera ownership with the supplied settings and viewport.
    /// Completion receives a startup error or nil when capture is ready.
    func captureCamera(viewId: Int64, configuration: ScannerConfiguration, geometry: CGSize, completion: @escaping (Error?) -> Void) {
        guard !isReleased, !isBackgrounded else {
            completion(MlKitPluginError.cameraSessionDisposed)
            return
        }
        releaseCapture()
        let request = Capture(viewId: viewId, size: geometry, configuration: configuration, completion: completion)
        selected = request
        requestPermission { [weak self, weak request] granted in
            Self.onMain {
                guard let self = self, let request = request, self.isCurrent(request) else { return }
                guard granted else {
                    self.finish(request, error: MlKitPluginError.authorizationCameraError)
                    return
                }
                self.prepareCamera(request)
            }
        }
    }

    /// Revokes the owner immediately; the shared texture and running camera survive a handoff.
    func releaseCapture() {
        guard let previous = selected else { return }
        selected = nil
        if previous.isPending { appliedConfiguration = nil }
        recognition.stop(camera: camera)
        camera?.cancelPendingStart()
        previous.complete(MlKitPluginError.cameraSessionDisposed)
    }

    /// Stops capture and keeps the last frame only for a visible paused preview.
    func pauseCamera(retainPreview: Bool, completion: @escaping () -> Void) {
        if isBackgrounded { appliedConfiguration = nil }
        focusNeedsReset = true
        releaseCapture()
        guard let camera = camera else {
            completion()
            return
        }
        camera.pauseCamera(retainPreview: retainPreview, completion: completion)
    }

    /// Applies autofocus and exposure modes at the recognition-area center.
    func focus(locked: Bool) throws {
        guard selected != nil, !isBackgrounded, let camera = camera else { throw MlKitPluginError.cameraIsNotInitialized }
        try camera.focus(locked: locked)
        focusNeedsReset = true
    }

    /// Applies the supplied controls and retains their accepted values for later captures.
    /// Returns adjustments and rejection details, or nil for an exact match.
    /// Throws if the session is unavailable or a control failure prevents confirmation.
    func applySettings(fps: Int32?, crop: CropRect?, zoom: Double?, torch: Bool?) throws -> [String: Any]? {
        guard var settings = appliedConfiguration else { throw MlKitPluginError.cameraIsNotInitialized }
        let report = CameraSettingsReport()
        try control { camera in
            if let fps = fps {
                settings.apply(fps: fps)
                try report.frameRate(settings.stream, camera: camera)
                report.recordStream(settings.stream, camera: camera)
            }
            if let crop = crop { try self.setCropArea(cropRect: crop) }
            if let zoom = zoom { try report.zoom(zoom, camera: camera) }
            if let torch = torch { try report.torch(torch, camera: camera) }
        }
        settings.apply(zoomRatio: zoom, torchEnabled: torch, cropRect: crop)
        settings.acknowledge(report)
        appliedConfiguration = settings
        return report.reply
    }

    /// Applies the desired torch state to the active camera.
    func setTorch(enabled: Bool) throws {
        try control {
            try $0.setFlash(enabled)
        }
        appliedConfiguration?.apply(torchEnabled: enabled)
    }

    /// Changes the timing of the current stream without replacing its receiver.
    func setFrameRate(_ fps: Int32) throws {
        guard var stream = appliedConfiguration?.stream else { throw MlKitPluginError.cameraIsNotInitialized }
        stream.fps = fps
        try control { try $0.setFrameRate(stream) }
        appliedConfiguration?.apply(fps: fps)
    }

    /// Applies an absolute zoom factor to the selected camera.
    func setZoomRatio(value: Double) throws {
        try control {
            try $0.setZoomRatio(value)
        }
        appliedConfiguration?.apply(zoomRatio: value)
    }

    /// Updates the normalized area used for focus and recognition.
    func setCropArea(cropRect: CropRect) throws {
        if appliedConfiguration?.cropRect != cropRect { focusNeedsReset = true }
        camera?.setCropArea(cropRect)
        recognition.updateCrop(cropRect)
        appliedConfiguration?.apply(cropRect: cropRect)
    }

    /// Sets the recognition cooldown in milliseconds after a successful scan.
    func updateScanPeriod(delay: Int) throws {
        recognition.updateDelay(delay)
    }

    /// Starts barcode delivery with a cooldown of `delay` milliseconds after each success.
    func startScan(delay: Int) throws {
        guard let consumer = selected, let camera = camera else { return }
        recognition.start(camera: camera, formats: consumer.configuration.barcodeFormats, delay: delay) { [weak self, weak consumer] barcodes in
            guard let self = self, let consumer = consumer, self.selected === consumer, !self.isReleased else { return }
            self.onScanResult(consumer.viewId, barcodes)
        }
    }

    /// Cancels the current barcode subscription and suppresses queued deliveries.
    func cancelScan() throws {
        recognition.stop(camera: camera)
    }

    /// Releases camera and recognition resources, notifying all waiting callers.
    func disposeResources(completion: @escaping () -> Void) {
        releaseCapture()
        if let disposal = disposal {
            disposal.onComplete(completion)
            return
        }
        let previous = camera
        camera = nil
        recognition.reset()
        appliedConfiguration = nil
        appliedGeometry = nil
        guard let previous = previous else {
            onPreviewChanged(nil)
            completion()
            return
        }
        dispose(previous, completion: completion)
    }

    /// Permanently releases scanner ownership, observers, and camera resources.
    func release() {
        guard !isReleased else { return }
        isReleased = true
        observers.forEach(notificationCenter.removeObserver)
        observers.removeAll()
        disposeResources(completion: {})
    }

    /// Acquires an initialized camera for the current request, waiting for any previous disposal to finish.
    private func prepareCamera(_ request: Capture) {
        if let disposal = disposal {
            disposal.onComplete { [weak self, weak request] in
                guard let self = self, let request = request, self.isCurrent(request) else { return }
                self.prepareCamera(request)
            }
            return
        }
        if let camera = camera, camera.isInitialized {
            activate(request, camera: camera)
            return
        }
        // An incomplete initialization belongs to the previous request and cannot be reused.
        if let previous = camera {
            camera = nil
            dispose(previous) { [weak self, weak request] in
                guard let self = self, let request = request, self.isCurrent(request) else { return }
                self.prepareCamera(request)
            }
            return
        }
        let device = cameraFactory()
        camera = device
        device.cameraPreviewDelegate = self
        device.initCamera(request.configuration.camera) { [weak self, weak request, weak device] error in
            Self.onMain {
                guard let self = self, let request = request, let device = device,
                      self.isCurrent(request), self.camera === device else { return }
                if let error = error { self.finish(request, error: error) }
                else { self.activate(request, camera: device) }
            }
        }
    }

    /// Releases the camera and notifies callers when disposal completes.
    private func dispose(_ camera: CameraPreviewing, completion: @escaping () -> Void) {
        let operation = HardwareDisposal()
        disposal = operation
        operation.onComplete(completion)
        onPreviewChanged(nil)
        camera.dispose { [weak self] in
            guard let self = self else { return }
            if self.disposal === operation { self.disposal = nil }
            operation.finish()
        }
    }

    /// Starts capture with the requested stream and recognition settings.
    private func activate(_ request: Capture, camera: CameraPreviewing) {
        let prepared: (Error?) -> Void = { [weak self, weak request, weak camera] error in
            guard let self = self, let request = request, let camera = camera, self.isCurrent(request) else { return }
            if let error = error {
                self.appliedConfiguration = nil
                let failure: Error
                if let cameraError = error as? CameraError {
                    failure = cameraError.contextualize(viewId: request.viewId)
                } else { failure = error }
                self.finish(request, error: failure)
                return
            }
            request.report.recordStream(request.configuration.stream, camera: camera)
            self.appliedConfiguration = request.configuration
            self.appliedConfiguration?.acknowledge(request.report)
            self.appliedGeometry = request.size
            self.focusNeedsReset = false
            self.recognition.prepare(request.configuration.cropRect)
            camera.resumeCamera(previewEnabled: request.configuration.stream.previewEnabled) { [weak self, weak request] error in
                guard let self = self, let request = request, self.isCurrent(request) else { return }
                let failure = error.map { error -> Error in
                    if error is MlKitPluginError { return error }
                    if let cameraError = error as? CameraError {
                        return cameraError.contextualize(viewId: request.viewId)
                    }
                    return CameraError(message: "Failed to start camera preview", viewId: request.viewId, underlyingError: error)
                }
                if error != nil { self.appliedConfiguration = nil }
                self.finish(request, error: failure)
            }
        }
        prepare(request, camera: camera, completion: prepared)
    }

    /// Prepares the camera, applying only settings that differ from acknowledged values.
    private func prepare(_ request: Capture, camera: CameraPreviewing, completion: @escaping (Error?) -> Void) {
        guard let previous = appliedConfiguration, previous.camera == request.configuration.camera,
              previous.stream.resolution == request.configuration.stream.resolution else {
            appliedConfiguration = nil
            camera.prepare(request.configuration, geometry: request.size, report: request.report, completion: completion)
            return
        }
        let next = request.configuration
        let geometryChanged = appliedGeometry != request.size
        appliedConfiguration = nil
        do {
            if previous.stream.fps != next.stream.fps { try request.report.frameRate(next.stream, camera: camera) }
            if geometryChanged { camera.updateGeometry(request.size) }
            if previous.cropRect != next.cropRect { camera.setCropArea(next.cropRect) }
            if previous.zoomRatio != next.zoomRatio { try request.report.zoom(next.zoomRatio, camera: camera) }
            if previous.torchEnabled != next.torchEnabled || camera.isTorchActive != next.torchEnabled {
                try request.report.torch(next.torchEnabled, camera: camera)
            }
            if focusNeedsReset || geometryChanged || previous.cropRect != next.cropRect { camera.resetFocus() }
            completion(nil)
        } catch { completion(error) }
    }

    /// Runs a selected-camera control with consistent error context.
    private func control(_ action: (CameraPreviewing) throws -> Void) throws {
        guard selected != nil, !isBackgrounded, let camera = camera else { throw MlKitPluginError.cameraIsNotInitialized }
        do { try action(camera) }
        catch let error as MlKitPluginError { appliedConfiguration = nil; throw error }
        catch let error as CameraError { appliedConfiguration = nil; throw error.contextualize(viewId: selected?.viewId) }
        catch { appliedConfiguration = nil; throw CameraError(message: "Camera operation failed", viewId: selected?.viewId, underlyingError: error) }
    }

    /// Whether this request still owns the camera and awaits a startup result.
    private func isCurrent(_ request: Capture) -> Bool {
        !isReleased && selected === request && request.isPending
    }

    /// Reports the current capture's startup result at most once.
    private func finish(_ request: Capture, error: Error?) {
        guard selected === request else { return }
        request.complete(error)
    }

    /// Removes any lifecycle observers still registered at deallocation.
    deinit {
        observers.forEach(notificationCenter.removeObserver)
    }
}

/// Maintains a lazy recognizer across camera handoffs, independent of the current owner.
private final class BarcodeRecognition {
    /// Creates a recognizer when the current one cannot serve the requested formats.
    private let factory: (Int, Int, CropRect) -> BarcodeAnalyzing
    /// Reusable backend shared by successive subscriptions with the same formats.
    private var analyzer: BarcodeAnalyzing?
    /// Normalized recognition area, or nil until camera preparation succeeds.
    private var crop: CropRect?

    init(factory: @escaping (Int, Int, CropRect) -> BarcodeAnalyzing) {
        self.factory = factory
    }

    /// Sets the initial recognition area for a prepared camera, including before the first scan.
    func prepare(_ crop: CropRect) {
        self.crop = crop
        analyzer?.updateCropRect(cropRect: crop)
    }

    /// Changes the region for subsequent frames only if a camera has been prepared.
    func updateCrop(_ crop: CropRect) {
        if self.crop != nil { prepare(crop) }
    }

    /// Sets the cooldown in milliseconds after a successful recognition on the existing backend.
    func updateDelay(_ delay: Int) {
        analyzer?.setDelay(delay: delay)
    }

    /// Attaches a new result subscription to the prepared camera, replacing any previous subscription.
    func start(camera: CameraPreviewing, formats: Int, delay: Int, onResult: @escaping ([ScannerBarcode]) -> Void) {
        guard let crop = crop else { return }
        let backend: BarcodeAnalyzing
        if let current = analyzer, current.barcodeFormats == formats {
            backend = current
            backend.setDelay(delay: delay)
        } else {
            backend = factory(formats, delay, crop)
            analyzer = backend
        }
        let listener = backend.subscribe(onResult)
        camera.recognitionHandler = backend.input(for: listener)
    }

    /// Cancels result delivery and detaches frame input while keeping the analyzer available for reuse.
    func stop(camera: CameraPreviewing?) {
        analyzer?.unsubscribe()
        camera?.recognitionHandler = nil
    }

    /// Discards the backend and crop after scanning stops. A new camera must be prepared before scanning resumes.
    func reset() {
        analyzer = nil
        crop = nil
    }
}

/// Coalesces work waiting for one shared camera disposal.
private final class HardwareDisposal {
    /// Callbacks awaiting native camera disposal on the main thread.
    private var callbacks: [() -> Void] = []

    /// Registers work that must wait for the current camera to finish releasing its resources.
    func onComplete(_ callback: @escaping () -> Void) {
        callbacks.append(callback)
    }

    /// Runs the waiting callbacks once in registration order on the main thread.
    func finish() {
        let pending = callbacks
        callbacks.removeAll()
        pending.forEach { $0() }
    }
}

extension Scanner: CameraPreviewDelegate {
    /// Forwards preview changes only from the currently owned camera.
    func onPreviewChanged(_ camera: CameraPreviewing, description: CameraPreviewDescription?) {
        guard self.camera === camera, !isReleased else { return }
        onPreviewChanged(description)
    }

    /// Whether an active owner is ready for focus control.
    func canApplyFocus() -> Bool {
        selected?.isPending == false && !isReleased
    }
}
