//
//  CaptureDeviceExtension.swift
//  mlkit_scanner
//
//  Created by DNS Technologies LLC on 14.03.2023.
//

import Foundation
import AVFoundation

extension AVCaptureDevice {
    /// Whether this camera has a selectable position and a known device type.
    var isSupported: Bool {
        (position == .front || position == .back) && deviceType.code != AVCaptureDevice.DeviceType.unsupportedCode
    }

    /// Whether a region of the preview can be selected for autofocus.
    var supportsPointFocus: Bool {
        isFocusPointOfInterestSupported && isFocusModeSupported(.autoFocus)
    }

    /// Individually selectable video lenses, with the standard wide-angle camera first.
    func videoLenses(in devices: [AVCaptureDevice]) -> [AVCaptureDevice] {
        if #available(iOS 13.0, *) {
            guard isVirtualDevice, deviceType != .builtInTrueDepthCamera else { return [] }
            return constituentDevices.filter { $0.isSupported }.sorted {
                $0.deviceType == .builtInWideAngleCamera && $1.deviceType != .builtInWideAngleCamera
            }
        }
        guard deviceType == .builtInDualCamera else { return [] }
        return [AVCaptureDevice.DeviceType.builtInWideAngleCamera, .builtInTelephotoCamera].compactMap { type in
            devices.first { $0.position == position && $0.deviceType == type }
        }
    }

    /// Camera identity and supported controls for discovery.
    var descriptor: [String: Any] {
        var data = toCameraData().toJson()
        data["hasTorch"] = hasTorch && isTorchModeSupported(.on)
        data["supportsPointFocus"] = supportsPointFocus
        data["minZoomRatio"] = Double(minAvailableVideoZoomFactor)
        data["maxZoomRatio"] = Double(maxAvailableVideoZoomFactor)
        data["fpsRanges"] = formats.flatMap { format -> [[String: Int]] in
            let size = CMVideoFormatDescriptionGetDimensions(format.formatDescription)
            return format.videoSupportedFrameRateRanges.map { range in
                [
                    "width": Int(size.width), "height": Int(size.height),
                    "min": max(1, Int(range.minFrameRate.rounded())),
                    "max": max(1, Int(range.maxFrameRate.rounded())),
                ]
            }
        }
        return data
    }

    /// Camera identity, type and position.
    func toCameraData() -> CameraData {
        CameraData(id: uniqueID, type: deviceType, position: position)
    }
}
