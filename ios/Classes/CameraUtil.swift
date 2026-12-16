//
//  CameraUtil.swift
//  mlkit_scanner
//
//  Created by Yaroslav on 19.04.2023.
//

import Foundation
import AVFoundation

/// Discovers capture devices that meet the supported camera criteria.
enum CameraUtil {

    /// Resolves the exact device requested for this capture.
    static func resolve(_ selection: CameraData) throws -> AVCaptureDevice {
        guard let device = AVCaptureDevice(uniqueID: selection.id),
              device.isSupported, device.toCameraData() == selection else {
            throw MlKitPluginError.initCameraError
        }
        return device
    }

    /// Front and rear cameras with their controls and physical lenses.
    static func availableCameras() -> [[String: Any]] {
        let devices = AVCaptureDevice.DiscoverySession(
            deviceTypes: AVCaptureDevice.DeviceType.discoveryTypes, mediaType: .video, position: .unspecified
        ).devices.filter { $0.isSupported }
        let cameras = devices.map { (device: $0, lenses: $0.videoLenses(in: devices)) }
        let lensIDs = Set(cameras.flatMap { $0.lenses.map(\.uniqueID) })
        return cameras.compactMap { camera in
            guard !camera.lenses.isEmpty || !lensIDs.contains(camera.device.uniqueID) else { return nil }
            var data = camera.device.descriptor
            data["lenses"] = camera.lenses.map { $0.descriptor }
            return data
        }
    }
}
