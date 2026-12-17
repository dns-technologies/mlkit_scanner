import 'dart:async';
import 'dart:ui';

import 'package:flutter/foundation.dart';
import 'package:meta/meta.dart' as meta;
import 'package:mlkit_scanner/exceptions/scanner_exception.dart';
import 'package:mlkit_scanner/models/barcode.dart';
import 'package:mlkit_scanner/models/camera.dart';
import 'package:mlkit_scanner/models/camera_setting_failure.dart';
import 'package:mlkit_scanner/models/crop_rect.dart';
import 'package:mlkit_scanner/platform/scanner_configuration.dart';
import 'package:mlkit_scanner/platform/scanner_consumer.dart';
import 'package:mlkit_scanner/platform/scanner_preview.dart';
import 'package:mlkit_scanner/platform/scanner_runtime.dart';
import 'package:mlkit_scanner/src/platform/scanner_settings.dart';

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
    this.retainPreview,
    this.onSettingsStart,
    this.onSettingsResult,
  }) : _settings = ScannerSettings(configuration) {
    _platformSupported();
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

  /// Called outside build when a new batch of settings starts.
  final VoidCallback? onSettingsStart;

  /// Called once per batch with its failures, or an empty list on success.
  final ValueChanged<List<CameraSettingFailure<Object?>>>? onSettingsResult;

  /// Requested settings and pending corrections for this consumer.
  final ScannerSettings _settings;

  /// Whether a batch is awaiting confirmation or interruption.
  bool _applying = false;

  /// Whether camera selection is unavailable on the current platform.
  bool _unsupportedPlatform = false;

  /// Retry policy for a native failure of the last locally valid settings.
  _ConfigurationFailure? _configurationFailure;

  /// Last valid viewport, retained across camera handoffs.
  Size _geometry = const Size(1, 1);

  /// Whether this consumer is in the foreground and may receive recognition results.
  bool _foreground = true;

  /// Called once per frame containing eligible barcodes for this consumer.
  final ValueChanged<List<Barcode>>? onScan;

  /// Observable ownership and control readiness for this consumer.
  final _captureState = ValueNotifier(ScannerCaptureState.initial);

  /// Camera whose controls are available for this capture.
  final _activeCamera = ValueNotifier<Camera?>(null);

  /// Whether disposal has begun and the controller must ignore further commands and events.
  bool _disposed = false;

  @override
  bool get isDisposed => _disposed;

  @override
  ScannerConfiguration get configuration {
    final settings = _settings.effective;
    return _foreground ? settings : settings.copyWith(scanEnabled: false);
  }

  @override
  bool get isScanning => _foreground && isCurrent && configuration.recognitionEnabled;

  /// Whether the preview should hold its own frame instead of showing the shared stream.
  bool get previewPaused => !isCurrent || configuration.cameraPaused;

  /// Recognition and focus area from the last locally valid settings.
  CropRect get cropRect => _settings.effective.effectiveCropRect;

  @override
  ValueListenable<Camera?> get activeCamera => _activeCamera;

  /// Whether a gesture can change the focus of the active camera.
  bool get canFocus =>
      _foreground &&
      _captureState.value == ScannerCaptureState.ready &&
      isCurrent &&
      configuration.needsFrames &&
      _activeCamera.value?.supportsPointFocus == true;

  @override
  bool get canStartCapture {
    if (_runtime == null || _disposed || _unsupportedPlatform || configurationRejected) return false;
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
  void setCaptureState(ScannerCaptureState state) {
    if (_disposed) return;
    if (state == ScannerCaptureState.released && _configurationFailure == _ConfigurationFailure.transient) {
      _configurationFailure = null;
    }
    if (state == ScannerCaptureState.released) finishSettings(interrupted: true);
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

  /// Checks camera availability by platform and reports an unsupported platform once.
  bool _platformSupported() {
    final platform = defaultTargetPlatform;
    final unsupported = platform != TargetPlatform.iOS && platform != TargetPlatform.android;
    if (unsupported && !_unsupportedPlatform) {
      unawaited(reportError(UnsupportedError('Camera selection is not supported on this platform'), StackTrace.current));
    }
    _unsupportedPlatform = unsupported;
    return !_unsupportedPlatform;
  }

  /// Schedules callbacks outside build so a parent can update loading state.
  void _notifySettings(VoidCallback callback) {
    scheduleMicrotask(() {
      if (_disposed) return;
      try {
        callback();
      } catch (error, stack) {
        FlutterError.reportError(FlutterErrorDetails(exception: error, stack: stack, library: 'mlkit_scanner'));
      }
    });
  }

  @override
  void startSettings() {
    if (_applying || _disposed) return;
    _applying = true;
    _notifySettings(() => onSettingsStart?.call());
  }

  @override
  ScannerConfiguration confirmSettings(ScannerConfiguration attempted, Map adjustments) => _settings.confirm(attempted, adjustments);

  @override
  void finishSettings({bool interrupted = false}) {
    if (!_applying) return;
    _applying = false;
    final failures = _settings.finish(interrupted: interrupted);
    _notifySettings(() => onSettingsResult?.call(failures));
  }

  /// Retains the latest request and returns whether a settings update is needed.
  /// Restoring confirmed values alone issues no camera command or callback.
  bool applyConfiguration(ScannerConfiguration next) {
    if (_disposed || !_platformSupported() || !_settings.request(next)) return false;
    _configurationFailure = null;
    if (isCurrent && (configuration.needsFrames || _captureState.value != ScannerCaptureState.idle)) startSettings();
    _notifyConfigurationChanged();
    return true;
  }

  /// Requests an update for the active capture and reports failures to schedule it.
  void _notifyConfigurationChanged() {
    try {
      _runtime?.configurationChanged(this);
    } catch (error, stack) {
      finishSettings(interrupted: true);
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
    if (!canFocus) return Future.value();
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
