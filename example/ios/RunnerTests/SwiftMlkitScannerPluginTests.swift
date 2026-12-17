import Flutter
import CoreMedia
import XCTest
@testable import mlkit_scanner

final class SwiftMlkitScannerPluginTests: XCTestCase {
    /// Sequence number for independent capture IDs within one test.
    private var nextCapture = 0

    // MARK: - Preview and capture ownership

    func testPreviewMetadataPreservesTheChannelRepresentation() {
        let preview = CameraPreviewDescription(textureId: 42, width: 720, height: 1280, state: .streaming)
        let expected: [String: Any] = ["textureId": Int64(42), "width": 720, "height": 1280,
            "rotationDegrees": 0, "mirrored": false, "state": "streaming"]
        XCTAssertEqual(SwiftMlkitScannerPlugin.previewArguments(preview) as NSDictionary, expected as NSDictionary)

        var paused = preview
        paused.pause()
        XCTAssertEqual(SwiftMlkitScannerPlugin.previewArguments(paused)["state"] as? String, "paused")
    }

    func testInvalidGeometryPreservesTheActiveViewport() {
        let registry = RecordingTextureRegistry()
        let camera = PluginTestCamera()
        let plugin = makePlugin(registry, camera: camera)
        let capture = capture(plugin, viewId: 1)

        XCTAssertEqual((call(plugin, "updatePreviewGeometry", ["captureId": capture, "width": 0, "height": 240]) as? FlutterError)?.code,
            MlKitPluginError.invalidArguments.rawValue)
        XCTAssertEqual(camera.geometries, [CGSize(width: 1, height: 1)])
        XCTAssertNil(call(plugin, "updatePreviewGeometry", ["captureId": capture, "width": 320.5, "height": 240.25]))
        XCTAssertEqual(camera.geometries.last, CGSize(width: 320.5, height: 240.25))
        _ = call(plugin, "disposeScanner")
    }

    func testBatchedSettingsRejectAnObsoleteLeaseBeforeValidation() {
        let plugin = makePlugin(RecordingTextureRegistry())
        let old = capture(plugin, viewId: 1)
        let current = capture(plugin, viewId: 1)
        XCTAssertEqual((call(plugin, "updateCameraSettings", ["captureId": old, "torchEnabled": 1]) as? FlutterError)?.code,
            MlKitPluginError.cameraSessionDisposed.rawValue)
        XCTAssertEqual((call(plugin, "updateCameraSettings", ["captureId": current, "torchEnabled": 1]) as? FlutterError)?.code,
            MlKitPluginError.invalidArguments.rawValue)
        _ = call(plugin, "disposeScanner")
    }

    func testCaptureReplacesOwnershipWithoutReinitializingTheCamera() {
        let camera = PluginTestCamera()
        let plugin = makePlugin(RecordingTextureRegistry(), camera: camera)
        let first = capture(plugin, viewId: 1)
        let second = capture(plugin, viewId: 2)

        XCTAssertEqual((call(plugin, "setScanDelay", ["captureId": first, "delay": 250]) as? FlutterError)?.code,
            MlKitPluginError.cameraSessionDisposed.rawValue)
        XCTAssertNil(call(plugin, "setScanDelay", ["captureId": second, "delay": 250]))
        XCTAssertEqual(camera.initializations, 1)
        XCTAssertNil(call(plugin, "disposeScanner") as? FlutterError)
    }
    func testStaleLeaseCannotPauseCurrentOwner() {
        let plugin = makePlugin(RecordingTextureRegistry())
        let old = capture(plugin, viewId: 1)
        let current = capture(plugin, viewId: 1)
        XCTAssertEqual((call(plugin, "pauseCameraMethod", ["captureId": old, "retainPreview": true]) as? FlutterError)?.code,
            MlKitPluginError.cameraSessionDisposed.rawValue)
        _ = call(plugin, "release", ["captureId": old])
        XCTAssertNil(call(plugin, "pauseCameraMethod", ["captureId": current, "retainPreview": true]))
        _ = call(plugin, "disposeScanner")
    }
    func testStalePreviewUnsubscribeCannotWithdrawCurrentStream() {
        let messenger = TestBinaryMessenger()
        let plugin = makePlugin(RecordingTextureRegistry(), messenger: messenger)
        let first = call(plugin, "subscribePreview", ["subscriptionId": "old"]) as! [String: Any]
        XCTAssertTrue(first["description"] is NSNull)
        _ = call(plugin, "subscribePreview", ["subscriptionId": "active"])
        _ = call(plugin, "unsubscribePreview", ["subscriptionId": "old"])
        _ = call(plugin, "disposeScanner")

        XCTAssertEqual(messenger.calls.count, 1)
        XCTAssertEqual(messenger.calls.first?.method, "onPreviewState")
        let arguments = messenger.calls.first?.arguments as? [String: Any]
        XCTAssertEqual(arguments?["subscriptionId"] as? String, "active")
        XCTAssertTrue(arguments?["description"] is NSNull)

        _ = call(plugin, "unsubscribePreview", ["subscriptionId": "active"])
        _ = call(plugin, "disposeScanner")
        XCTAssertEqual(messenger.calls.count, 1)
    }

    // MARK: - Recognition subscriptions

    func testScanCanBeCancelledAndRestartedWithoutReacquiringCamera() throws {
        let camera = PluginTestCamera()
        let analyzer = PluginTestAnalyzer()
        var owners: [Int64] = []
        var frames: [[String]] = []
        let plugin = makePlugin(RecordingTextureRegistry(), camera: camera, analyzer: analyzer,
            onScanResult: { owner, barcodes in
                owners.append(owner)
                frames.append(barcodes.map { $0.rawValue })
            })
        defer { _ = call(plugin, "disposeScanner") }
        let capture = capture(plugin, viewId: 1)
        XCTAssertNil(call(plugin, "startScan", ["captureId": capture, "subscriptionId": "first", "delay": 0]))
        let previous = try XCTUnwrap(analyzer.subscription)
        let barcode = ScannerBarcode(rawValue: "test", displayValue: nil, format: 256, valueType: 7)
        previous.deliver([barcode])

        XCTAssertNil(call(plugin, "cancelScan", ["captureId": capture]))
        XCTAssertNil(analyzer.subscription)
        XCTAssertNil(camera.recognitionHandler)
        previous.deliver([barcode])
        XCTAssertEqual(owners, [1])

        XCTAssertNil(call(plugin, "startScan", ["captureId": capture, "subscriptionId": "second", "delay": 0]))
        let current = try XCTUnwrap(analyzer.subscription)
        XCTAssertFalse(current === previous)
        previous.deliver([barcode])
        let neighbor = ScannerBarcode(rawValue: "next", displayValue: nil, format: 32, valueType: 5)
        current.deliver([barcode, neighbor])

        XCTAssertEqual(owners, [1, 1])
        XCTAssertEqual(frames, [["test"], ["test", "next"]])
        XCTAssertEqual(camera.initializations, 1)
        XCTAssertNotNil(camera.recognitionHandler)
    }

    func testMalformedScanRequestPreservesTheActiveSubscription() throws {
        let analyzer = PluginTestAnalyzer()
        var resultCount = 0
        let plugin = makePlugin(RecordingTextureRegistry(), analyzer: analyzer,
            onScanResult: { _, _ in resultCount += 1 })
        defer { _ = call(plugin, "disposeScanner") }
        let capture = capture(plugin, viewId: 1)
        XCTAssertNil(call(plugin, "startScan", ["captureId": capture, "subscriptionId": "active", "delay": 0]))
        let active = try XCTUnwrap(analyzer.subscription)
        let arguments: [[String: Any]] = [
            ["captureId": capture, "delay": 0],
            ["captureId": capture, "subscriptionId": "", "delay": 0],
            ["captureId": capture, "subscriptionId": "replacement", "delay": -1],
            ["captureId": capture, "subscriptionId": "replacement", "delay": 0.5],
            ["captureId": capture, "subscriptionId": "replacement", "delay": NSNumber(value: true)],
            ["captureId": capture, "subscriptionId": "replacement", "delay": "1"],
        ]

        for values in arguments {
            XCTAssertEqual((call(plugin, "startScan", values) as? FlutterError)?.code, MlKitPluginError.invalidArguments.rawValue)
            XCTAssertTrue(analyzer.subscription === active)
        }
        active.deliver([ScannerBarcode(rawValue: "test", displayValue: nil, format: 256, valueType: 7)])

        XCTAssertEqual(resultCount, 1)
    }

    func testReplacingScanDuringCaptureWaitsForResumeAndUsesLatestDelay() {
        let camera = PluginTestCamera()
        camera.holdResume = true
        let analyzer = PluginTestAnalyzer()
        let plugin = makePlugin(RecordingTextureRegistry(), camera: camera, analyzer: analyzer)
        defer { _ = call(plugin, "disposeScanner") }
        var arguments = captureArguments(viewId: 1, captureId: "capture")
        arguments["subscriptionId"] = "old"
        var replies = 0
        plugin.handle(FlutterMethodCall(methodName: "capture", arguments: arguments)) { XCTAssertNil($0); replies += 1 }

        XCTAssertNil(call(plugin, "startScan", ["captureId": "capture", "subscriptionId": "new", "delay": 100]))
        XCTAssertNil(call(plugin, "setScanDelay", ["captureId": "capture", "delay": 250]))
        XCTAssertNil(analyzer.subscription)
        XCTAssertNil(camera.recognitionHandler)

        camera.pendingResume?(nil)
        XCTAssertEqual(replies, 1)
        XCTAssertEqual(analyzer.delays, [250])
        XCTAssertNotNil(analyzer.subscription)
        XCTAssertNotNil(camera.recognitionHandler)
    }

    func testCancellingChildLeaseDuringCapturePreventsLateScanStartup() {
        let camera = PluginTestCamera()
        camera.holdResume = true
        let analyzer = PluginTestAnalyzer()
        let plugin = makePlugin(RecordingTextureRegistry(), camera: camera, analyzer: analyzer)
        var replies = 0
        plugin.handle(FlutterMethodCall(methodName: "capture", arguments: [
            "viewId": 1, "captureId": "capture", "subscriptionId": "old-scan", "delay": 100,
            "configuration": testCaptureArguments(),
            "geometry": ["width": 100.0, "height": 100.0],
        ])) { XCTAssertNil($0); replies += 1 }
        XCTAssertEqual(replies, 0)

        XCTAssertNil(call(plugin, "cancelScan", ["captureId": "capture"]))
        camera.pendingResume?(nil)

        XCTAssertEqual(replies, 1)
        XCTAssertNil(analyzer.subscription)
        _ = call(plugin, "disposeScanner")
    }

    // MARK: - Capture validation and cancellation

    func testCaptureRejectsMalformedViewIdsWithoutRevokingTheActiveOwner() {
        let camera = PluginTestCamera()
        let plugin = makePlugin(RecordingTextureRegistry(), camera: camera)
        defer { _ = call(plugin, "disposeScanner") }
        let current = capture(plugin, viewId: 1)
        let invalidIds: [Any?] = [nil, -1, 1.5, 1e20, NSNumber(value: true), "1"]

        for id in invalidIds {
            var arguments = captureArguments(viewId: 2, captureId: "replacement")
            arguments["viewId"] = id

            XCTAssertEqual((call(plugin, "capture", arguments) as? FlutterError)?.code,
                MlKitPluginError.invalidArguments.rawValue)
        }

        XCTAssertNil(call(plugin, "setScanDelay", ["captureId": current, "delay": 250]))
        XCTAssertEqual(camera.initializations, 1)
    }

    func testReleaseDuringPendingCaptureCompletesOnceAndSuppressesLateScanStartup() {
        let camera = PluginTestCamera()
        camera.holdResume = true
        let analyzer = PluginTestAnalyzer()
        let plugin = makePlugin(RecordingTextureRegistry(), camera: camera, analyzer: analyzer)
        defer { _ = call(plugin, "disposeScanner") }
        var arguments = captureArguments(viewId: 1, captureId: "pending")
        arguments["subscriptionId"] = "scan"
        var replies: [Any?] = []
        plugin.handle(FlutterMethodCall(methodName: "capture", arguments: arguments)) { replies.append($0) }
        XCTAssertTrue(replies.isEmpty)
        let finishResume = camera.pendingResume

        XCTAssertNil(call(plugin, "release", ["captureId": "pending"]))
        XCTAssertEqual(replies.count, 1)
        XCTAssertEqual((replies[0] as? FlutterError)?.code, MlKitPluginError.cameraSessionDisposed.rawValue)
        finishResume?(nil)

        XCTAssertEqual(replies.count, 1)
        XCTAssertNil(analyzer.subscription)
        XCTAssertNil(camera.recognitionHandler)
        camera.holdResume = false
        let current = capture(plugin, viewId: 2)
        XCTAssertNil(call(plugin, "startScan", ["captureId": current, "subscriptionId": "current", "delay": 0]))
        XCTAssertNotNil(analyzer.subscription)
        XCTAssertEqual(camera.initializations, 1)
    }

    func testNewScanReplacesThePreviousSubscriptionWithoutReinitializingCamera() throws {
        let camera = PluginTestCamera()
        let analyzer = PluginTestAnalyzer()
        var resultCount = 0
        let plugin = makePlugin(RecordingTextureRegistry(), camera: camera, analyzer: analyzer,
            onScanResult: { _, _ in resultCount += 1 })
        defer { _ = call(plugin, "disposeScanner") }
        let capture = capture(plugin, viewId: 1)
        XCTAssertNil(call(plugin, "startScan", ["captureId": capture, "subscriptionId": "first", "delay": 0]))
        let previous = try XCTUnwrap(analyzer.subscription)

        XCTAssertNil(call(plugin, "startScan", ["captureId": capture, "subscriptionId": "second", "delay": 0]))
        let current = try XCTUnwrap(analyzer.subscription)
        let barcode = ScannerBarcode(rawValue: "test", displayValue: nil, format: 256, valueType: 7)
        previous.deliver([barcode])
        current.deliver([barcode])

        XCTAssertEqual(resultCount, 1)
        XCTAssertFalse(current === previous)
        XCTAssertEqual(camera.initializations, 1)
        XCTAssertNotNil(camera.recognitionHandler)
    }

    // MARK: - Capture-scoped controls

    func testAvailableCamerasReturnChannelDescriptorsWithoutCapture() throws {
        let plugin = makePlugin(RecordingTextureRegistry())
        let cameras = try XCTUnwrap(call(plugin, "getAvailableCameras") as? [[String: Any]])
        var standaloneIDs = Set<String>()
        var lensIDs = Set<String>()
        for camera in cameras {
            let id = try XCTUnwrap(camera["id"] as? String)
            XCTAssertNotNil(camera["type"] as? Int)
            XCTAssertNotNil(camera["position"] as? Int)
            let lenses = try XCTUnwrap(camera["lenses"] as? [[String: Any]])
            if lenses.isEmpty { standaloneIDs.insert(id) }
            for lens in lenses {
                lensIDs.insert(try XCTUnwrap(lens["id"] as? String))
            }
        }
        XCTAssertTrue(standaloneIDs.isDisjoint(with: lensIDs))
    }

    func testZoomAppliesToTheSelectedCamera() {
        let camera = PluginTestCamera()
        let plugin = makePlugin(RecordingTextureRegistry(), camera: camera)
        let id = capture(plugin, viewId: 42)
        XCTAssertNil(call(plugin, "setZoomRatio", ["captureId": id, "value": 2.5]))
        XCTAssertEqual(camera.zoomRatio, 2.5)
    }

    func testTorchAppliesToTheSelectedCamera() {
        let camera = PluginTestCamera()
        let plugin = makePlugin(RecordingTextureRegistry(), camera: camera)
        let id = capture(plugin, viewId: 42)
        XCTAssertNil(call(plugin, "toggleFlash", ["captureId": id, "value": true]))
        XCTAssertEqual(camera.torchEnabled, true)
    }

    func testCropAppliesToTheSelectedCamera() {
        let camera = PluginTestCamera()
        let plugin = makePlugin(RecordingTextureRegistry(), camera: camera)
        let id = capture(plugin, viewId: 42)
        XCTAssertNil(call(plugin, "setCropAreaMethod", ["captureId": id, "cropRect": testCropArguments(scaleWidth: 0.5)]))
        XCTAssertEqual(camera.cropRect?.scaleWidth, 0.5)
    }

    func testInvalidControlsDoNotChangeTheCamera() {
        let camera = PluginTestCamera()
        let plugin = makePlugin(RecordingTextureRegistry(), camera: camera)
        let id = capture(plugin, viewId: 42)
        let invalid: [(String, [String: Any])] = [
            ("setZoomRatio", ["captureId": id, "value": "bad"]),
            ("toggleFlash", ["captureId": id, "value": 1]),
            ("setCropAreaMethod", ["captureId": id, "cropRect": "bad"]),
        ]
        for (method, values) in invalid {
            let failure = call(plugin, method, values) as? FlutterError
            XCTAssertEqual(failure?.code, MlKitPluginError.invalidArguments.rawValue)
            XCTAssertEqual(failure?.message, MlKitPluginError.invalidArguments.localizedDescription)
        }
        XCTAssertNil(camera.zoomRatio)
        XCTAssertNil(camera.torchEnabled)
        XCTAssertNil(camera.cropRect)
    }

    func testZoomFailurePreservesTheDeviceError() {
        let camera = PluginTestCamera()
        let plugin = makePlugin(RecordingTextureRegistry(), camera: camera)
        let id = capture(plugin, viewId: 42)
        camera.error = CameraError(message: "Failed to set camera zoom ratio to 2.5", viewId: 42)
        let failure = call(plugin, "setZoomRatio", ["captureId": id, "value": 2.5]) as? FlutterError
        XCTAssertEqual(failure?.code, "9")
        XCTAssertEqual(failure?.message, "Failed to set camera zoom ratio to 2.5")
        XCTAssertNil(camera.zoomRatio)
    }

    func testCancelScanDetachesTheRecognitionHandler() {
        let camera = PluginTestCamera()
        let analyzer = PluginTestAnalyzer()
        let plugin = makePlugin(RecordingTextureRegistry(), camera: camera, analyzer: analyzer)
        let id = capture(plugin, viewId: 42)
        XCTAssertNil(call(plugin, "startScan", ["captureId": id, "subscriptionId": "active", "delay": 0]))
        XCTAssertNotNil(analyzer.subscription)
        XCTAssertNil(call(plugin, "cancelScan", ["captureId": id]))
        XCTAssertNil(analyzer.subscription)
        XCTAssertNil(camera.recognitionHandler)
    }

    func testScanDelayUpdatesAnActiveScan() {
        let analyzer = PluginTestAnalyzer()
        let plugin = makePlugin(RecordingTextureRegistry(), analyzer: analyzer)
        let id = capture(plugin, viewId: 42)
        XCTAssertNil(call(plugin, "startScan", ["captureId": id, "subscriptionId": "active", "delay": 100]))
        XCTAssertNil(call(plugin, "setScanDelay", ["captureId": id, "delay": 300]))
        XCTAssertEqual(analyzer.delays.last, 300)
    }

    func testFractionalDelayLeavesTheCurrentScanUnchanged() {
        let analyzer = PluginTestAnalyzer()
        let plugin = makePlugin(RecordingTextureRegistry(), analyzer: analyzer)
        let id = capture(plugin, viewId: 42)
        XCTAssertNil(call(plugin, "startScan", ["captureId": id, "subscriptionId": "active", "delay": 100]))
        let failure = call(plugin, "setScanDelay", ["captureId": id, "delay": 0.5]) as? FlutterError
        XCTAssertEqual(failure?.code, MlKitPluginError.invalidArguments.rawValue)
        XCTAssertEqual(analyzer.delays.last, 100)
    }

    // MARK: - Batched camera settings

    func testBatchAppliesAllSuppliedSettingsWithOneReply() {
        let camera = PluginTestCamera()
        let plugin = makePlugin(RecordingTextureRegistry(), camera: camera)
        let id = capture(plugin, viewId: 42)
        XCTAssertNil(call(plugin, "updateCameraSettings", [
            "captureId": id, "fps": 24, "zoomRatio": 2.5, "torchEnabled": true, "cropRect": testCropArguments(scaleWidth: 0.5),
        ]))
        XCTAssertEqual(camera.frameRate, 24)
        XCTAssertEqual(camera.zoomRatio, 2.5)
        XCTAssertEqual(camera.torchEnabled, true)
        XCTAssertEqual(camera.cropRect?.scaleWidth, 0.5)
    }

    func testBatchAppliesFalseWithoutChangingOmittedControls() {
        let camera = PluginTestCamera()
        let plugin = makePlugin(RecordingTextureRegistry(), camera: camera)
        let id = capture(plugin, viewId: 42)
        XCTAssertNil(call(plugin, "updateCameraSettings", ["captureId": id, "torchEnabled": false]))
        XCTAssertEqual(camera.torchEnabled, false)
        XCTAssertNil(camera.zoomRatio)
        XCTAssertNil(camera.cropRect)
    }

    func testMalformedBatchDoesNotApplyAnySettings() {
        let camera = PluginTestCamera()
        let plugin = makePlugin(RecordingTextureRegistry(), camera: camera)
        let id = capture(plugin, viewId: 42)
        let invalid: [[String: Any]] = [
            ["zoomRatio": 2.0, "torchEnabled": 1], ["zoomRatio": 2.0, "cropRect": "bad"],
            ["zoomRatio": "2.0"], ["zoomRatio": Double.nan], ["zoomRatio": true],
            ["torchEnabled": NSNull()], ["cropRect": NSNull()],
            ["zoomRatio": 2.0, "fps": 0], ["fps": -1], ["fps": 1.5], ["fps": Int64(Int32.max) + 1],
        ]
        for var arguments in invalid {
            arguments["captureId"] = id
            let failure = call(plugin, "updateCameraSettings", arguments) as? FlutterError
            XCTAssertEqual(failure?.code, MlKitPluginError.invalidArguments.rawValue)
            XCTAssertNil(camera.zoomRatio)
            XCTAssertNil(camera.torchEnabled)
            XCTAssertNil(camera.cropRect)
        }
    }

    func testZoomFailureWithKnownValueStillAppliesTorch() {
        let camera = PluginTestCamera()
        let plugin = makePlugin(RecordingTextureRegistry(), camera: camera)
        let id = capture(plugin, viewId: 42)
        camera.currentZoomRatio = 1.5
        camera.error = MlKitPluginError.invalidArguments
        let changes = call(plugin, "updateCameraSettings", ["captureId": id, "zoomRatio": 2.0, "torchEnabled": true]) as? [String: Any]
        XCTAssertEqual(changes?["zoomRatio"] as? Double, 1.5)
        XCTAssertEqual(camera.torchEnabled, true)
    }

    func testUnknownZoomStateStopsRemainingBatchControls() {
        let camera = PluginTestCamera()
        let plugin = makePlugin(RecordingTextureRegistry(), camera: camera)
        let id = capture(plugin, viewId: 42)
        camera.error = CameraError(message: "Failed to set camera zoom ratio to 2.0", viewId: 42)
        let failure = call(plugin, "updateCameraSettings", ["captureId": id, "zoomRatio": 2.0, "torchEnabled": true]) as? FlutterError
        XCTAssertEqual(failure?.code, "9")
        XCTAssertEqual(failure?.message, "Failed to set camera zoom ratio to 2.0")
        XCTAssertNil(camera.zoomRatio)
        XCTAssertNil(camera.torchEnabled)
    }

    private func call(_ plugin: SwiftMlkitScannerPlugin, _ method: String, _ arguments: [String: Any] = [:]) -> Any? {
        var value: Any?; var replies = 0
        plugin.handle(FlutterMethodCall(methodName: method, arguments: arguments)) { value = $0; replies += 1 }
        XCTAssertEqual(replies, 1)
        return value
    }
    private func capture(_ plugin: SwiftMlkitScannerPlugin, viewId: Int64) -> String {
        nextCapture += 1
        let id = "capture-\(nextCapture)"
        XCTAssertNil(call(plugin, "capture", captureArguments(viewId: viewId, captureId: id)))
        return id
    }

    private func captureArguments(viewId: Int64, captureId: String) -> [String: Any] {
        ["viewId": viewId, "captureId": captureId,
            "configuration": testCaptureArguments(),
            "geometry": ["width": 1.0, "height": 1.0], "delay": 0]
    }

    private func makePlugin(_ registry: FlutterTextureRegistry, messenger: TestBinaryMessenger = TestBinaryMessenger(),
                            camera: PluginTestCamera = PluginTestCamera(), analyzer: PluginTestAnalyzer = PluginTestAnalyzer(),
                            onScanResult: @escaping (Int64, [ScannerBarcode]) -> Void = { _, _ in }) -> SwiftMlkitScannerPlugin {
        let scanner = mlkit_scanner.Scanner(onScanResult: onScanResult,
            onPreviewChanged: { _ in }, cameraFactory: { camera }, analyzerFactory: { formats, delay, crop in
                analyzer.barcodeFormats = formats
                analyzer.setDelay(delay: delay)
                analyzer.updateCropRect(cropRect: crop)
                return analyzer
            },
            requestPermission: { $0(true) })
        return SwiftMlkitScannerPlugin(channel: FlutterMethodChannel(name: "scanner.tests", binaryMessenger: messenger), textures: registry, scanner: scanner)
    }
}
private final class TestBinaryMessenger: NSObject, FlutterBinaryMessenger {
    var calls: [FlutterMethodCall] = []

    func send(onChannel channel: String, message: Data?) {
        if let message = message {
            calls.append(FlutterStandardMethodCodec.sharedInstance().decodeMethodCall(message))
        }
    }

    func send(onChannel channel: String, message: Data?, binaryReply callback: FlutterBinaryReply?) {
        send(onChannel: channel, message: message)
        callback?(nil)
    }
    func setMessageHandlerOnChannel(_ channel: String, binaryMessageHandler handler: FlutterBinaryMessageHandler?) -> FlutterBinaryMessengerConnection { 1 }
    func cleanUpConnection(_ connection: FlutterBinaryMessengerConnection) {}
}

private final class PluginTestCamera: CameraPreviewing {
    var frameRate: Int32?
    var zoomRatio: Double?
    var torchEnabled: Bool?
    var cropRect: CropRect?
    var error: Error?
    var initializations = 0
    var geometries: [CGSize] = []
    var holdResume = false
    var pendingResume: ((Error?) -> Void)?
    var isInitialized = false
    var isTorchActive = false
    var recognitionHandler: RecognitionHandler?
    weak var cameraPreviewDelegate: CameraPreviewDelegate?

    func initCamera(_ camera: CameraData, completion: @escaping (Error?) -> Void) { initializations += 1; isInitialized = true; completion(nil) }
    var currentZoomRatio: Double?
    var targetFps: Int32?
    var streamSize: CGSize?
    func prepare(_ settings: ScannerConfiguration, geometry: CGSize, report: CameraSettingsReport, completion: @escaping (Error?) -> Void) { geometries.append(geometry); completion(nil) }
    func cancelPendingStart() {}
    func setFlash(_ enabled: Bool) throws { torchEnabled = enabled; isTorchActive = enabled }
    func resetFocus() {}
    func focus(locked: Bool) throws {}
    func resumeCamera(previewEnabled: Bool, completion: @escaping (Error?) -> Void) { if holdResume { pendingResume = completion } else { completion(nil) } }
    func pauseCamera(retainPreview: Bool, completion: @escaping () -> Void) { completion() }
    func setFrameRate(_ stream: CameraStreamOptions) throws { frameRate = stream.fps }
    func setZoomRatio(_ value: Double) throws {
        if let error = error { throw error }
        zoomRatio = value
    }
    func setCropArea(_ cropRect: CropRect) { self.cropRect = cropRect }
    func updateGeometry(_ size: CGSize) { geometries.append(size) }
    func dispose(completion: @escaping () -> Void) { completion() }
}

private final class PluginTestAnalyzer: BarcodeAnalyzing {
    var barcodeFormats = 0
    var subscription: ScanResultSubscription?

    private(set) var delays: [Int] = []

    func setDelay(delay: Int) { delays.append(delay) }
    func updateCropRect(cropRect: CropRect) {}
    func subscribe(_ onResult: @escaping ([ScannerBarcode]) -> Void) -> ScanResultSubscription {
        unsubscribe()
        let result = ScanResultSubscription(onResult)
        subscription = result
        return result
    }
    func input(for listener: ScanResultSubscription) -> RecognitionHandler { PluginRecognitionHandler() }
    func unsubscribe() { subscription?.cancel(); subscription = nil }
}

private final class PluginRecognitionHandler: RecognitionHandler {
    func processVideoOutput(sampleBuffer: CMSampleBuffer, viewport: CGSize) {}
}
