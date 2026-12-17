import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart';
import 'package:mlkit_scanner/exceptions/scanner_exception.dart';
import 'package:mlkit_scanner/models/barcode.dart';
import 'package:mlkit_scanner/models/barcode_format.dart';
import 'package:mlkit_scanner/models/camera.dart';
import 'package:mlkit_scanner/models/camera_resolution.dart';
import 'package:mlkit_scanner/models/camera_setting_failure.dart';
import 'package:mlkit_scanner/models/crop_rect.dart';
import 'package:mlkit_scanner/platform/scanner_configuration.dart';
import 'package:mlkit_scanner/src/platform/scanner_controller.dart';
import 'package:mlkit_scanner/src/widgets/frozen_preview.dart';
import 'package:mlkit_scanner/widgets/camera_preview.dart';
import 'package:mlkit_scanner/widgets/scanner_focus.dart';
import 'package:mlkit_scanner/widgets/scanner_mask.dart';
import 'package:mlkit_scanner/widgets/scanner_overlay.dart';
import 'package:mlkit_scanner/widgets/scanner_visor.dart';

/// Displays a native camera preview and recognizes barcodes.
///
/// Multiple scanners can stay mounted on the same route. They share one camera
/// session per Flutter engine. The scanner with the last accepted capture request
/// controls the camera and receives scan results. The previous owner keeps its
/// last preview frame when available.
///
/// For tabs that stay mounted, enable [TickerMode] only on the selected tab.
/// Its scanner requests capture automatically when the tab becomes active.
class BarcodeScanner extends StatefulWidget {
  const BarcodeScanner({
    required this.onScan,
    this.selectBarcode = _firstBarcode,
    this.zoomRatio = 1.0,
    this.flashEnabled = false,
    this.cropRect,
    this.maskBuilder = ScannerMask.new,
    this.visorBuilder = ScannerVisor.new,
    this.focusBuilder = ScannerFocus.new,
    required this.camera,
    this.allowLensSwitching = true,
    this.fps = 30,
    this.resolution = CameraResolution.hd,
    this.previewEnabled = true,
    this.cameraPaused = false,
    this.scanning = false,
    this.barcodeFormats = const <BarcodeFormat>{},
    this.scanDelay = 0,
    this.onError,
    this.onSettingsStart,
    this.onSettingsResult,
    super.key,
  });

  /// Called once with the barcode selected from a frame.
  final ValueChanged<Barcode> onScan;

  /// Chooses a barcode for [onScan] from one frame. Defaults to the first result.
  ///
  /// The list is nonempty, read-only and filtered by [barcodeFormats].
  final Barcode Function(List<Barcode> barcodes) selectBarcode;

  /// Called when initial capture or a batch of settings changes begins.
  ///
  /// Overlapping updates share one start and one [onSettingsResult].
  /// Both callbacks run outside build and can safely call [State.setState].
  final VoidCallback? onSettingsStart;

  /// Called once per batch with an immutable list of rejected or adjusted settings.
  ///
  /// An empty list means success. Each failure describes the latest request for
  /// its field. Restoring accepted values alone does not start another batch.
  /// [SettingsInterrupted] ends a batch that could not be confirmed.
  /// This callback can be used independently of [onSettingsStart].
  final ValueChanged<List<CameraSettingFailure<Object?>>>? onSettingsResult;

  /// Receives critical scanner failures, including failed camera startup or session loss.
  ///
  /// Native failures use the specific [ScannerException] subtype. The
  /// callback may rebuild or replace this scanner. Change [key] to retry after an error.
  /// Without a callback, Flutter reports the error.
  /// Errors from superseded captures and disposed widgets are not delivered.
  final ValueChanged<Object>? onError;

  /// Positive absolute zoom ratio, applied initially and whenever it changes.
  final double zoomRatio;

  /// Desired torch state, applied whenever this scanner owns the capture.
  ///
  /// If [Camera.hasTorch] is false, enabling the torch reports a
  /// [FlashUnsupported] through [onSettingsResult] and scanning continues.
  final bool flashEnabled;

  /// Fractional insets for recognition and focus. Null restores the full preview.
  final CropRect? cropRect;

  /// Builds the full-preview layer behind the visor and focus indicators.
  ///
  /// The argument is the visible recognition area in logical pixels relative
  /// to the preview's top-left corner, or [Rect.zero] when outside the preview.
  /// Return `const SizedBox.shrink()` to hide the mask without changing [cropRect].
  final Widget Function(Rect area) maskBuilder;

  /// Builds a visual guide inside the visible recognition area.
  ///
  /// The builder receives the active scanning state. Its widget fills the area
  /// and ignores pointer events so focus gestures work. Wrap it in [ClipRect]
  /// to also clip painting that extends beyond the layout bounds.
  final Widget Function(bool scanning) visorBuilder;

  /// Builds visual feedback for focus gestures over the full preview.
  ///
  /// The widget stays mounted while focus gestures are available and ignores
  /// pointer events. It controls its own appearance, timing and animations.
  /// [ScannerFocusDetails.requestId] changes even for repeated gestures.
  final Widget Function(ScannerFocusDetails details) focusBuilder;

  /// Camera or lens group for this capture.
  final Camera camera;

  /// Allows a logical camera to switch lenses. Disable to pin its main lens.
  /// Individual lenses remain fixed regardless of this setting.
  final bool allowLensSwitching;

  /// Target camera frames per second. Must be positive and defaults to 30.
  /// The camera uses the closest supported rate or range.
  final int fps;

  /// Target frame size for recognition and preview.
  final CameraResolution resolution;

  /// Whether to deliver the native preview to Flutter.
  /// Disabling preview discards the last frame. The background stays black until a fresh frame arrives.
  /// With preview and [scanning] both disabled, the camera stops until either is enabled.
  /// The scanner retains its resources while it owns the capture.
  final bool previewEnabled;

  /// Whether to freeze the last visible frame and stop camera streaming and recognition.
  /// The scanner retains its resources until capture release and applies the latest settings on resume.
  /// A scanner created while paused waits for resume before requesting the camera.
  final bool cameraPaused;

  /// Whether to recognize barcodes while this route is current. A modal route suspends recognition without hiding the preview.
  final bool scanning;

  /// Formats to recognize for this widget. An empty set enables all supported formats.
  /// [BarcodeFormat.unknown] is only valid in results.
  final Set<BarcodeFormat> barcodeFormats;

  /// Minimum time in milliseconds between successful recognitions, from 0 to 2147483647.
  final int scanDelay;

  /// Camera and recognition settings requested by this widget.
  ScannerConfiguration get _configuration => ScannerConfiguration(
    zoomRatio: zoomRatio,
    torchEnabled: flashEnabled,
    cropRect: cropRect,
    camera: allowLensSwitching ? camera : camera.mainLens,
    fps: fps,
    resolution: resolution,
    previewEnabled: previewEnabled,
    cameraPaused: cameraPaused,
    scanEnabled: scanning,
    barcodeFormats: Set.unmodifiable(barcodeFormats),
    scanDelay: scanDelay,
  );

  /// Preserves ML Kit result order when no custom selector is supplied.
  static Barcode _firstBarcode(List<Barcode> barcodes) => barcodes.first;

  @override
  State<BarcodeScanner> createState() => _BarcodeScannerState();
}

/// Coordinates scanner configuration, visibility, preview and focus gestures.
class _BarcodeScannerState extends State<BarcodeScanner> with WidgetsBindingObserver {
  /// Controller for this widget's current camera session and recognition callbacks.
  late final BarcodeScannerController _controller;

  /// Key for saving this session's last painted preview before a camera handoff.
  var _previewKey = GlobalKey<FrozenPreviewState>();

  /// Texture that belonged to the previous owner when this capture started.
  int? _previousTextureId;

  /// Whether the app lifecycle and ticker mode allow this scanner to keep the camera active.
  bool _active = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _controller = BarcodeScannerController(
      configuration: widget._configuration,
      onScan: _handleScan,
      onError: _report,
      onSettingsStart: () => widget.onSettingsStart?.call(),
      onSettingsResult: (failures) => widget.onSettingsResult?.call(failures),
      retainPreview: _retainPreview,
    );
    _controller.captureState.addListener(_onCaptureStateChanged);
    _controller.initialize();
  }

  /// Uses the latest selection policy without restarting the current subscription.
  void _handleScan(List<Barcode> barcodes) {
    try {
      widget.onScan(widget.selectBarcode(barcodes));
    } catch (error, stack) {
      FlutterError.reportError(FlutterErrorDetails(exception: error, stack: stack, library: 'mlkit_scanner'));
    }
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _syncVisibility();
  }

  @override
  void didUpdateWidget(covariant BarcodeScanner oldWidget) {
    super.didUpdateWidget(oldWidget);
    // The tab selection can change in the same build, before didChangeDependencies runs.
    if (_controller.applyConfiguration(widget._configuration)) _syncVisibility(configurationChanged: true);
  }

  /// Refreshes preview and focus feedback after an ownership change.
  void _onCaptureStateChanged() {
    // A returning route must not inherit its old snapshot or a pending frame copy.
    if (_controller.captureState.value == ScannerCaptureState.starting) {
      _previewKey = GlobalKey<FrozenPreviewState>();
      _previousTextureId = _controller.preview?.value?.textureId;
    } else {
      _previousTextureId = null;
    }
    // A different scanner can take ownership while its route is being built.
    // Update this route's feedback after that build, without delaying capture.
    if (WidgetsBinding.instance.schedulerPhase == SchedulerPhase.persistentCallbacks) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) setState(() {});
      });
    } else if (mounted) {
      setState(() {});
    }
  }

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, constraints) {
      final preview = _controller.preview;
      if (preview == null) return const ColoredBox(color: Colors.black);

      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _controller.updateGeometry(constraints.biggest);
      });

      return PopScope<Object?>(
        onPopInvokedWithResult: (didPop, _) {
          if (!didPop) return;
          // The outgoing route keeps its preview mounted during the exit transition.
          _controller.setForeground(false);
        },
        child: Stack(
          fit: StackFit.expand,
          children: [
            if (!widget.previewEnabled)
              const ColoredBox(color: Colors.black)
            else
              ValueListenableBuilder(
                valueListenable: preview,
                builder:
                    (context, preview, _) => CameraPreview(
                      description: preview?.textureId == _previousTextureId ? null : preview,
                      frameKey: _previewKey,
                      canRetainFrame: () => _controller.isCurrent,
                      paused: _controller.previewPaused,
                    ),
              ),
            ValueListenableBuilder(
              valueListenable: _controller.activeCamera,
              builder:
                  (context, camera, _) => ScannerOverlay(
                    key: ValueKey(camera),
                    crop: _controller.cropRect,
                    maskBuilder: widget.maskBuilder,
                    visorBuilder: widget.visorBuilder,
                    focusBuilder: widget.focusBuilder,
                    scanning: _active && _controller.isScanning,
                    onFocus: _active && _controller.canFocus ? _focus : null,
                  ),
            ),
          ],
        ),
      );
    },
  );

  /// Saves this widget's painted pixels before another capture changes the stream.
  Future<void> _retainPreview() async => _previewKey.currentState?.retainFrame();

  /// Requests locked or continuous focus at the crop center for the current owner.
  void _focus(bool locked) {
    if (_active) unawaited(_controller.focus(locked: locked));
  }

  /// Delivers the error to the current widget callback or Flutter's error reporter.
  void _report(Object error, StackTrace stack) {
    if (!mounted) return;
    if (widget.onError case final callback?) {
      callback(error);
    } else {
      FlutterError.reportError(FlutterErrorDetails(exception: error, stack: stack, library: 'mlkit_scanner'));
    }
  }

  @override
  void deactivate() {
    _active = false;
    super.deactivate();
  }

  @override
  void activate() {
    super.activate();
    _syncVisibility();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    _syncVisibility(deferRelease: false);
    setState(() {});
  }

  /// Adapts camera ownership and recognition to route visibility and app lifecycle.
  /// A popup suspends recognition while preserving the visible preview. Backgrounding stops the camera.
  void _syncVisibility({bool deferRelease = true, bool configurationChanged = false}) {
    final lifecycle = WidgetsBinding.instance.lifecycleState;
    final route = ModalRoute.of(context);
    final routeCurrent = route?.isCurrent ?? true;
    // Flutter 3.29 predates TickerMode.valuesOf.
    // ignore: deprecated_member_use
    final tickersEnabled = TickerMode.of(context);
    final active =
        tickersEnabled && !const {AppLifecycleState.paused, AppLifecycleState.hidden, AppLifecycleState.detached}.contains(lifecycle);
    final routeChanged = _controller.setForeground(routeCurrent);
    if (_active == active && !routeChanged && !configurationChanged) return;
    _active = active;
    if (active) {
      if (!_controller.isCurrent) unawaited(_controller.capture());
    } else if (deferRelease) {
      WidgetsBinding.instance.addPostFrameCallback((_) => _releaseIfHidden());
    } else if (_controller.isCurrent) {
      // A background app may render no further frame to run a deferred release.
      unawaited(_controller.suspend());
    }
  }

  /// Releases the camera if this scanner is still hidden at the end of the frame.
  void _releaseIfHidden() {
    if (!mounted || _active || !_controller.isCurrent) return;
    unawaited(_controller.release());
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _controller.captureState.removeListener(_onCaptureStateChanged);
    _controller.dispose();
    super.dispose();
  }
}
