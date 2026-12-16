import 'package:flutter/material.dart';
import '../models/crop_rect.dart';
import 'scanner_focus.dart';
import 'scanner_mask.dart';
import 'scanner_visor.dart';

/// Recognition-area overlay with focus gestures and customizable feedback.
class ScannerOverlay extends StatefulWidget {
  const ScannerOverlay({
    super.key,
    required this.crop,
    required this.scanning,
    this.maskBuilder = ScannerMask.new,
    this.visorBuilder = ScannerVisor.new,
    this.focusBuilder = ScannerFocus.new,
    required this.focusEnabled,
    this.onFocus,
  });

  /// Recognition area whose center also anchors focus feedback.
  final CropRect crop;

  /// Whether the visor should indicate active recognition.
  final bool scanning;

  /// Full-preview decoration behind the recognition guide.
  final Widget Function(Rect area) maskBuilder;

  /// Decoration sized to the visible recognition area.
  final Widget Function(bool scanning) visorBuilder;

  /// Focus indicators covering the entire preview.
  final Widget Function(ScannerFocusDetails details) focusBuilder;

  /// Whether the active camera can display feedback for a focus request.
  final bool focusEnabled;

  /// Requests continuous focus on tap or locked focus on long press. Null disables gestures.
  final ValueChanged<bool>? onFocus;

  @override
  State<ScannerOverlay> createState() => _ScannerOverlayState();
}

/// Tracks focus requests independently of how the current builder displays them.
class _ScannerOverlayState extends State<ScannerOverlay> {
  /// Sequence number of the latest supported gesture.
  int _requestId = 0;

  /// Whether the latest gesture requested a focus lock.
  bool _focusLocked = false;

  @override
  void didUpdateWidget(ScannerOverlay oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!widget.focusEnabled) {
      _requestId = 0;
      _focusLocked = false;
    }
  }

  /// Updates the focus indicator and requests the corresponding mode.
  void _focus(bool locked) {
    if (widget.focusEnabled) {
      setState(() {
        _requestId++;
        _focusLocked = locked;
      });
    }
    widget.onFocus?.call(locked);
  }

  @override
  Widget build(BuildContext context) => GestureDetector(
    behavior: HitTestBehavior.opaque,
    onTap: widget.onFocus == null ? null : () => _focus(false),
    onLongPress: widget.onFocus == null ? null : () => _focus(true),
    child: LayoutBuilder(builder: _buildOverlay),
  );

  /// Uses the same visible rectangle for the opening in the mask and the visor's layout.
  Widget _buildOverlay(BuildContext context, BoxConstraints constraints) {
    final size = constraints.biggest;
    final crop = widget.crop;
    final center = Offset(size.width * (1 + crop.offsetX) / 2, size.height * (1 + crop.offsetY) / 2);
    final area = Rect.fromCenter(
      center: center,
      width: size.width * crop.scaleWidth,
      height: size.height * crop.scaleHeight,
    ).intersect(Offset.zero & size);
    return IgnorePointer(
      child: Stack(
        fit: StackFit.expand,
        children: [
          widget.maskBuilder(area.isEmpty ? Rect.zero : area),
          if (!area.isEmpty) Positioned.fromRect(rect: area, child: widget.visorBuilder(widget.scanning)),
          if (widget.focusEnabled) widget.focusBuilder(ScannerFocusDetails(center: center, locked: _focusLocked, requestId: _requestId)),
        ],
      ),
    );
  }
}
