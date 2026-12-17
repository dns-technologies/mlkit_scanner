import 'package:flutter/material.dart';
import 'package:mlkit_scanner/models/crop_rect.dart';
import 'package:mlkit_scanner/widgets/scanner_focus.dart';
import 'package:mlkit_scanner/widgets/scanner_mask.dart';
import 'package:mlkit_scanner/widgets/scanner_visor.dart';

/// Recognition-area overlay with focus gestures and customizable feedback.
class ScannerOverlay extends StatefulWidget {
  const ScannerOverlay({
    super.key,
    required this.crop,
    required this.scanning,
    this.maskBuilder = ScannerMask.new,
    this.visorBuilder = ScannerVisor.new,
    this.focusBuilder = ScannerFocus.new,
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

  /// Gestures and feedback are enabled together for cameras with point focus.
  bool get focusEnabled => onFocus != null;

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
    final onFocus = widget.onFocus;
    if (onFocus == null) return;
    setState(() {
      _requestId++;
      _focusLocked = locked;
    });
    onFocus(locked);
  }

  @override
  Widget build(BuildContext context) => GestureDetector(
    behavior: HitTestBehavior.opaque,
    onTap: widget.focusEnabled ? () => _focus(false) : null,
    onLongPress: widget.focusEnabled ? () => _focus(true) : null,
    child: LayoutBuilder(builder: _buildOverlay),
  );

  /// Uses the same visible rectangle for the opening in the mask and the visor's layout.
  Widget _buildOverlay(BuildContext context, BoxConstraints constraints) {
    final size = constraints.biggest;
    final crop = widget.crop;
    final bounds = Rect.fromLTRB(
      size.width * crop.left,
      size.height * crop.top,
      size.width - size.width * crop.right,
      size.height - size.height * crop.bottom,
    );
    final area = bounds.intersect(Offset.zero & size);
    return IgnorePointer(
      child: Stack(
        fit: StackFit.expand,
        children: [
          widget.maskBuilder(area.isEmpty ? Rect.zero : area),
          if (!area.isEmpty) Positioned.fromRect(rect: area, child: widget.visorBuilder(widget.scanning)),
          if (widget.focusEnabled)
            widget.focusBuilder(ScannerFocusDetails(center: bounds.center, locked: _focusLocked, requestId: _requestId)),
        ],
      ),
    );
  }
}
