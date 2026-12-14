import 'dart:async';
import 'dart:ui';

import '../exceptions/scanner_exception.dart';
import '../models/barcode.dart';
import '../models/camera.dart';
import '../utils/mlkit_utils.dart';
import 'ml_kit_channel.dart';
import 'scanner_configuration.dart';
import 'scanner_consumer.dart';
import 'scanner_resources.dart';

/// Exclusive camera session that applies the latest requested settings and filters events by ownership.
class ScannerCaptureSession {
  ScannerCaptureSession({required this.channel, required this.consumer, required this.resources});

  /// Shared camera resources and the optional Flutter preview subscription.
  final ScannerResources resources;

  /// Camera whose controls are active, including any pinned physical lens.
  Camera? get _activeCamera => consumer.activeCamera.value;

  /// Native transport for the selected capture.
  final MlKitChannel channel;

  /// Consumer whose retained settings drive this capture.
  final ScannerConsumer consumer;

  /// Cancellation signal for callers waiting for this session to start.
  final _closed = Completer<void>();

  /// Native capture accepting commands and events while the camera is in use.
  String? _captureId;

  /// Stopped capture retained only for release if this owner leaves before resuming.
  String? _stoppedId;

  /// ID of the recognition subscription allowed to deliver results, including during startup.
  String? _subscriptionId;

  /// Last acknowledged camera settings and format selection.
  ScannerConfiguration? _appliedCamera;

  /// Cooldown for the last started scan, cleared when cancellation is requested.
  int? _scanDelay;

  /// Last viewport size acknowledged by the native camera.
  Size? _appliedGeometry;

  /// Completion shared by settings and focus requests currently being applied.
  Future<void>? _draining;

  /// Whether another pass is needed even if the current operation fails.
  bool _reconcileRequested = false;

  /// Focus mode requested by the latest pending gesture, or null when no gesture is waiting.
  bool? _pendingFocusLocked;

  /// Whether the session still admits commands and events.
  bool get active => !_closed.isCompleted && !consumer.isDisposed;

  /// Whether initial setup has completed and subsequent settings can be applied.
  bool get _started => switch (consumer.captureState.value) {
    ScannerCaptureState.ready || ScannerCaptureState.idle => true,
    ScannerCaptureState.initial || ScannerCaptureState.starting || ScannerCaptureState.released => false,
  };

  /// Delivers results only to the view and subscription that requested them.
  void deliverScan(ScannerEvent<List<Barcode>> event) {
    if (owns(event) && consumer.isScanning && _subscriptionId != null && event.subscriptionId == _subscriptionId) {
      // A filter change may still be waiting for an earlier native command.
      final formats = consumer.configuration.barcodeFormats;
      final candidates =
          formats.isEmpty ? event.value : List<Barcode>.unmodifiable(event.value.where((barcode) => formats.contains(barcode.format)));
      if (candidates.isNotEmpty) consumer.addScanResult(candidates);
    }
  }

  /// Delivers torch changes for this capture even while recognition is paused.
  void deliverTorch(ScannerEvent<bool> event) {
    if (owns(event)) consumer.addTorchState(event.value);
  }

  /// Whether the event belongs to this active capture and its view.
  bool owns(ScannerEvent event) => active && event.viewId == consumer.id && _captureId != null && event.captureId == _captureId;

  /// Starts the session after preparation. Revoking ownership ends the wait immediately.
  Future<void> start(Future<void> preparation) => Future.any([_start(preparation), _closed.future]);

  /// Applies initial settings once the camera is available to this session.
  Future<void> _start(Future<void> preparation) async {
    await preparation;
    if (active) await _drain();
  }

  /// Schedules the latest settings for the active capture and immediately blocks results from disabled scans.
  /// Changes during startup are included in the initial setup.
  Future<void> update() {
    if (!consumer.isScanning) _subscriptionId = null;
    _reconcileRequested = true;
    if (!_started || !active) return Future.value();
    // Schedule once so synchronous changes share the latest settings and one completion.
    return _draining ??= Future<void>.microtask(_drain);
  }

  /// Requests a focus mode after pending camera changes. Only the latest waiting gesture takes effect.
  Future<void> focus(bool locked) async {
    if (!active || consumer.captureState.value != ScannerCaptureState.ready) return;
    _pendingFocusLocked = locked;
    await update();
  }

  /// Revokes ownership immediately and releases the native capture, optionally stopping the camera.
  /// Call once per session.
  Future<void> close({bool pause = false}) async {
    _closed.complete();
    final id = _captureId ?? _stoppedId;
    if (id == null) return;
    try {
      if (pause && _captureId != null) await channel.stopCamera(captureId: id, retainPreview: consumer.configuration.previewEnabled);
    } finally {
      await channel.release(id);
    }
  }

  /// Activates the requested camera with its viewport, controls and recognition settings.
  Future<void> _activate(ScannerConfiguration desired) async {
    final previous = _appliedCamera;
    if (previous != null && desired.replacesPreview(previous)) {
      await resources.retain(consumer);
      if (!active || !consumer.configuration.needsFrames) return;
    }
    final selected = desired.camera;
    final geometry = consumer.geometry;
    _stoppedId = null;
    final id = _captureId ??= MlKitChannel.newId();
    final subscription = _subscriptionId = desired.recognitionEnabled ? MlKitChannel.newId() : null;
    await channel.capture(viewId: consumer.id, captureId: id, configuration: desired, geometry: geometry, subscriptionId: subscription);
    if (!active) return;
    final flashRequested = desired.torchEnabled && (_activeCamera != selected || _appliedCamera?.torchEnabled != true);
    consumer.setActiveCamera(selected);
    _appliedCamera = desired;
    _appliedGeometry = geometry;
    _scanDelay = subscription == null ? null : desired.scanDelay;
    if (flashRequested && !selected.hasTorch) await _reportUnsupportedTorch();
  }

  /// Reports an unsupported request without interrupting capture or recognition.
  Future<void> _reportUnsupportedTorch() async {
    if (active && MLKitUtils.throwOnUnsupportedCameraFeatures && consumer.configuration.torchEnabled) {
      await consumer.reportError(FlashUnavailableException(message: 'Torch is unavailable'), StackTrace.current);
    }
  }

  /// Applies pending changes until the active capture matches the requested settings.
  /// Startup errors fail the capture. Later errors are reported once per failed operation.
  Future<void> _drain() async {
    try {
      while (active) {
        _reconcileRequested = false;
        try {
          if (await _applyNextChange()) continue;
        } catch (error, stack) {
          if (!active) return;
          if (!_started) rethrow;
          await consumer.reportError(error, stack);
        }
        if (!_reconcileRequested) break;
      }
    } finally {
      _draining = null;
    }
    // Publish readiness before yielding so no update can fall between startup and normal operation.
    if (active) consumer.setCaptureState(_captureId == null ? ScannerCaptureState.idle : ScannerCaptureState.ready);
  }

  /// Stops frame delivery without disposing the scanner or giving up Flutter ownership.
  Future<bool> _stopUnusedCamera() async {
    _pendingFocusLocked = null;
    if (_captureId case final id?) {
      if (consumer.configuration.previewEnabled && resources.previewEnabled) {
        await resources.retain(consumer);
        if (!active) return false;
        if (consumer.configuration.needsFrames) return true;
      }
      _stoppedId = id;
      _captureId = null;
      _subscriptionId = null;
      _scanDelay = null;
      _appliedCamera = null;
      _appliedGeometry = null;
      // Withdraw the preview subscription even if the native stop reports an error.
      _reconcileRequested = true;
      await channel.stopCamera(captureId: id, retainPreview: consumer.configuration.previewEnabled);
      return true;
    }
    if (resources.previewEnabled) {
      await resources.open(previewEnabled: false);
      return true;
    }
    return false;
  }

  /// Applies the next pending camera, recognition or focus change. Returns whether more work may remain.
  Future<bool> _applyNextChange() async {
    if (!consumer.configuration.needsFrames) return _stopUnusedCamera();

    // Stop an existing subscription even if the camera rejected a control.
    if (!consumer.isScanning && _scanDelay != null) {
      _scanDelay = null;
      // Even if cancellation fails, apply independent settings without retrying the same stop.
      _reconcileRequested = true;
      await channel.cancelScan(captureId: _captureId!);
      return true;
    }

    final desired = consumer.configuration;
    final applied = _appliedCamera;
    final rejected = consumer.configurationRejected;
    final geometry = consumer.geometry;
    final needsCapture = applied == null || !applied.hasSameCapture(desired);
    if (_captureId != null && geometry != _appliedGeometry && (rejected || !needsCapture)) {
      await channel.updatePreviewGeometry(_captureId!, geometry);
      if (active) _appliedGeometry = geometry;
      return true;
    }

    if (!rejected) {
      final previousSubscription = _subscriptionId;
      try {
        if (resources.previewEnabled != desired.previewEnabled) {
          await resources.open(previewEnabled: desired.previewEnabled);
          return true;
        }
        if (needsCapture) {
          await _activate(desired);
          return true;
        }
        if (await _applyNextSetting(desired, applied)) return true;
      } catch (error, stack) {
        if (!active) return false;
        if (_subscriptionId != previousSubscription) _subscriptionId = null;
        _appliedCamera = null;
        consumer.rejectConfiguration(desired, error);
        if (_started || consumer.configuration.hasSameSettings(desired)) rethrow;
        // A correction arrived before startup completed. Keep this capture alive.
        await consumer.reportError(error, stack);
        return true;
      }
    }

    if (_reconcileRequested) return true;
    final locked = _pendingFocusLocked;
    if (locked == null || !active) return false;
    _pendingFocusLocked = null;
    if (_activeCamera?.supportsPointFocus == true) {
      await channel.focus(_captureId!, locked);
    } else if (MLKitUtils.throwOnUnsupportedCameraFeatures) {
      await consumer.reportError(FocusUnavailableException(message: 'Point focus is unavailable'), StackTrace.current);
    }
    return true;
  }

  /// Applies one camera or recognition setting and returns whether a native command was needed.
  Future<bool> _applyNextSetting(ScannerConfiguration desired, ScannerConfiguration applied) async {
    final id = _captureId!;
    if (!applied.hasSameCameraSettings(desired)) {
      final torchChanged = applied.torchEnabled != desired.torchEnabled;
      final hasTorch = desired.camera.hasTorch;
      final fps = applied.fps != desired.fps ? desired.fps : null;
      final zoom = applied.zoomRatio != desired.zoomRatio ? desired.zoomRatio : null;
      final crop = !applied.hasSameCrop(desired) ? desired.effectiveCropRect : null;
      final torch = torchChanged && hasTorch ? desired.torchEnabled : null;
      if (fps != null || zoom != null || crop != null || torch != null) {
        await channel.updateCameraSettings(captureId: id, fps: fps, zoomRatio: zoom, torchEnabled: torch, cropRect: crop);
      }
      _appliedCamera = desired;
      if (torchChanged && !hasTorch && desired.torchEnabled) await _reportUnsupportedTorch();
    } else if (desired.recognitionEnabled && _subscriptionId == null) {
      final subscription = _subscriptionId = MlKitChannel.newId();
      await channel.startScan(desired.scanDelay, captureId: id, subscriptionId: subscription);
      _scanDelay = desired.scanDelay;
    } else if (desired.recognitionEnabled && _scanDelay != desired.scanDelay) {
      await channel.setScanDelay(desired.scanDelay, captureId: id);
      _scanDelay = desired.scanDelay;
    } else {
      return false;
    }
    return true;
  }
}
