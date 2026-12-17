import 'package:flutter/services.dart';

/// A native scanner failure with a platform code, an optional message and a native stack trace when available.
///
/// [ScannerException.fromPlatformException] preserves unrecognized codes in [UnknownScannerException].
class ScannerException extends PlatformException {
  ScannerException({required super.code, super.message, super.stacktrace});

  factory ScannerException.fromPlatformException(PlatformException exception) {
    final create = switch (exception.code) {
      '1' => CameraInitializationException.new,
      '2' => CameraPermissionException.new,
      '3' => CameraNotInitializedException.new,
      '4' => FlashUnavailableException.new,
      '5' => InvalidArgumentsException.new,
      '6' => ZoomUnavailableException.new,
      '8' => CameraSessionDisposedException.new,
      '9' => CameraException.new,
      '10' => FocusUnavailableException.new,
      _ => UnknownScannerException.new,
    };
    return create(code: exception.code, message: exception.message, stacktrace: _nativeStackTrace(exception));
  }

  @override
  String toString() {
    final context = <String>['code: $code', if (message != null) 'message: $message'].join(', ');
    return '$runtimeType($context)';
  }

  /// Extracts the native stack trace from a platform failure, or returns null when none was supplied.
  static String? _nativeStackTrace(PlatformException exception) {
    if (exception.stacktrace != null) return exception.stacktrace;
    final details = exception.details;
    final value = details is Map ? details['stacktrace'] : null;
    return value is String ? value : null;
  }
}

/// The native camera could not be initialized.
class CameraInitializationException extends ScannerException {
  CameraInitializationException({required super.code, super.message, super.stacktrace});
}

/// Camera permission was denied.
class CameraPermissionException extends ScannerException {
  CameraPermissionException({required super.code, super.message, super.stacktrace});
}

/// An operation requires a camera that is not initialized.
class CameraNotInitializedException extends ScannerException {
  CameraNotInitializedException({required super.code, super.message, super.stacktrace});
}

/// The active camera has no usable flash.
class FlashUnavailableException extends ScannerException {
  FlashUnavailableException({required super.code, super.message, super.stacktrace});
}

/// The active camera does not support point focus.
class FocusUnavailableException extends ScannerException {
  FocusUnavailableException({required super.code, super.message, super.stacktrace});
}

/// Native command arguments are missing or invalid.
class InvalidArgumentsException extends ScannerException {
  InvalidArgumentsException({required super.code, super.message, super.stacktrace});
}

/// The active camera does not support zoom control.
class ZoomUnavailableException extends ScannerException {
  ZoomUnavailableException({required super.code, super.message, super.stacktrace});
}

/// An unexpected native failure or an unrecognized channel code.
class UnknownScannerException extends ScannerException {
  UnknownScannerException({required super.code, super.message, super.stacktrace});
}

/// The camera session was disposed before the operation finished.
class CameraSessionDisposedException extends ScannerException {
  CameraSessionDisposedException({required super.code, super.message, super.stacktrace});
}

/// A camera operation failed.
class CameraException extends ScannerException {
  CameraException({required super.code, super.message, super.stacktrace});
}
