import 'dart:ui' as ui;

import 'package:flutter/rendering.dart';
import 'package:flutter/widgets.dart';

/// Retains a painted preview image while live rendering is paused or unavailable.
class FrozenPreview extends StatefulWidget {
  const FrozenPreview({
    super.key,
    required this.child,
    required this.paused,
    required this.ready,
    required this.onError,
    this.canRetainFrame,
    this.textureId,
  });

  /// Preview content to paint and retain.
  final Widget child;

  /// Whether to display a retained image instead of live content.
  final bool paused;

  /// Whether native pixels are ready for display and retention.
  final bool ready;

  /// Source texture identity, used when a replacement is ready in the same Flutter frame.
  final int? textureId;

  /// Called just before a copy to check whether this preview may still be saved.
  final bool Function()? canRetainFrame;

  /// Called with the error and stack trace if copying the preview fails.
  final void Function(Object, StackTrace) onError;

  @override
  State<FrozenPreview> createState() => FrozenPreviewState();
}

/// Owns the retained image and tracks completion of its rasterization.
class FrozenPreviewState extends State<FrozenPreview> {
  /// Key for the layer containing just the camera preview, without overlays.
  final _boundaryKey = GlobalKey();

  /// Snapshot of the last retained frame, independent of later texture updates.
  ui.Image? _image;

  /// Completion shared by requests for the same frame, including failure reporting.
  Future<void>? _ready;

  @override
  void didUpdateWidget(covariant FrozenPreview oldWidget) {
    super.didUpdateWidget(oldWidget);
    final resumed = oldWidget.paused || !oldWidget.ready || widget.textureId == null || widget.textureId != oldWidget.textureId;
    if (!widget.paused && widget.ready && resumed) {
      _image?.dispose();
      _image = null;
      _ready = null;
    } else if (widget.paused && oldWidget.ready) {
      retainFrame();
    }
  }

  /// Saves the last painted camera frame if available. Concurrent requests share the same copy.
  Future<void> retainFrame() {
    if (_ready case final ready?) return ready;
    if (!widget.ready || !(widget.canRetainFrame?.call() ?? true)) {
      return Future.value();
    }
    final boundary = _boundaryKey.currentContext?.findRenderObject() as _PreviewBoundary?;
    final capture = boundary?.capture(MediaQuery.devicePixelRatioOf(context));
    if (capture == null) return Future.value();
    late final Future<void> ready;
    ready = capture.then<void>(
      (image) {
        if (!mounted || !identical(_ready, ready)) {
          image.dispose();
          return;
        }
        setState(() => _image = image);
      },
      onError: (Object error, StackTrace stack) {
        if (mounted && identical(_ready, ready)) {
          widget.onError(error, stack);
        }
      },
    );
    return _ready = ready;
  }

  @override
  Widget build(BuildContext context) {
    if (widget.paused && widget.ready && _ready == null) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && widget.paused) retainFrame();
      });
    }
    if (_image == null && (!widget.ready || (widget.paused && !(widget.canRetainFrame?.call() ?? true)))) {
      return const SizedBox.expand(child: ColoredBox(color: Color(0xFF000000)));
    }
    return Stack(
      fit: StackFit.expand,
      children: [
        Offstage(offstage: _image != null, child: _PreviewBoundaryWidget(key: _boundaryKey, ready: widget.ready, child: widget.child)),
        if (_image case final image?) RawImage(image: image, fit: BoxFit.cover),
      ],
    );
  }

  @override
  void dispose() {
    _image?.dispose();
    super.dispose();
  }
}

/// Makes the last painted camera layer available independently of layout dirtiness.
class _PreviewBoundaryWidget extends SingleChildRenderObjectWidget {
  const _PreviewBoundaryWidget({super.key, required super.child, required this.ready});

  /// Whether the next paint contains a camera frame eligible for retention.
  final bool ready;

  @override
  RenderObject createRenderObject(BuildContext context) => _PreviewBoundary(ready);

  @override
  void updateRenderObject(BuildContext context, _PreviewBoundary renderObject) {
    renderObject.ready = ready;
  }
}

/// Provides snapshots of the last painted camera frame.
class _PreviewBoundary extends RenderRepaintBoundary {
  _PreviewBoundary(this._ready);

  /// Whether the child awaiting paint represents native camera output.
  bool _ready;

  /// Last painted camera dimensions, or null if the layer contains a placeholder.
  Size? _paintedSize;

  /// Marks whether the next paint contains camera pixels and requests a repaint when that changes.
  set ready(bool value) {
    if (_ready == value) return;
    _ready = value;
    markNeedsPaint();
  }

  @override
  void paint(PaintingContext context, Offset offset) {
    super.paint(context, offset);
    _paintedSize = _ready ? size : null;
  }

  /// Captures the last painted camera layer at the requested pixel ratio. Returns null when no camera frame is available.
  Future<ui.Image>? capture(double pixelRatio) {
    final paintedSize = _paintedSize;
    final paintedLayer = layer;
    if (paintedSize == null || paintedSize.isEmpty || paintedLayer == null) {
      return null;
    }
    return (paintedLayer as OffsetLayer).toImage(Offset.zero & paintedSize, pixelRatio: pixelRatio);
  }
}
