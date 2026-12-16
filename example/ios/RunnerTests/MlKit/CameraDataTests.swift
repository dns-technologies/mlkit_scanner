import AVFoundation
import XCTest
@testable import mlkit_scanner

final class CameraDataTests: XCTestCase {
    func testCodecArgumentsDecodeAndRoundTrip() throws {
        let camera = try CameraData(arguments: [
            "id": "rear-wide",
            "type": NSNumber(value: Int32(0)),
            "position": NSNumber(value: Int32(1)),
        ])

        XCTAssertEqual(camera.type, .builtInWideAngleCamera)
        XCTAssertEqual(camera.toJson()["id"] as? String, "rear-wide")
        XCTAssertEqual(camera.position, .back)
        XCTAssertEqual(camera.toJson()["type"] as? Int, 0)
        XCTAssertEqual(camera.toJson()["position"] as? Int, 1)
    }

    func testInvalidCodesFractionsAndBooleansAreRejected() {
        let invalidValues: [[String: Any]] = [
            ["type": 0, "position": 1],
            ["id": "", "type": 0, "position": 1],
            ["id": "a", "type": -1, "position": 1],
            ["id": "a", "type": 0, "position": -1],
            ["id": "a", "type": 0.5, "position": 1],
            ["id": "a", "type": NSNumber(value: true), "position": 1],
        ]

        for value in invalidValues {
            XCTAssertThrowsError(try CameraData(arguments: value)) {
                XCTAssertEqual($0 as? MlKitPluginError, .invalidArguments)
            }
        }
    }
}
