import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mlkit_scanner/models/barcode.dart';
import 'package:mlkit_scanner/models/camera.dart';
import 'package:mlkit_scanner/models/camera_position.dart';
import 'package:mlkit_scanner/models/camera_resolution.dart';
import 'package:mlkit_scanner/models/crop_rect.dart';
import 'package:mlkit_scanner/platform/ml_kit_channel.dart';
import 'package:mlkit_scanner/platform/scanner_configuration.dart';
import 'package:mlkit_scanner/platform/scanner_runtime.dart';
import 'package:mlkit_scanner/src/platform/scanner_controller.dart';

/// Rear camera for tests that exercise the scanner controls.
const testCamera = Camera(id: 'rear', position: CameraPosition.back, hasTorch: true, supportsPointFocus: true, maxZoomRatio: 100);

/// Initial settings for a scanner with an explicit camera.
const testConfiguration = ScannerConfiguration(
  camera: testCamera,
  cameraPaused: false,
  zoomRatio: 1.0,
  torchEnabled: false,
  cropRect: null,
  scanEnabled: false,
  barcodeFormats: {},
  scanDelay: 0,
  fps: 30,
  resolution: CameraResolution.hd,
  previewEnabled: true,
);

/// Shared platform-channel fixture for scanner tests.
class RuntimeHarness {
  RuntimeHarness() {
    FlutterError.onError = _errors.add;
    ScannerRuntime.instance = runtime;
    messenger.setMockMethodCallHandler(channel, (call) async {
      calls.add(call);
      final arguments = call.arguments;
      if (arguments is Map) {
        if (call.method == 'subscribePreview') previewId = arguments['subscriptionId'] as String;
        if (call.method == 'capture') leases[arguments['viewId'] as int] = arguments['captureId'] as String;
        if (call.method == 'capture' || call.method == 'startScan') {
          final subscription = arguments['subscriptionId'] as String?;
          if (subscription != null) scans[arguments['captureId'] as String] = subscription;
        }
      }
      final response = await handler?.call(call);
      if (response != null) return response;
      switch (call.method) {
        case 'subscribePreview':
          return {'description': null};
        default:
          return null;
      }
    });
  }

  static const channel = MethodChannel('mlkit_channel');

  final calls = <MethodCall>[];

  final _errors = <FlutterErrorDetails>[];

  final _previousErrorHandler = FlutterError.onError;

  final controllers = <BarcodeScannerController>[];

  Future<Object?> Function(MethodCall)? handler;

  late String previewId;

  final leases = <int, String>{};

  final scans = <String, String>{};

  bool terminalFailureExpected = false;

  bool _disposed = false;

  final runtime = ScannerRuntime(MlKitChannel());

  final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;

  Iterable<String> get methods => calls.map((call) => call.method);

  /// Unconsumed framework errors, checked again during teardown.
  Iterable<FlutterErrorDetails> get errors => _errors;

  /// Consumes the single expected error so later failures still fail the test.
  FlutterErrorDetails takeError() {
    final error = _errors.single;
    _errors.clear();
    return error;
  }

  BarcodeScannerController controller({bool scanning = false, ValueChanged<Barcode>? onScan}) {
    final controller = BarcodeScannerController(
      configuration: testConfiguration.copyWith(scanEnabled: scanning),
      onScan: (barcodes) => onScan?.call(barcodes.single),
    );
    controllers.add(controller);
    controller.initialize(runtime: runtime);
    return controller;
  }

  /// Simulates the visible widget requesting capture after the controller resumes.
  Future<void> resumeVisible(BarcodeScannerController controller) async {
    await controller.configure(cameraPaused: false);
    if (!controller.isCurrent) unawaited(controller.capture());
  }

  Future<void> event(int viewId, String value, {String? captureId, String? subscriptionId}) async {
    await frame(
      viewId,
      [
        {'raw_value': value, 'format': 256, 'value_type': 7},
      ],
      captureId: captureId,
      subscriptionId: subscriptionId,
    );
  }

  Future<void> frame(int viewId, List<Map<String, Object?>> barcodes, {String? captureId, String? subscriptionId}) async {
    final lease = captureId ?? leases[viewId];
    await send(
      MethodCall('onScanResult', {
        'viewId': viewId,
        'captureId': lease,
        'subscriptionId': subscriptionId ?? scans[lease],
        'barcodes': barcodes,
      }),
    );
  }

  Future<void> send(MethodCall call) async {
    final reply = Completer<void>();
    messenger.handlePlatformMessage('mlkit_channel', const StandardMethodCodec().encodeMethodCall(call), (_) => reply.complete());
    await reply.future;
  }

  Future<void> dispose() async {
    if (_disposed) return;
    _disposed = true;
    handler = null;
    try {
      for (final controller in controllers) {
        await runtime.unregister(controller);
        controller.dispose();
      }
      if (!terminalFailureExpected) await runtime.dispose();
      expect(_errors, isEmpty, reason: 'Unexpected Flutter errors');
    } finally {
      messenger.setMockMethodCallHandler(channel, null);
      FlutterError.onError = _previousErrorHandler;
    }
  }

  static Future<void> flush() => Future<void>.delayed(Duration.zero);
}

/// Changes test inputs through the same complete-snapshot path as the widget.
extension ScannerTestConfiguration on BarcodeScannerController {
  Future<void> configure({
    double? zoomRatio,
    bool? torchEnabled,
    bool? scanEnabled,
    bool? cameraPaused,
    int? scanDelay,
    CropRect? cropRect,
  }) async => applyConfiguration(
    configuration.copyWith(
      zoomRatio: zoomRatio,
      torchEnabled: torchEnabled,
      scanEnabled: scanEnabled,
      cameraPaused: cameraPaused,
      scanDelay: scanDelay,
      cropRect: cropRect,
    ),
  );
}
