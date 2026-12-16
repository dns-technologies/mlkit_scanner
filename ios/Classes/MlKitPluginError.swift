//
//  MlKitPluginError.swift
//  mlkit_scanner
//
//  Created by DNS Technologies LLC on 04.03.2021.
//

import Flutter
import Foundation

/// Errors exposed by the scanner plugin.
enum MlKitPluginError: String, Error, LocalizedError {
    /// The camera preview could not be initialized.
    case initCameraError = "1"
    /// The app lacks permission to access the camera.
    case authorizationCameraError = "2"
    /// A camera operation was requested before initialization.
    case cameraIsNotInitialized = "3"
    /// The selected camera has no usable flash.
    case deviceHasNotFlash = "4"
    /// Malformed or incomplete command arguments.
    case invalidArguments = "5"

    /// The active camera does not support zoom control.
    case deviceHasNotZoom = "6"
    /// Unexpected internal scanner error.
    case unknownError = "7"
    /// The scanner session was released before an operation completed.
    case cameraSessionDisposed = "8"
    /// A camera operation failed with native diagnostic details.
    case cameraError = "9"

    /// Human-readable description exposed through native error reporting.
    var errorDescription: String? {
        switch self {
        case .initCameraError:
            return "Internal camera initialisation error"
        case .authorizationCameraError:
            return "The app does not have camera permission"
        case .cameraIsNotInitialized:
            return "Camera platform view is not created"
        case .deviceHasNotFlash:
            return "Device has no flash"
        case .invalidArguments:
            return "Invalid scanner arguments"
        case .deviceHasNotZoom:
            return "Zoom is not supported on this device"
        case .unknownError:
            return "Unknown scanner error"
        case .cameraSessionDisposed:
            return "Camera session has been disposed"
        case .cameraError:
            return "Camera operation failed"
        }
    }
}

/// Camera failure described where it occurs, with optional native diagnostic context.
struct CameraError: Error, LocalizedError {
    /// Stable platform-channel code for camera failures.
    static let errorCode = MlKitPluginError.cameraError.rawValue

    /// Description of the camera failure.
    let message: String

    /// Camera consumer identifier associated with the failure, when available.
    let viewId: Int64?

    /// Original native failure retained for diagnostics.
    let underlyingError: Error?

    /// Native stack captured when this failure is reported.
    let stackTrace: String

    /// Optional native camera-state code retained internally.
    let cameraStateErrorCode: Int?

    /// Human-readable description exposed through native error reporting.
    var errorDescription: String? {
        message
    }

    /// Operation context followed by the original SDK description, when present.
    var channelMessage: String {
        guard let original = underlyingError?.localizedDescription,
            !original.isEmpty, original != message else { return message }
        return "\(message): \(original)"
    }

    /// Native stack trace included in the channel error details.
    var channelDetails: [String: String] {
        ["stacktrace": stackTrace]
    }

    init(
        message: String,
        viewId: Int64? = nil,
        underlyingError: Error? = nil,
        cameraStateErrorCode: Int? = nil,
        stackTrace: String = Thread.callStackSymbols.joined(separator: "\n")
    ) {
        self.message = message
        self.viewId = viewId
        self.underlyingError = underlyingError
        self.cameraStateErrorCode = cameraStateErrorCode
        self.stackTrace = stackTrace
    }

    /// Adds consumer context without replacing the original description or native failure.
    func contextualize(viewId: Int64?) -> CameraError {
        CameraError(message: message, viewId: viewId, underlyingError: underlyingError,
            cameraStateErrorCode: cameraStateErrorCode, stackTrace: stackTrace)
    }
}

extension FlutterError {
    /// Converts a scanner failure to a Flutter error with its channel code, message and native stack trace.
    static func scannerError(_ error: Error) -> FlutterError {
        if let camera = error as? CameraError {
            return FlutterError(code: CameraError.errorCode, message: camera.channelMessage, details: camera.channelDetails)
        }
        let category = error as? MlKitPluginError ?? .unknownError
        return FlutterError(code: category.rawValue, message: error.localizedDescription,
                            details: ["stacktrace": Thread.callStackSymbols.joined(separator: "\n")])
    }
}
