import Foundation
import XCTest
@testable import mlkit_scanner

/// Explicit rear camera for capture requests in the scanner tests.
let testCameraArguments: [String: Any] = ["id": "rear", "position": 1, "type": 0]

final class ScannerConfigurationTests: XCTestCase {
    private var validArguments: [String: Any] {
        ["camera": testCameraArguments, "zoomRatio": 1.0, "torchEnabled": false]
    }

    func testCameraSettingsParseWithoutDartRecognitionPreferences() throws {
        let configuration = try ScannerConfiguration(arguments: validArguments)
        XCTAssertEqual(configuration.zoomRatio, 1)
        XCTAssertFalse(configuration.torchEnabled)
        XCTAssertEqual(configuration.barcodeFormats, 0)
        XCTAssertEqual(configuration.cropRect.scaleWidth, 1)
        XCTAssertEqual(configuration.camera.id, "rear")
    }

    func testNullOptionalSettingsUseDefaults() throws {
        var arguments = validArguments
        arguments["cropRect"] = NSNull()

        let configuration = try ScannerConfiguration(arguments: arguments)

        XCTAssertEqual(configuration.cropRect.scaleWidth, 1)
        XCTAssertEqual(configuration.camera.id, "rear")
    }

    func testRejectsMissingOrMalformedFields() {
        for key in ["camera", "zoomRatio", "torchEnabled"] {
            var arguments = validArguments
            arguments.removeValue(forKey: key)
            XCTAssertThrowsError(try ScannerConfiguration(arguments: arguments))
        }
        let invalid: [(String, Any)] = [
            ("zoomRatio", Double.nan), ("zoomRatio", "2.0"), ("zoomRatio", true),
            ("torchEnabled", NSNumber(value: 1)),
            ("barcodeFormats", -1), ("barcodeFormats", 8192), ("barcodeFormats", 1.5),
            ("cropRect", ["scaleWidth": "bad"]), ("camera", "back"), ("camera", NSNull()),
        ]
        for (key, value) in invalid {
            var arguments = validArguments
            arguments[key] = value
            XCTAssertThrowsError(try ScannerConfiguration(arguments: arguments))
        }
    }

    func testDecodingLeavesApplicationRangesToDart() throws {
        var arguments = validArguments
        arguments["zoomRatio"] = 0.0
        arguments["cropRect"] = ["scaleWidth": -1.0]
        let decoded = try ScannerConfiguration(arguments: arguments)
        XCTAssertEqual(decoded.zoomRatio, 0)
        XCTAssertEqual(decoded.cropRect.scaleWidth, -1)
    }
}
