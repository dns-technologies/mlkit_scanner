import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:mlkit_scanner/platform/ml_kit_channel.dart';
import 'package:mlkit_scanner/platform/scanner_consumer.dart';
import 'package:mlkit_scanner/platform/scanner_preview.dart';

/// Owns the shared preview across captures and native texture lifetimes.
class ScannerResources {
  ScannerResources(this._channel);

  /// Transport shared by successive native preview subscriptions.
  final MlKitChannel _channel;

  /// Stable source of texture metadata across camera handoffs and restarts.
  final _preview = ValueNotifier<ScannerPreviewDescription?>(null);

  /// Current output subscription, including one still waiting for its initial snapshot.
  _PreviewSubscription? _subscription;

  /// Completion of all frame copies that still need access to the current texture.
  Future<void>? _retention;

  /// Read-only metadata for the current texture, or null while no output is available.
  ValueListenable<ScannerPreviewDescription?> get preview => _preview;

  /// Whether this runtime owns camera resources, including an analysis-only capture.
  bool get allocated => _allocated;
  bool _allocated = false;

  /// Whether a preview subscription is starting or active.
  bool get previewEnabled => _subscription != null;

  /// Opens the shared preview. Concurrent callers share the result and may retry after failure.
  Future<void> open({required bool previewEnabled}) async {
    _allocated = true;
    if (!previewEnabled) {
      final current = _subscription;
      _subscription = null;
      _preview.value = null;
      await current?.close();
      return;
    }
    final current = _subscription ??= _PreviewSubscription(_channel, _preview);
    try {
      await current.opened;
    } catch (_) {
      if (identical(_subscription, current)) _subscription = null;
      await current.close();
      rethrow;
    }
  }

  /// Saves the outgoing preview and waits for all outstanding frame copies before the texture can be reused.
  Future<void> retain(ScannerConsumer? consumer) async {
    final copyFrame = consumer?.retainPreview;
    if (consumer == null || consumer.isDisposed || copyFrame == null) {
      await _retention;
      return;
    }

    // A copy callback can request another capture synchronously.
    final copy = Completer<void>();
    final previous = _retention;
    final pending = previous == null ? copy.future : Future.wait<void>([previous, copy.future]);
    _retention = pending;
    copy.complete(
      Future<void>.sync(copyFrame).catchError((Object error, StackTrace stack) {
        FlutterError.reportError(FlutterErrorDetails(exception: error, stack: stack, library: 'mlkit_scanner'));
      }),
    );
    try {
      await pending;
    } finally {
      if (identical(_retention, pending)) _retention = null;
    }
  }

  /// Withdraws metadata immediately and waits for outgoing frame copies.
  Future<void> close() async {
    _allocated = false;
    final current = _subscription;
    _subscription = null;
    final closing = current?.close();
    final pending = _retention;
    _preview.value = null;
    await Future.wait<void>([if (closing != null) closing, if (pending != null) pending]);
  }

  /// Releases the notifier after the final shutdown.
  void dispose() => _preview.dispose();
}

/// Owns the initial snapshot and updates for a single native output.
class _PreviewSubscription {
  _PreviewSubscription(this._channel, this._preview);

  /// Transport for the initial snapshot, metadata events and endpoint cancellation.
  final MlKitChannel _channel;

  /// Shared destination for metadata belonging to this subscription.
  final ValueNotifier<ScannerPreviewDescription?> _preview;

  /// Subscription ID shared by the initial snapshot and subsequent preview events.
  final _id = MlKitChannel.newId();

  /// Starts the preview request on first access and shares its completion for this subscription.
  late final Future<void> opened = _subscribe();

  /// Listener for native preview updates, or null once the subscription is closed.
  StreamSubscription<PreviewEvent>? _events;

  /// Starts preview delivery. An update received during startup takes precedence over the initial snapshot.
  Future<void> _subscribe() async {
    var receivedUpdate = false;
    _events = _channel.previewEvents.listen((event) {
      if (event.subscriptionId != _id) return;
      receivedUpdate = true;
      _preview.value = event.description;
    });
    final snapshot = await _channel.subscribePreview(subscriptionId: _id);
    if (_events != null && !receivedUpdate) _preview.value = snapshot.description;
  }

  /// Closes the preview subscription and prevents further event delivery.
  Future<void> close() async {
    final events = _events;
    if (events == null) return;
    _events = null;
    // The local broadcast stream detaches synchronously. Only native unsubscription owns cleanup.
    unawaited(events.cancel());
    await _channel.unsubscribePreview(_id);
  }
}
