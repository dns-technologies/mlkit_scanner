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

    /// Returns channel descriptors for supported front and rear video cameras.
    static func availableCameras() -> [[String: Any]] {
        var deviceTypes: [AVCaptureDevice.DeviceType] = [
            .builtInWideAngleCamera,
            .builtInTelephotoCamera,
            .builtInDualCamera,
        ]
        if #available(iOS 13.0, *) {
            deviceTypes.append(contentsOf: [
                .builtInUltraWideCamera,
                .builtInDualWideCamera,
                .builtInTripleCamera,
            ])
        }

        let discoverySession = AVCaptureDevice.DiscoverySession(deviceTypes: deviceTypes, mediaType: .video, position: .unspecified)
        return discoverySession.devices.filter { $0.isSupported }.map { $0.toCameraData().toJson() }
    }
}
