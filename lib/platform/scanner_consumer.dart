import 'dart:ui';

import 'package:flutter/foundation.dart';
import 'package:mlkit_scanner/models/barcode.dart';
import 'package:mlkit_scanner/models/camera.dart';

import 'scanner_configuration.dart';

/// Ownership and control readiness, independent of native frame availability.
enum ScannerCaptureState {
  /// The consumer has never owned a capture. Its first capture requires an unpaused camera.
  initial,

  /// Ownership is selected, but native controls are still being initialized.
  starting,

  /// Capture settings are acknowledged and focus controls are available.
  ready,

  /// A previous owner that can take back an active camera even while paused.
  released,
}

/// Camera consumer contract for desired settings, capture readiness and result delivery.
abstract interface class ScannerConsumer {
  /// Unique consumer identifier that stays the same across captures.
  int get id;

  /// Latest measured viewport for recognition and focus mapping.
  Size get geometry;

  /// Observable ownership and control readiness.
  ValueListenable<ScannerCaptureState> get captureState;

  /// Last camera activated for this consumer, including any pinned physical lens.
  ValueListenable<Camera?> get activeCamera;

  /// Desired settings with any temporary restrictions on recognition applied.
  ScannerConfiguration get configuration;

  /// Whether the consumer requests a frozen preview and suspended recognition.
  bool get cameraPaused;

  /// Whether this consumer owns a capture with barcode recognition enabled.
  bool get isScanning;

  /// Whether the consumer's lifetime, visibility and settings permit a capture request.
  bool get canStartCapture;

  /// Whether the camera rejected the retained settings and must not retry them yet.
  bool get configurationRejected;

  /// Whether this consumer has permanently stopped accepting work.
  bool get isDisposed;

  /// Called to save the current preview. Completes when the image is independent of the live stream.
  Future<void> Function()? get retainPreview;

  /// Records a failed attempt without discarding a newer correction.
  void rejectConfiguration(ScannerConfiguration attempted, Object error);

  /// Updates this consumer's ownership and control readiness.
  void setCaptureState(ScannerCaptureState state);

  /// Publishes the camera whose controls are ready for use.
  void setActiveCamera(Camera camera);

  /// Delivers the eligible barcodes from one frame of the active subscription.
  void addScanResult(List<Barcode> barcodes);

  /// Delivers a native torch change without changing desired settings.
  void addTorchState(bool enabled);

  /// Defers error delivery until the current synchronous work finishes.
  /// Completes after the callback returns or the error is discarded because the consumer was disposed.
  Future<void> reportError(Object error, StackTrace stack);
}
