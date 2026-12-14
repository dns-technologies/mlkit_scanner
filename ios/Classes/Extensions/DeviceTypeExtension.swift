//
//  DeviceTypeCodeExtension.swift
//  mlkit_scanner
//
//  Created by DNS Technologies LLC on 14.03.2023.
//

import Foundation
import AVFoundation

extension AVCaptureDevice.DeviceType {
    /// Code used for unsupported camera device types.
    static let unsupportedCode = -1

    /// Camera types in discovery order and their stable platform codes.
    private static let supported: [(type: AVCaptureDevice.DeviceType, code: Int)] = {
        var types: [(AVCaptureDevice.DeviceType, Int)] = [
            (.builtInWideAngleCamera, 0), (.builtInDualCamera, 2),
            (.builtInTelephotoCamera, 1), (.builtInTrueDepthCamera, 7),
        ]
        if #available(iOS 13.0, *) {
            types += [(.builtInTripleCamera, 5), (.builtInDualWideCamera, 4), (.builtInUltraWideCamera, 3)]
        }
        return types
    }()

    /// Selectable camera types on this OS version.
    static let discoveryTypes = supported.map { $0.type }

    /// Platform code of this camera type.
    var code: Int {
        Self.supported.first { $0.type == self }?.code ?? Self.unsupportedCode
    }

    /// Decodes a native camera type, returning nil when unavailable on this OS.
    static func fromCode(_ code: Int) -> AVCaptureDevice.DeviceType? {
        supported.first { $0.code == code }?.type
    }
}
