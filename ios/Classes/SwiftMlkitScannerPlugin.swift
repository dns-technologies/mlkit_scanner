import Flutter
import UIKit

/// Routes scanner commands and events within engine and capture lifetimes.
public final class SwiftMlkitScannerPlugin: NSObject, FlutterPlugin {
    /// Method channel for this Flutter engine.
    private let channel: FlutterMethodChannel

    /// Texture registry owned by this Flutter engine.
    private let textures: FlutterTextureRegistry

    /// Active capture lease, accessed on main.
    private var selected: CaptureLease?

    /// Subscription ID for the shared native preview stream, or nil while unsubscribed.
    private var previewId: String?

    /// Latest shared preview description, cached on main.
    private var preview: [String: Any]?

    /// Whether the plugin has detached from its Flutter engine.
    private var isDisposed = false

    /// Scanner shared across captures, with events scoped to the current owner.
    private lazy var scanner = Scanner(
        onScanResult: { [weak self] viewId, barcodes in
            guard let self = self, let lease = self.selected, lease.viewId == viewId,
                  let subscriptionId = lease.activeSubscriptionId else { return }
            self.channel.invokeMethod("onScanResult", arguments: [
                "viewId": viewId, "captureId": lease.id, "subscriptionId": subscriptionId,
                "barcodes": barcodes.map { $0.toJson() }])
        }, onTorchChanged: { [weak self] viewId, enabled in
            guard let self = self, let lease = self.selected, lease.viewId == viewId else { return }
            self.channel.invokeMethod("changeTorchStateMethod",
                arguments: ["viewId": viewId, "captureId": lease.id, "value": enabled])
        }, onPreviewChanged: { [weak self] description in
            self?.publishPreview(description)
        }, cameraFactory: { [unowned self] in
            let output: CameraPreviewOutput = CameraTextureOutput(registry: self.textures)
            return CameraPreview(output: output)
        }, analyzerFactory: { formats, delay, crop in
            MlkitBarcodeScanner(delay: delay, cropRect: crop, barcodeFormats: formats)
        })

    init(channel: FlutterMethodChannel, textures: FlutterTextureRegistry, scanner: Scanner? = nil) {
        self.channel = channel
        self.textures = textures
        super.init()
        if let scanner = scanner { self.scanner = scanner }
    }

    /// Registers one scanner plugin instance with the Flutter engine.
    public static func register(with registrar: FlutterPluginRegistrar) {
        let channel = FlutterMethodChannel(name: PluginConstants.channelName, binaryMessenger: registrar.messenger())
        let instance = SwiftMlkitScannerPlugin(channel: channel, textures: registrar.textures())
        registrar.publish(instance)
        registrar.addMethodCallDelegate(instance, channel: channel)
    }

    /// Encodes texture geometry and frame availability for the platform channel.
    static func previewArguments(_ metadata: CameraPreviewDescription) -> [String: Any] {
        let state: String
        switch metadata.state {
        case .streaming: state = "streaming"
        case .paused: state = "paused"
        }
        return ["textureId": metadata.textureId, "width": metadata.width, "height": metadata.height,
            "rotationDegrees": metadata.rotationDegrees, "mirrored": metadata.mirrored, "state": state]
    }

    /// Revokes active responses and releases resources when the engine detaches.
    public func detachFromEngine(for registrar: FlutterPluginRegistrar) {
        closeSelected()
        isDisposed = true
        previewId = nil
        scanner.release()
    }

    /// Handles a scanner command and delivers its result through the supplied Flutter reply.
    public func handle(_ call: FlutterMethodCall, result reply: @escaping FlutterResult) {
        guard !isDisposed else { return }
        do {
            let values = call.arguments as? [String: Any] ?? [:]
            switch call.method {
            case "subscribePreview":
                guard let id = values["subscriptionId"] as? String, !id.isEmpty else { throw MlKitPluginError.invalidArguments }
                previewId = id
                reply(["description": preview as Any? ?? NSNull()])
            case "unsubscribePreview":
                if previewId == values["subscriptionId"] as? String { previewId = nil }
                reply(nil)
            case "capture":
                try capture(values, result: reply)
            case "release":
                if selected?.id == values["captureId"] as? String { closeSelected() }
                reply(nil)
            case "disposeScanner":
                closeSelected()
                scanner.disposeResources { [weak self] in
                    self?.publishPreview(nil)
                    reply(nil)
                }
            case "getAvailableCameras":
                reply(CameraUtil.availableCameras())
            default:
                try executeScoped(call.method, values: values, reply: reply)
            }
        } catch { reply(FlutterError.scannerError(error)) }
    }

    /// Runs a command for the current capture and rejects requests from former owners.
    private func executeScoped(_ method: String, values: [String: Any], reply: @escaping FlutterResult) throws {
        guard let lease = selected, lease.id == values["captureId"] as? String else {
            throw MlKitPluginError.cameraSessionDisposed
        }
        switch method {
        case "pauseCameraMethod":
            let retainPreview = try values.requireBoolean("retainPreview")
            let pending = lease.reply(reply)
            scanner.pauseCamera(retainPreview: retainPreview) { pending(nil) }
            return
        case "updatePreviewGeometry":
            try scanner.updateGeometry(viewId: lease.viewId, size: values.requireSize())
        case "focus":
            try scanner.focus(locked: values.requireBoolean("locked"))
        case "startScan":
            guard let id = values["subscriptionId"] as? String else { throw MlKitPluginError.invalidArguments }
            let delay = try values.requireInt("delay")
            guard delay >= 0 else { throw MlKitPluginError.invalidArguments }
            try lease.startScan(id, delay: delay, scanner: scanner)
        case "cancelScan":
            lease.cancelScan()
            try scanner.cancelScan()
        case "setZoomRatio":
            try scanner.setZoomRatio(value: values.requireFiniteDouble("value"))
        case "updateCameraSettings":
            try applyCameraSettings(values)
        case "toggleFlash":
            try scanner.setTorch(enabled: values.requireBoolean("value"))
        case "setScanDelay":
            let delay = try values.requireInt("delay")
            if lease.configured { try scanner.updateScanPeriod(delay: delay) }
            else { lease.updatePendingDelay(delay) }
        case "setCropAreaMethod":
            try scanner.setCropArea(cropRect: CropRect(arguments: values.requireMap("cropRect")))
        default:
            reply(FlutterMethodNotImplemented)
            return
        }
        reply(nil)
    }

    /// Applies a batch of camera controls. Invalid arguments leave all controls unchanged.
    private func applyCameraSettings(_ values: [String: Any]) throws {
        let fps = values.keys.contains("fps") ? try CameraStreamOptions.requireFrameRate(values) : nil
        let zoom = values.keys.contains("zoomRatio") ? try values.requireFiniteDouble("zoomRatio") : nil
        let torch = values.keys.contains("torchEnabled") ? try values.requireBoolean("torchEnabled") : nil
        let crop = values.keys.contains("cropRect") ? try CropRect(arguments: values.requireMap("cropRect")) : nil

        if let fps = fps { try scanner.setFrameRate(fps) }
        if let crop = crop { try scanner.setCropArea(cropRect: crop) }
        if let zoom = zoom { try scanner.setZoomRatio(value: zoom) }
        if let torch = torch { try scanner.setTorch(enabled: torch) }
    }

    /// Acquires camera ownership with a complete camera and recognition snapshot.
    private func capture(_ values: [String: Any], result: @escaping FlutterResult) throws {
        let viewId = try values.requireInt64("viewId")
        guard viewId >= 0, let id = values["captureId"] as? String, !id.isEmpty else { throw MlKitPluginError.invalidArguments }
        let settings = try ScannerConfiguration(arguments: values["configuration"])
        let geometry = try values.requireMap("geometry").requireSize()
        let delay = try values.requireInt("delay")
        guard delay >= 0 else { throw MlKitPluginError.invalidArguments }
        let scanId = values["subscriptionId"]
        if let scanId = scanId, !(scanId is NSNull) {
            guard let value = scanId as? String, !value.isEmpty else { throw MlKitPluginError.invalidArguments }
        }
        let lease: CaptureLease
        if let current = selected, current.id == id {
            guard current.viewId == viewId else { throw MlKitPluginError.invalidArguments }
            lease = current
        } else {
            closeSelected()
            lease = CaptureLease(viewId: viewId, id: id)
            selected = lease
        }
        lease.beginCapture(subscriptionId: scanId as? String, delay: delay)
        let pending = lease.reply(result)
        scanner.captureCamera(viewId: viewId, configuration: settings, geometry: geometry) { [weak self, weak lease] error in
            guard let self = self, let lease = lease else { return }
            guard self.selected === lease else { return }
            do {
                if let error = error { throw error }
                try lease.finishCapture(scanner: self.scanner)
                pending(nil)
            } catch { pending(FlutterError.scannerError(error)) }
        }
    }

    /// Releases camera ownership and cancels outstanding capture work.
    private func closeSelected() {
        guard let previous = selected else { return }
        selected = nil
        previous.close()
        scanner.releaseCapture()
    }

    /// Publishes preview changes and keeps the latest snapshot for new subscriptions.
    private func publishPreview(_ metadata: CameraPreviewDescription?) {
        let description = metadata.map(Self.previewArguments)
        preview = description
        guard let id = previewId else { return }
        channel.invokeMethod("onPreviewState", arguments: ["subscriptionId": id, "description": description as Any? ?? NSNull()])
    }
}

/// Main-thread ownership lifetime for camera commands and barcode delivery.
private final class CaptureLease {
    /// Unique identifier of this capture lifetime.
    let id: String
    /// Identity of the camera consumer.
    let viewId: Int64
    /// Recognition subscription and cooldown awaiting successful camera startup.
    private var pendingScan: (id: String, delay: Int)?
    /// Identifies the subscription eligible to receive results, or nil during startup and cancellation.
    private(set) var activeSubscriptionId: String?
    /// Whether the camera is ready to start a new scan immediately.
    private(set) var configured = false
    /// Outstanding Flutter replies for camera startup and pause operations.
    private var replies: [UUID: FlutterResult] = [:]

    init(viewId: Int64, id: String) {
        self.viewId = viewId
        self.id = id
    }

    /// Suspends delivery from the old subscription and retains the scan requested for this capture.
    func beginCapture(subscriptionId: String?, delay: Int) {
        configured = false
        activeSubscriptionId = nil
        pendingScan = subscriptionId.map { (id: $0, delay: delay) }
    }

    /// Marks the camera ready and starts the latest pending scan unless it was cancelled.
    func finishCapture(scanner: Scanner) throws {
        configured = true
        try activatePendingScan(scanner)
    }

    /// Replaces the current scan and defers recognition until camera setup succeeds.
    func startScan(_ id: String, delay: Int, scanner: Scanner) throws {
        guard !id.isEmpty else { throw MlKitPluginError.invalidArguments }
        activeSubscriptionId = nil
        pendingScan = (id, delay)
        try scanner.cancelScan()
        if configured { try activatePendingScan(scanner) }
    }

    /// Changes the cooldown in milliseconds for a scan still waiting for the camera.
    func updatePendingDelay(_ delay: Int) {
        pendingScan?.delay = delay
    }

    /// Revokes result delivery and cancels pending startup without releasing the camera.
    func cancelScan() {
        pendingScan = nil
        activeSubscriptionId = nil
    }

    /// Starts the queued scan and enables delivery only if the request survives synchronous callbacks.
    private func activatePendingScan(_ scanner: Scanner) throws {
        guard let scan = pendingScan else { return }
        try scanner.startScan(delay: scan.delay)
        // A synchronous callback may have cancelled or replaced this request.
        guard pendingScan?.id == scan.id else { return }
        pendingScan = nil
        activeSubscriptionId = scan.id
    }

    /// Returns a single-use reply. Closing the capture fails any reply still pending.
    func reply(_ result: @escaping FlutterResult) -> FlutterResult {
        let token = UUID()
        replies[token] = result
        return { [weak self] value in
            let callback = self?.replies.removeValue(forKey: token)
            callback?(value)
        }
    }

    /// Revokes result delivery and fails only the calls that are still pending.
    func close() {
        cancelScan()
        let pending = replies.values
        replies.removeAll()
        let error = MlKitPluginError.cameraSessionDisposed
        for reply in pending {
            reply(FlutterError(code: error.rawValue, message: error.localizedDescription, details: nil))
        }
    }
}
