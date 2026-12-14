import 'dart:async';
import 'dart:ui';

import 'package:flutter/foundation.dart';
import 'package:meta/meta.dart' as meta;
import 'package:mlkit_scanner/exceptions/scanner_exception.dart';
import 'package:mlkit_scanner/models/barcode.dart';
import 'package:mlkit_scanner/models/camera.dart';
import 'package:mlkit_scanner/models/crop_rect.dart';
import 'package:mlkit_scanner/platform/scanner_configuration.dart';
import 'package:mlkit_scanner/platform/scanner_consumer.dart';
import 'package:mlkit_scanner/platform/scanner_preview.dart';
import 'package:mlkit_scanner/platform/scanner_runtime.dart';

export 'package:mlkit_scanner/platform/scanner_consumer.dart' show ScannerCaptureState;

/// Manages one consumer's settings, camera ownership and recognition callbacks.
///
/// Camera commands report failures through [onError] or Flutter and complete after delivery.
@meta.internal
class BarcodeScannerController implements ScannerConsumer {
  BarcodeScannerController({
    required ScannerConfiguration configuration,
    this.onError,
    this.onScan,
    this.onTorchChanged,
    this.retainPreview,
  }) : _configuration = configuration {
    if (!_validate(configuration)) _configuration = ScannerConfiguration(camera: configuration.camera);
  }

  /// Next controller identifier within this isolate, shared across scanner runtimes.
  static int _nextId = 0;

  /// Runtime for camera commands and preview access after successful registration.
  ScannerRuntime? _runtime;

  @override
  final int id = _nextId++;

  /// Called asynchronously with the original error and stack trace while this session is alive.
  final void Function(Object, StackTrace)? onError;

  @override
  final Future<void> Function()? retainPreview;

  /// Last locally valid settings, retained across camera handoffs and invalid updates.
  ScannerConfiguration _configuration;

  /// Latest invalid input, retained to block new captures and suppress duplicate errors.
  ScannerConfiguration? _invalidConfiguration;

  /// Retry policy for a native failure of the last locally valid settings.
  _ConfigurationFailure? _configurationFailure;

  /// Last valid viewport, retained across camera handoffs.
  Size _geometry = const Size(1, 1);

  /// Whether this consumer is in the foreground and may receive recognition results.
  bool _foreground = true;

  /// Called once per frame containing eligible barcodes for this consumer.
  final ValueChanged<List<Barcode>>? onScan;

  /// Called with the new torch state when the camera reports a change.
  final ValueChanged<bool>? onTorchChanged;

  /// Observable ownership and control readiness for this consumer.
  final _captureState = ValueNotifier(ScannerCaptureState.initial);

  /// Camera whose controls are available for this capture.
  final _activeCamera = ValueNotifier<Camera?>(null);

  /// Whether disposal has begun and the controller must ignore further commands and events.
  bool _disposed = false;

  @override
  bool get isDisposed => _disposed;

  @override
  ScannerConfiguration get configuration => _foreground ? _configuration : _configuration.copyWith(scanEnabled: false);

  @override
  bool get cameraPaused => _configuration.cameraPaused;

  @override
  bool get isScanning => _foreground && _configuration.recognitionEnabled && isCurrent;

  /// Whether the preview should hold its own frame instead of showing the shared stream.
  bool get previewPaused => cameraPaused || !isCurrent;

  /// Recognition and focus area from the last locally valid settings.
  CropRect get cropRect => _configuration.effectiveCropRect;

  @override
  ValueListenable<Camera?> get activeCamera => _activeCamera;

  /// Whether the preview accepts gestures for the selected camera.
  bool get acceptsFocusGesture => _foreground && _captureState.value == ScannerCaptureState.ready && isCurrent;

  /// Whether a gesture can change the focus of the active camera.
  bool get canFocus => acceptsFocusGesture && _activeCamera.value?.supportsPointFocus == true;

  @override
  bool get canStartCapture {
    if (_runtime == null || _disposed || _invalidConfiguration != null || configurationRejected) return false;
    // A covered route may restore its own idle camera but cannot take over another scanner.
    return _foreground || canRestoreCapture;
  }

  @override
  bool get configurationRejected => _configurationFailure != null;

  @override
  Size get geometry => _geometry;

  @override
  ValueListenable<ScannerCaptureState> get captureState => _captureState;

  /// Shared texture metadata, available only after successful registration.
  ValueListenable<ScannerPreviewDescription?>? get preview => _runtime?.preview;

  /// Whether this controller owns a capture that still admits camera operations.
  bool get isCurrent => _runtime?.isCurrent(this) ?? false;

  /// Whether this controller may restore capture as the last owner of an idle camera.
  bool get canRestoreCapture => _runtime?.canRestoreCapture(this) ?? false;

  /// Registers once with the shared or supplied runtime. Failed registration leaves camera commands disabled.
  void initialize({ScannerRuntime? runtime}) {
    if (_disposed || _runtime != null) return;
    try {
      final target = runtime ?? ScannerRuntime.instance;
      target.register(this);
      _runtime = target;
    } catch (error, stack) {
      unawaited(reportError(error, stack));
    }
  }

  /// Unregisters this controller and releases its capture if selected.
  /// Later configuration and event calls have no effect.
  void dispose() {
    if (_disposed) return;

    _disposed = true;
    unawaited(_runtime?.unregister(this).catchError(_reportDisposalError));
    // An event or preview listener may dispose its own controller during delivery.
    scheduleMicrotask(() {
      _captureState.value = ScannerCaptureState.released;
      _captureState.dispose();
      _activeCamera.dispose();
    });
  }

  /// Reports cleanup failures to Flutter after the widget's error handler is no longer available.
  void _reportDisposalError(Object error, StackTrace stack) {
    FlutterError.reportError(
      FlutterErrorDetails(
        exception: error,
        stack: stack,
        library: 'mlkit_scanner',
        context: ErrorDescription('while releasing a scanner widget'),
      ),
    );
  }

  @override
  void setActiveCamera(Camera camera) {
    if (!_disposed) _activeCamera.value = camera;
  }

  @override
  void addScanResult(List<Barcode> barcodes) {
    if (_disposed) return;
    onScan?.call(barcodes);
  }

  @override
  void addTorchState(bool enabled) {
    if (_disposed) return;
    onTorchChanged?.call(enabled);
  }

  @override
  void setCaptureState(ScannerCaptureState state) {
    if (_disposed) return;
    if (state == ScannerCaptureState.released && _configurationFailure == _ConfigurationFailure.transient) {
      _configurationFailure = null;
    }
    _captureState.value = state;
  }

  /// Returns whether foreground visibility changed. Covering a scanner preserves its preview and scan preference.
  bool setForeground(bool foreground) {
    if (_disposed || _foreground == foreground) return false;
    _foreground = foreground;
    _notifyConfigurationChanged();
    return true;
  }

  @override
  Future<void> reportError(Object error, StackTrace stack) => Future<void>.microtask(() {
    if (_disposed) return;
    if (onError case final callback?) {
      callback(error, stack);
    } else {
      FlutterError.reportError(FlutterErrorDetails(exception: error, stack: stack, library: 'mlkit_scanner'));
    }
  });

  /// Rejects invalid settings without applying partial changes or repeating the same error.
  bool _validate(ScannerConfiguration next) {
    try {
      next.validate(defaultTargetPlatform);
      _invalidConfiguration = null;
      return true;
    } catch (error, stack) {
      if (_invalidConfiguration?.hasSameSettings(next) == true) return false;
      _invalidConfiguration = next;
      unawaited(reportError(error, stack));
      return false;
    }
  }

  /// Returns true when settings change or valid input replaces an invalid request.
  bool applyConfiguration(ScannerConfiguration next) {
    if (_disposed) return false;
    final changed = !_configuration.hasSameSettings(next);
    if (!changed && _invalidConfiguration == null) return false;
    if (!_validate(next)) return false;
    if (changed) {
      _configuration = next;
      _configurationFailure = null;
      _notifyConfigurationChanged();
    }
    return true;
  }

  /// Requests an update for the active capture and reports failures to schedule it.
  void _notifyConfigurationChanged() {
    try {
      _runtime?.configurationChanged(this);
    } catch (error, stack) {
      unawaited(reportError(error, stack));
    }
  }

  @override
  void rejectConfiguration(ScannerConfiguration attempted, Object error) {
    if (_disposed || !configuration.hasSameSettings(attempted)) return;
    _configurationFailure = switch (error) {
      ZoomUnavailableException() || FlashUnavailableException() || InvalidArgumentsException() => _ConfigurationFailure.unsupported,
      _ => _ConfigurationFailure.transient,
    };
  }

  /// Acquires camera ownership, revoking the previous owner's capture immediately.
  Future<void> capture() => _run((runtime) => runtime.capture(this));

  /// Releases ownership while keeping the camera available for a successor.
  Future<void> release() => _run((runtime) => runtime.release(this));

  /// Revokes capture and awaits a physical camera stop.
  Future<void> suspend() => _run((runtime) => runtime.suspend(this));

  /// Applies a focus request to the foreground capture when controls are ready.
  Future<void> focus({required bool locked}) {
    if (!acceptsFocusGesture) return Future.value();
    return _run((runtime) => runtime.focus(this, locked: locked));
  }

  /// Runs a camera command for a registered controller and delivers any failure to its error handler.
  Future<void> _run(Future<void> Function(ScannerRuntime) command) async {
    final runtime = _runtime;
    if (_disposed || runtime == null) return;
    try {
      await command(runtime);
    } catch (error, stack) {
      await reportError(error, stack);
    }
  }

  /// Saves the latest finite, nonempty viewport for recognition and focus mapping.
  void updateGeometry(Size size) {
    if (_disposed || size == _geometry || size.isEmpty || !size.width.isFinite || !size.height.isFinite) return;
    _geometry = size;
    _notifyConfigurationChanged();
  }
}

/// Retry policy for a rejected configuration.
enum _ConfigurationFailure {
  /// A new capture can retry these settings after the current capture ends.
  transient,

  /// Retry requires changed settings or an explicit session restart.
  unsupported,
}
