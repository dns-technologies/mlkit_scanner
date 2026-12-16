//
//  CameraData.swift
//  mlkit_scanner
//
//  Created by DNS Technologies LLC on 17.04.2023.
//

import AVFoundation
import Foundation

/// A camera available for barcode scanning.
struct CameraData: Equatable {
    /// Persistent identifier of this camera.
    let id: String

    /// Physical lens or combined camera device to select.
    let type: AVCaptureDevice.DeviceType

    /// Direction the camera faces relative to the user.
    let position: AVCaptureDevice.Position

    init(arguments: [String: Any]) throws {
        let typeCode = try arguments.requireInt("type")
        let positionCode = try arguments.requireInt("position")
        guard
            let id = arguments["id"] as? String, !id.isEmpty,
            let type = AVCaptureDevice.DeviceType.fromCode(typeCode),
            let position = AVCaptureDevice.Position.fromCode(positionCode)
        else {
            throw MlKitPluginError.invalidArguments
        }
        self.init(id: id, type: type, position: position)
    }

    init(id: String, type: AVCaptureDevice.DeviceType, position: AVCaptureDevice.Position) {
        self.id = id
        self.type = type
        self.position = position
    }

    /// Creates a JSON-compatible platform-channel representation.
    func toJson() -> [String: Any] {
        [
            "id": id,
            "position": position.code,
            "type": type.code,
        ]
    }
}
