import Foundation
import XCTest
@testable import mlkit_scanner

/// Explicit rear camera for capture requests in the scanner tests.
let testCameraArguments: [String: Any] = ["id": "rear", "position": 1, "type": 0, "isLogical": false]

/// Complete normalized viewport for capture and control tests.
func testCropArguments(scaleWidth: Double = 1, offsetY: Double = 0) -> [String: Any] {
    ["scaleWidth": scaleWidth, "scaleHeight": 1.0, "offsetX": 0.0, "offsetY": offsetY]
}

/// Complete capture payload with optional test-specific overrides.
func testCaptureArguments(_ overrides: [String: Any] = [:]) -> [String: Any] {
    let settings: [String: Any] = [
        "camera": testCameraArguments, "zoomRatio": 1.0, "torchEnabled": false,
        "cropRect": testCropArguments(), "barcodeFormats": 0, "fps": 30,
        "resolution": ["width": 1280, "height": 720], "previewEnabled": true,
    ]
    return settings.merging(overrides) { _, value in value }
}

final class ScannerConfigurationTests: XCTestCase {
    func testCameraSettingsParseWithoutDartRecognitionPreferences() throws {
        let configuration = try ScannerConfiguration(arguments: testCaptureArguments())
        XCTAssertEqual(configuration.zoomRatio, 1)
        XCTAssertFalse(configuration.torchEnabled)
        XCTAssertEqual(configuration.barcodeFormats, 0)
        XCTAssertEqual(configuration.stream.resolution, CGSize(width: 1280, height: 720))
        XCTAssertEqual(configuration.stream.fps, 30)
        XCTAssertTrue(configuration.stream.previewEnabled)
        XCTAssertEqual(configuration.cropRect.scaleWidth, 1)
        XCTAssertEqual(configuration.camera.id, "rear")
    }

    func testStreamSettings() throws {
        var arguments = testCaptureArguments()
        arguments["resolution"] = ["width": 960, "height": 540]
        arguments["fps"] = 15
        arguments["previewEnabled"] = false
        let stream = try ScannerConfiguration(arguments: arguments).stream
        XCTAssertEqual(stream.resolution, CGSize(width: 960, height: 540))
        XCTAssertEqual(stream.fps, 15)
        XCTAssertFalse(stream.previewEnabled)
    }

    func testRejectsMissingOrMalformedFields() {
        for key in testCaptureArguments().keys {
            var arguments = testCaptureArguments()
            arguments.removeValue(forKey: key)
            XCTAssertThrowsError(try ScannerConfiguration(arguments: arguments), key)
            arguments[key] = NSNull()
            XCTAssertThrowsError(try ScannerConfiguration(arguments: arguments), key)
        }
        let invalid: [(String, Any)] = [
            ("fps", NSNull()), ("fps", 0), ("fps", 1.5), ("previewEnabled", 1),
            ("resolution", ["width": -1, "height": 540]), ("resolution", ["width": 960]),
            ("zoomRatio", Double.nan), ("zoomRatio", "2.0"), ("zoomRatio", true),
            ("torchEnabled", NSNumber(value: 1)),
            ("barcodeFormats", -1), ("barcodeFormats", 8192), ("barcodeFormats", 1.5),
            ("cropRect", ["scaleWidth": "bad"]), ("camera", "back"), ("camera", NSNull()),
        ]
        for (key, value) in invalid {
            var arguments = testCaptureArguments()
            arguments[key] = value
            XCTAssertThrowsError(try ScannerConfiguration(arguments: arguments))
        }
    }

    func testDecodingLeavesApplicationRangesToDart() throws {
        var arguments = testCaptureArguments()
        arguments["zoomRatio"] = 0.0
        arguments["cropRect"] = testCropArguments(scaleWidth: -1)
        let decoded = try ScannerConfiguration(arguments: arguments)
        XCTAssertEqual(decoded.zoomRatio, 0)
        XCTAssertEqual(decoded.cropRect.scaleWidth, -1)
    }
}
