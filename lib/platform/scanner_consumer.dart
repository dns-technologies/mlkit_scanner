import 'dart:ui';

import 'package:flutter/foundation.dart';
import 'package:mlkit_scanner/models/barcode.dart';
import 'package:mlkit_scanner/models/camera.dart';
import 'package:mlkit_scanner/platform/scanner_configuration.dart';

/// Ownership and control readiness, independent of native frame availability.
enum ScannerCaptureState {
  /// The consumer has never owned a capture. Its first capture requires an unpaused camera.
  initial,

  /// Ownership is selected, but native controls are still being initialized.
  starting,

  /// Capture settings are acknowledged and focus controls are available.
  ready,

  /// The scanner retains ownership with frame delivery stopped until a consumer returns.
  idle,

  /// A previous owner that can request a new capture when it needs frames.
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

  /// Opens a settings batch, coalescing changes while a previous command is pending.
  void startSettings();

  /// Returns the accepted settings for [attempted] and retains any [adjustments]
  /// that still apply to the latest request.
  ScannerConfiguration confirmSettings(ScannerConfiguration attempted, Map adjustments);

  /// Completes the open batch once. Set [interrupted] when the camera could
  /// not confirm the batch and individual corrections cannot be reported.
  void finishSettings({bool interrupted = false});

  /// Updates this consumer's ownership and control readiness.
  void setCaptureState(ScannerCaptureState state);

  /// Publishes the camera whose controls are ready for use.
  void setActiveCamera(Camera camera);

  /// Delivers the eligible barcodes from one frame of the active subscription.
  void addScanResult(List<Barcode> barcodes);

  /// Defers error delivery until the current synchronous work finishes.
  /// Completes after the callback returns or the error is discarded because the consumer was disposed.
  Future<void> reportError(Object error, StackTrace stack);
}
