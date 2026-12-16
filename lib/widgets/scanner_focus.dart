import 'dart:math' as math;

import 'package:flutter/material.dart';

/// Current focus target and the most recent user request.
@immutable
class ScannerFocusDetails {
  const ScannerFocusDetails({required this.center, required this.locked, required this.requestId});

  /// Focus point in logical pixels relative to the preview's top-left corner.
  final Offset center;

  /// Whether the last gesture requested locked focus.
  /// This reflects the request and does not confirm the camera's focus state.
  final bool locked;

  /// Zero before the first gesture. Increments on every tap or long press,
  /// including repeated requests for the same mode. Resets when focus is unavailable.
  final int requestId;
}

/// Default focus pulse and lock indicator for a scanner preview.
class ScannerFocus extends StatefulWidget {
  const ScannerFocus(this.details, {super.key});

  /// Current focus target and gesture.
  final ScannerFocusDetails details;

  @override
  State<ScannerFocus> createState() => _ScannerFocusState();
}

class _ScannerFocusState extends State<ScannerFocus> with TickerProviderStateMixin {
  /// Transient focus feedback that fades away even while focus remains locked.
  late final _circleAnimation = AnimationController(vsync: this, duration: const Duration(seconds: 1));

  /// Animation progress for the lock icon's appearance and movement to the corner.
  late final _lockAnimation = AnimationController(vsync: this, duration: const Duration(milliseconds: 800));

  /// Fade-out progress for the lock icon when continuous autofocus resumes.
  late final _unlockAnimation = AnimationController(vsync: this, duration: const Duration(milliseconds: 200));

  /// Frame notifications shared by the focus circle and lock icon.
  late final Listenable _animations;

  /// Whether the user prefers static focus feedback.
  bool get _disableAnimations => MediaQuery.disableAnimationsOf(context);

  @override
  void initState() {
    super.initState();
    _animations = Listenable.merge([_circleAnimation, _lockAnimation, _unlockAnimation]);
    _settleFeedback();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_disableAnimations) _settleFeedback();
  }

  @override
  void didUpdateWidget(ScannerFocus oldWidget) {
    super.didUpdateWidget(oldWidget);
    final details = widget.details;
    if (details.requestId == oldWidget.details.requestId) return;
    if (_disableAnimations || details.requestId == 0) {
      _settleFeedback();
      return;
    }
    _circleAnimation.forward(from: 0);
    if (details.locked != oldWidget.details.locked) _animateLock(details.locked);
  }

  /// Stops transient feedback and displays the current lock state immediately.
  void _settleFeedback() {
    _circleAnimation.value = 1;
    _lockAnimation.value = widget.details.locked ? 1 : 0;
    _unlockAnimation.value = 0;
  }

  /// Animates a change in focus mode. Unlocking fades the icon at its current position.
  void _animateLock(bool locked) {
    if (locked) {
      _unlockAnimation.reset();
      _lockAnimation.forward(from: 0);
    } else {
      // Fade at the current position, including a tap during the flight.
      _lockAnimation.stop();
      _unlockAnimation.forward(from: 0);
    }
  }

  @override
  Widget build(BuildContext context) => CustomPaint(
    size: Size.infinite,
    painter: _FocusPainter(
      center: widget.details.center,
      circleAnimation: _circleAnimation,
      lockAnimation: _lockAnimation,
      unlockAnimation: _unlockAnimation,
      repaint: _animations,
    ),
  );

  @override
  void dispose() {
    _circleAnimation.dispose();
    _lockAnimation.dispose();
    _unlockAnimation.dispose();
    super.dispose();
  }
}

/// Cosine easing with symmetric acceleration and deceleration.
class _FocusCurve extends Curve {
  const _FocusCurve();

  @override
  double transformInternal(double t) => t == .5 ? .5 : (1 - math.cos(math.pi * t)) / 2;
}

/// Paints one frame of focus feedback without changing its animation state.
class _FocusPainter extends CustomPainter {
  _FocusPainter({
    required this.center,
    required this.circleAnimation,
    required this.lockAnimation,
    required this.unlockAnimation,
    required super.repaint,
  });

  /// Easing shared by the circle pulse and the lock.
  static const _curve = _FocusCurve();

  /// Fraction of the lock animation reserved for fading in before the icon moves.
  static const _fadeEnd = .375;

  /// Shared focus-circle radius in logical pixels.
  static const _radius = 35.0;

  /// Top and left inset of the settled lock icon, in logical pixels.
  static const _lockOffset = 19.2;

  /// Horizontal distance in logical pixels from the focus point to the lock's initial center.
  static const _lockDistance = 64.0;

  /// Lock outline in local icon coordinates, before placement in the preview.
  static final _lockPath =
      Path()
        ..fillType = PathFillType.evenOdd
        ..addRRect(RRect.fromRectAndRadius(const Rect.fromLTRB(3.6667, 8, 20.3334, 22), const Radius.circular(2)))
        ..addRect(const Rect.fromLTRB(5.75, 10, 18.25, 20))
        ..moveTo(6.7917, 8)
        ..lineTo(6.7917, 6)
        ..cubicTo(6.7917, 3.24, 9.125, 1, 12, 1)
        ..cubicTo(14.875, 1, 17.2084, 3.24, 17.2084, 6)
        ..lineTo(17.2084, 8)
        ..lineTo(15.125, 8)
        ..lineTo(15.125, 6)
        ..cubicTo(15.125, 4.34, 13.7292, 3, 12, 3)
        ..cubicTo(10.2709, 3, 8.875, 4.34, 8.875, 6)
        ..lineTo(8.875, 8)
        ..close()
        ..addOval(const Rect.fromLTRB(9.9167, 13, 14.0834, 17));

  /// Focus point anchoring the circle and initial lock.
  final Offset center;

  /// Timeline of the circle pulse.
  final Animation<double> circleAnimation;

  /// Timeline for the lock appearance and travel.
  final Animation<double> lockAnimation;

  /// Timeline for the fade when autofocus is restored.
  final Animation<double> unlockAnimation;

  @override
  void paint(Canvas canvas, Size size) {
    final circleProgress = circleAnimation.value;
    final pulse = circleProgress <= .5 ? circleProgress * 2 : (1 - circleProgress) * 2;
    final circleOpacity = _curve.transform(pulse);
    final lockProgress = lockAnimation.value;
    final lockOpacity = const Interval(0, _fadeEnd, curve: _curve).transform(lockProgress) * (1 - _curve.transform(unlockAnimation.value));
    if (circleOpacity == 0 && lockOpacity == 0) return;

    canvas.save();
    canvas.clipRect(Offset.zero & size);
    if (circleOpacity > 0) {
      canvas.drawCircle(
        center,
        _radius,
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = 1.5
          ..color = Colors.white.withAlpha((255 * circleOpacity).round()),
      );
    }
    if (lockOpacity > 0) {
      final lockTravel = const Interval(_fadeEnd, 1, curve: _curve).transform(lockProgress);
      final origin = Offset.lerp(center.translate(-_lockDistance - 12, -12), const Offset(_lockOffset, _lockOffset), lockTravel)!;
      canvas.translate(origin.dx, origin.dy);
      canvas.drawPath(_lockPath, Paint()..color = Colors.white.withAlpha((255 * lockOpacity).round()));
    }
    canvas.restore();
  }

  @override
  bool shouldRepaint(_FocusPainter old) =>
      old.center != center ||
      old.circleAnimation != circleAnimation ||
      old.lockAnimation != lockAnimation ||
      old.unlockAnimation != unlockAnimation;
}
