import CoreGraphics
import XCTest
@testable import mlkit_scanner

final class CameraPreviewTests: XCTestCase {
    func testReplacingPreparationAndCancellingResumeCompletesEachOnce() throws {
        let camera = CameraPreview(output: CameraTextureOutput(registry: RecordingTextureRegistry()))
        let settings = try ScannerConfiguration(arguments: testCaptureArguments())
        var replies: [String] = []
        camera.prepare(settings, geometry: CGSize(width: 320, height: 480)) { error in
            XCTAssertEqual(error as? MlKitPluginError, .cameraSessionDisposed)
            replies.append("prepare")
        }
        camera.resumeCamera(previewEnabled: settings.stream.previewEnabled) { error in
            XCTAssertEqual(error as? MlKitPluginError, .cameraSessionDisposed)
            replies.append("resume")
        }
        XCTAssertEqual(replies, ["prepare"])
        camera.cancelPendingStart()
        camera.cancelPendingStart()
        let disposed = expectation(description: "Camera queue drained")
        camera.dispose { disposed.fulfill() }
        wait(for: [disposed], timeout: 2)
        XCTAssertEqual(replies, ["prepare", "resume"])
    }
}
