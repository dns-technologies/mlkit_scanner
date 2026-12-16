import 'dart:async';
import 'dart:developer' as developer;
import 'dart:math';

import 'package:async/async.dart' show AsyncCache;
import 'package:flutter/services.dart';
import 'package:mlkit_scanner/platform/scanner_configuration.dart';

import '../exceptions/scanner_exception.dart';
import '../models/barcode.dart';
import '../models/camera.dart';
import '../models/crop_rect.dart';
import 'scanner_preview.dart';

/// Native event with the identity of the originating capture.
typedef ScannerEvent<T> =
    ({
      /// Logical consumer identifier associated with the native operation.
      int viewId,

      /// Capture identifier, absent when the native event has no owner.
      String? captureId,

      /// Recognition subscription identifier, present only for scan results.
      String? subscriptionId,

      /// Decoded payload for this capture.
      T value,
    });

/// A preview endpoint's metadata snapshot, including output withdrawal as null.
typedef PreviewEvent =
    ({
      /// Endpoint that owns this preview metadata event or initial snapshot.
      String subscriptionId,

      /// Registered output metadata; null withdraws a previously available texture.
      ScannerPreviewDescription? description,
    });

/// Typed access to the scanner platform channel.
final class MlKitChannel {
  factory MlKitChannel() => _instance ??= MlKitChannel._();

  MlKitChannel._() {
    _channel.setMethodCallHandler((call) async {
      if (call.method == 'onPreviewState') {
        try {
          _publishPreview(call.arguments);
        } on Object {
          // Malformed native events cannot mutate preview state.
        }
      } else if (call.method == 'onScanResult') {
        final event = _decodeClientEvent(call.arguments, 'barcodes', (value) {
          return List<Barcode>.unmodifiable((value as List).map((item) => Barcode.fromJson(Map<String, dynamic>.from(item as Map))));
        });
        if (event != null && event.value.isNotEmpty) _scanResultStreamController.add(event);
      } else if (call.method == 'changeTorchStateMethod') {
        final event = _decodeClientEvent(call.arguments, 'value', (value) => value as bool);
        if (event != null) _torchToggleStreamController.add(event);
      } else if (call.method == 'onCaptureError') {
        final event = _decodeClientEvent(call.arguments, 'error', (value) {
          final error = value as Map;
          return ScannerException.fromPlatformException(
            PlatformException(
              code: error['code'] as String,
              message: error['message'] as String?,
              stacktrace: error['stacktrace'] as String?,
            ),
          );
        });
        if (event != null) _captureErrors.add(event);
      }
    });
  }

  /// Shared channel instance responsible for native event delivery.
  static MlKitChannel? _instance;

  /// Entropy source for capture and subscription identifiers across app restarts.
  static final _random = Random.secure();

  /// Transport for scanner commands and metadata. Video frames stay on the device.
  final MethodChannel _channel = const MethodChannel('mlkit_channel');

  /// Broadcast source for barcodes tagged with capture and subscription IDs.
  final _scanResultStreamController = StreamController<ScannerEvent<List<Barcode>>>.broadcast();

  /// Broadcast source for iOS torch changes tagged with the originating capture.
  final StreamController<ScannerEvent<bool>> _torchToggleStreamController = StreamController<ScannerEvent<bool>>.broadcast();

  /// Terminal failures after the native capture command has already completed.
  final _captureErrors = StreamController<ScannerEvent<ScannerException>>.broadcast();

  /// Synchronous preview metadata notifications.
  final _previews = StreamController<PreviewEvent>.broadcast(sync: true);

  /// Local subscription IDs that receive updates from the shared preview stream.
  final _previewIds = <String>{};

  /// Native preview subscription ID, valid until the last local listener leaves.
  String? _previewSource;

  /// Shares camera discovery only while the native request is running.
  final _cameraDiscovery = AsyncCache<List<Camera>>.ephemeral();

  /// Preview metadata changes for all live output subscriptions.
  Stream<PreviewEvent> get previewEvents => _previews.stream;

  /// One nonempty list per recognized frame, tagged with the native source view.
  Stream<ScannerEvent<List<Barcode>>> get scanResults => _scanResultStreamController.stream;

  /// All iOS torch changes, tagged with the native source view.
  Stream<ScannerEvent<bool>> get torchToggleStream => _torchToggleStreamController.stream;

  /// Asynchronous camera failures tagged with the originating capture.
  Stream<ScannerEvent<ScannerException>> get captureErrors => _captureErrors.stream;

  /// Creates an identifier for one capture or subscription lifetime.
  static String newId() => List.generate(4, (_) => _random.nextInt(0x100000000).toRadixString(16).padLeft(8, '0')).join();

  /// Records failed native cleanup while preserving the original scanner error for the caller.
  static void logCleanupError(Object error, StackTrace stack) {
    developer.log('Scanner cleanup failed', name: 'mlkit_scanner', error: error, stackTrace: stack);
  }

  /// Forwards one native update to every still-subscribed Dart consumer.
  void _publishPreview(Object? arguments) {
    if (arguments is! Map || arguments['subscriptionId'] != _previewSource) return;
    final description = _decodePreview(arguments);
    for (final id in _previewIds.toList()) {
      if (_previewIds.contains(id)) _previews.add((subscriptionId: id, description: description));
    }
  }

  /// Decodes a preview snapshot. Returns null when the native texture has been withdrawn.
  ScannerPreviewDescription? _decodePreview(Map values) {
    final description = values['description'];
    return description == null ? null : ScannerPreviewDescription.fromJson(description as Map);
  }

  /// Decodes a view-scoped native event and ignores malformed payloads.
  ScannerEvent<T>? _decodeClientEvent<T>(Object? arguments, String valueKey, T Function(Object? value) decodeValue) {
    if (arguments is! Map) return null;
    final viewId = arguments['viewId'];
    if (viewId is! int || !arguments.containsKey(valueKey)) return null;

    try {
      return (
        viewId: viewId,
        captureId: arguments['captureId'] as String?,
        subscriptionId: arguments['subscriptionId'] as String?,
        value: decodeValue(arguments[valueKey]),
      );
    } on Object {
      return null;
    }
  }

  /// Runs a channel command and reports platform failures as [ScannerException]s.
  Future<T?> _invokeMethod<T>(String method, [Object? arguments]) async {
    try {
      return await _channel.invokeMethod<T>(method, arguments);
    } on PlatformException catch (error, stackTrace) {
      Error.throwWithStackTrace(ScannerException.fromPlatformException(error), stackTrace);
    }
  }

  /// Runs a command that acknowledges completion without returning data.
  Future<void> _invokeVoidMethod(String method, Object? arguments) => _invokeMethod<void>(method, arguments);

  /// Requests a physical camera stop for the specified capture lease.
  Future<void> stopCamera({required String captureId, required bool retainPreview}) =>
      _invokeVoidMethod('pauseCameraMethod', {'captureId': captureId, 'retainPreview': retainPreview});

  /// Acquires the camera with the requested settings and optional recognition subscription.
  /// Events may arrive before completion. The caller must be ready to accept the supplied IDs.
  Future<void> capture({
    required int viewId,
    required String captureId,
    required ScannerConfiguration configuration,
    required Size geometry,
    String? subscriptionId,
  }) => _invokeVoidMethod('capture', {
    'viewId': viewId,
    'captureId': captureId,
    'configuration': configuration.toCaptureArguments(),
    'geometry': {'width': geometry.width, 'height': geometry.height},
    'subscriptionId': subscriptionId,
    'delay': configuration.scanDelay,
  });

  /// Applies a batch of camera controls without restarting the preview.
  /// Omitted controls keep their current values. Completion covers all requested changes.
  Future<void> updateCameraSettings({required String captureId, int? fps, double? zoomRatio, bool? torchEnabled, CropRect? cropRect}) =>
      _invokeVoidMethod('updateCameraSettings', {
        'captureId': captureId,
        if (fps != null) 'fps': fps,
        if (zoomRatio != null) 'zoomRatio': zoomRatio,
        if (torchEnabled != null) 'torchEnabled': torchEnabled,
        if (cropRect != null) 'cropRect': cropRect.toJson(),
      });

  /// Sets the minimum interval in milliseconds between successful recognitions.
  Future<void> setScanDelay(int delay, {required String captureId}) =>
      _invokeVoidMethod('setScanDelay', {'delay': delay, 'captureId': captureId});

  /// Starts a recognition subscription with a cooldown of [delay] milliseconds.
  Future<void> startScan(int delay, {required String captureId, required String subscriptionId}) =>
      _invokeVoidMethod('startScan', {'type': 0, 'delay': delay, 'captureId': captureId, 'subscriptionId': subscriptionId});

  /// Stops recognition without stopping preview.
  Future<void> cancelScan({required String captureId}) => _invokeVoidMethod('cancelScan', {'captureId': captureId});

  /// Releases the specified capture while keeping the camera available for reuse.
  Future<void> release(String id) => _invokeVoidMethod('release', {'captureId': id});

  /// Releases the camera, analyzer and texture. Completes when native cleanup finishes.
  Future<void> disposeScanner() => _invokeVoidMethod('disposeScanner', null);

  /// Subscribes to shared preview changes and returns the initial snapshot.
  /// Updates can arrive before completion. Reusing an active subscription ID throws [StateError].
  Future<PreviewEvent> subscribePreview({String? subscriptionId}) async {
    final id = subscriptionId ?? newId();
    if (!_previewIds.add(id)) throw StateError('Duplicate preview subscription');
    final source = _previewSource ??= id;
    try {
      final reply = await _invokeMethod<Map>('subscribePreview', {'subscriptionId': source});
      if (reply == null) throw const FormatException('Missing preview snapshot');
      return (subscriptionId: id, description: _decodePreview(reply));
    } catch (_) {
      await unsubscribePreview(id).catchError(logCleanupError);
      rethrow;
    }
  }

  /// Removes a local preview subscription. The last removal also ends the native subscription.
  Future<void> unsubscribePreview(String id) async {
    if (!_previewIds.remove(id) || _previewIds.isNotEmpty) return;
    final source = _previewSource;
    _previewSource = null;
    await _invokeVoidMethod('unsubscribePreview', {'subscriptionId': source});
  }

  /// Updates viewport mapping without reallocating the shared texture.
  Future<void> updatePreviewGeometry(String id, Size size) =>
      _invokeVoidMethod('updatePreviewGeometry', {'captureId': id, 'width': size.width, 'height': size.height});

  /// Requests continuous or locked focus at the current crop center.
  Future<void> focus(String id, bool locked) => _invokeVoidMethod('focus', {'captureId': id, 'locked': locked});

  /// Standalone cameras and logical cameras with their physical lenses.
  Future<List<Camera>> getAvailableCameras() => _cameraDiscovery.fetch(() async {
    final devices = (await _invokeMethod<List<dynamic>>('getAvailableCameras'))!;
    return List.unmodifiable(devices.map((device) => Camera.fromJson(Map<String, dynamic>.from(device))));
  });
}
