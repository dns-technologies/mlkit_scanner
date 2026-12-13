import 'dart:async';

import 'package:flutter/foundation.dart';

import 'ml_kit_channel.dart';
import 'scanner_capture.dart';
import 'scanner_consumer.dart';
import 'scanner_preview.dart';
import 'scanner_resources.dart';

/// Coordinates exclusive camera ownership and delayed shutdown between captures.
class ScannerRuntime {
  ScannerRuntime(this._channel) : _resources = ScannerResources(_channel) {
    _events.add(_channel.scanResults.listen((event) => _session?.deliverScan(event)));
    _events.add(_channel.torchToggleStream.listen((event) => _session?.deliverTorch(event)));
    _events.add(
      _channel.captureErrors.listen((event) {
        final session = _session;
        if (session != null && session.owns(event)) unawaited(_reportCaptureFailure(session, event.value));
      }),
    );
  }

  /// App-wide grace period used when scheduling the next idle shutdown.
  static Duration _cameraShutdownDelay = const Duration(milliseconds: 300);

  /// App-wide owner of shared scanner resources.
  static ScannerRuntime _instance = ScannerRuntime(MlKitChannel());

  /// Native command and event transport for this runtime.
  final MlKitChannel _channel;

  /// Shared preview subscription and frame copies that outlive individual captures.
  final ScannerResources _resources;

  /// Registered consumers, including those without an active capture.
  final _consumers = <ScannerConsumer>{};

  /// Event listeners forwarding native results to the selected capture.
  final _events = <StreamSubscription>[];

  /// Current camera session, including one still waiting for activation.
  ScannerCaptureSession? _session;

  /// Last accepted capture, including while its owner is idle or awaiting cleanup.
  ScannerCaptureSession? _lastCapture;

  /// Deadline for releasing the camera while idle or manually paused.
  Timer? _idle;

  /// Completion of native cleanup that must finish before the camera can be reused.
  Completer<void>? _disposal;

  /// Pending physical camera stop and the consumer that requested it.
  ({ScannerConsumer owner, Future<void> done})? _pause;

  /// Completion of permanent shutdown, shared by all callers of [dispose].
  Future<void>? _closing;

  /// Whether permanent shutdown has begun.
  bool get _disposed => _closing != null;

  /// Delay before releasing an idle camera; existing timers keep their deadline.
  static Duration get cameraShutdownDelay => _cameraShutdownDelay;

  /// Sets the grace period for future shutdowns. Negative durations are invalid.
  static set cameraShutdownDelay(Duration value) {
    if (value.isNegative) {
      throw ArgumentError.value(value, 'cameraShutdownDelay', 'Must not be negative');
    }
    _cameraShutdownDelay = value;
  }

  /// Shared runtime for consumers that use the same camera and preview.
  static ScannerRuntime get instance => _instance;

  /// Replaces the runtime at the test boundary before mounting consumers.
  @visibleForTesting
  static set instance(ScannerRuntime value) => _instance = value;

  /// Read-only output metadata for consumers of the shared preview.
  ValueListenable<ScannerPreviewDescription?> get preview => _resources.preview;

  /// Registers a consumer without extending the camera lifetime.
  void register(ScannerConsumer consumer) {
    if (_disposed || consumer.isDisposed) {
      throw StateError('Scanner is disposed');
    }
    _consumers.add(consumer);
  }

  /// Removes a consumer and releases capture only if it still owns one.
  Future<void> unregister(ScannerConsumer consumer) async {
    if (!_consumers.remove(consumer)) return;
    if (identical(_lastCapture?.consumer, consumer)) _lastCapture = null;
    await _closeSession(consumer, pause: false);
  }

  /// Whether this consumer owns a capture that still admits commands.
  bool isCurrent(ScannerConsumer consumer) => _session?.consumer == consumer && _session!.active;

  /// Whether the consumer was the last owner and no capture is currently selected.
  bool canRestoreCapture(ScannerConsumer consumer) => _session == null && identical(_lastCapture?.consumer, consumer);

  /// Whether the runtime and consumer both allow a new capture.
  bool _canCapture(ScannerConsumer consumer) {
    if (_disposed || !_consumers.contains(consumer) || !consumer.canStartCapture) return false;
    if (!consumer.cameraPaused) return true;
    // Only a returning owner can take over a running camera while paused.
    return consumer.captureState.value == ScannerCaptureState.released && _session?.active == true;
  }

  /// Transfers camera ownership and starts applying the consumer's settings.
  /// A newer capture can supersede this request before setup completes.
  Future<void> capture(ScannerConsumer consumer) async {
    if (!_canCapture(consumer) || isCurrent(consumer)) return;
    final previous = _session;
    final retention = _resources.retain(previous?.consumer);
    // The frame callback can synchronously change ownership or invalidate the incoming settings.
    if (_session != previous || !_canCapture(consumer)) return;
    final session = ScannerCaptureSession(channel: _channel, consumer: consumer);
    _session = session;
    _lastCapture = session;
    _updateIdleDisposal();
    if (previous != null) {
      unawaited(previous.close().catchError(previous.consumer.reportError));
      previous.consumer.setCaptureState(ScannerCaptureState.released);
    }
    // A release listener can synchronously hand ownership to another consumer.
    if (!session.active) return;
    consumer.setCaptureState(ScannerCaptureState.starting);
    try {
      await session.start(_prepareCapture(session, retention));
    } catch (error, stack) {
      if (await _closeFailedCapture(session)) Error.throwWithStackTrace(error, stack);
    }
  }

  /// Reports a terminal camera failure that arrived after the capture command returned.
  Future<void> _reportCaptureFailure(ScannerCaptureSession session, Object error) async {
    if (await _closeFailedCapture(session)) await session.consumer.reportError(error, StackTrace.current);
  }

  /// Releases a failed capture and checks whether its error still belongs to the last request.
  Future<bool> _closeFailedCapture(ScannerCaptureSession session) async {
    if (!identical(_session, session)) return false;
    _session = null;
    final closing = session.close();
    session.consumer.setCaptureState(ScannerCaptureState.released);
    _updateIdleDisposal();
    await closing.catchError(MlKitChannel.logCleanupError);
    // The same controller can start a different capture while release is pending.
    return identical(_lastCapture, session);
  }

  /// Revokes ownership while leaving the stream warm for the next capture.
  Future<void> release(ScannerConsumer consumer) => _closeSession(consumer, pause: false);

  /// Revokes the consumer's capture and awaits a physical camera stop.
  Future<void> suspend(ScannerConsumer consumer) => _closeSession(consumer, pause: true);

  /// Makes the shared preview available after pending frame copies, camera stops and resource cleanup.
  Future<void> _prepareCapture(ScannerCaptureSession session, Future<void> retention) async {
    await Future.wait([retention, if (_pause?.done case final pause?) pause.catchError((Object _) {})]);
    await _disposal?.future;
    if (!session.active) return;
    if (!_resources.allocated && session.consumer.cameraPaused) {
      await release(session.consumer);
      return;
    }
    await _resources.open();
  }

  /// Cancels an idle deadline when an unpaused capture needs the camera.
  void _cancelIdleDisposal() {
    _idle?.cancel();
    _idle = null;
  }

  /// Schedules shutdown for an idle camera or cancels it for an active capture. An existing deadline is never extended.
  void _updateIdleDisposal() {
    final session = _session;
    if (session != null && !session.consumer.cameraPaused) {
      _cancelIdleDisposal();
      return;
    }
    if (_disposed || _disposal != null || _idle != null) return;
    if (_session == null && !_resources.allocated) return;
    // Allow quick handoffs while bounding how long an idle camera can stay allocated.
    _idle = Timer(cameraShutdownDelay, () {
      _idle = null;
      unawaited(_disposeResources().catchError(_reportError));
    });
  }

  /// Releases the consumer's capture, optionally stopping the camera.
  Future<void> _closeSession(ScannerConsumer consumer, {required bool pause}) async {
    final session = _session;
    if (session == null || session.consumer != consumer) {
      if (_pause?.owner == consumer) await _pause?.done;
      return;
    }
    _resources.retain(consumer);
    if (_session != session) return;
    _session = null;
    var closing = session.close(pause: pause);
    if (pause) {
      // A capture cancelled before allocation must still wait for the previous
      // owner's physical stop. That owner remains responsible for its error.
      if (_pause?.done case final pending?) {
        closing = Future.wait<void>([pending.catchError((Object _) {}), closing]).then<void>((_) {});
      }
      _pause = (owner: consumer, done: closing);
    }
    consumer.setCaptureState(ScannerCaptureState.released);
    _updateIdleDisposal();
    try {
      await closing;
    } finally {
      if (identical(_pause?.done, closing)) _pause = null;
    }
  }

  /// Applies a focus gesture only while its consumer owns the camera.
  Future<void> focus(ScannerConsumer consumer, {required bool locked}) async {
    if (isCurrent(consumer)) await _session!.focus(locked);
  }

  /// Applies changed settings to the current capture and updates its idle deadline.
  void configurationChanged(ScannerConsumer consumer) {
    if (!isCurrent(consumer)) return;
    unawaited(_session!.update());
    _updateIdleDisposal();
  }

  /// Releases idle camera resources. Concurrent callers share the same cleanup and new captures wait for it.
  Future<void> _disposeResources() {
    if (_disposal case final current?) return current.future;
    final operation = Completer<void>();
    _disposal = operation;
    final session = _session;
    final release = session == null ? null : _closeSession(session.consumer, pause: false);
    operation.complete(_shutdown(release));
    return operation.future;
  }

  /// Withdraws the preview immediately and releases native resources once pending frame copies and camera work finish.
  Future<void> _shutdown(Future<void>? release) async {
    try {
      await Future.wait<void>([
        if (release != null) release,
        _resources.close(),
        if (_pause?.done case final pause?) pause.catchError((Object _) {}),
      ]);
    } finally {
      try {
        await _channel.disposeScanner();
      } finally {
        _disposal = null;
      }
    }
  }

  /// Shuts down this runtime once, awaiting all registered resource cleanup.
  Future<void> dispose() {
    if (_closing case final pending?) return pending;
    final done = Completer<void>();
    _closing = done.future;
    done.complete(_dispose());
    return done.future;
  }

  /// Releases all registered consumers and camera resources, reporting the first cleanup failure.
  Future<void> _dispose() async {
    _cancelIdleDisposal();
    final owners = {_session?.consumer, _pause?.owner}.nonNulls;
    _consumers.clear();
    _lastCapture = null;
    // These local broadcast streams have no asynchronous cancellation handlers.
    for (final subscription in _events) {
      unawaited(subscription.cancel());
    }

    AsyncError? failure;
    // Keep the first error while still attempting native disposal.
    void recordFailure(Object error, StackTrace stack) => failure ??= AsyncError(error, stack);
    try {
      for (final owner in owners) {
        await release(owner).catchError(recordFailure);
      }
      await _disposeResources().catchError(recordFailure);
    } finally {
      _resources.dispose();
    }
    if (failure case final first?) Error.throwWithStackTrace(first.error, first.stackTrace);
  }

  /// Reports idle camera cleanup failures through Flutter's handler.
  void _reportError(Object error, StackTrace stack) => FlutterError.reportError(
    FlutterErrorDetails(
      exception: error,
      stack: stack,
      library: 'mlkit_scanner',
      context: ErrorDescription('while releasing idle scanner resources'),
    ),
  );
}
