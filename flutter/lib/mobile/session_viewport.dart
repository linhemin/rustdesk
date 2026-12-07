import 'dart:async';
import 'dart:math' as math;
import 'dart:ui';

double? mobileHeightFitScale(Size viewport, Size frame) {
  if (viewport.isEmpty ||
      frame.isEmpty ||
      !viewport.isFinite ||
      !frame.isFinite) {
    return null;
  }
  return viewport.height / frame.height;
}

Size sessionVisibleViewport(Rect canvas, Rect? bottomPanel) {
  if (bottomPanel == null || !bottomPanel.overlaps(canvas)) return canvas.size;
  return Size(canvas.width, math.max(0, bottomPanel.top - canvas.top));
}

Offset clampSessionCanvas(Offset offset, Size image, Size viewport) {
  double axis(double value, double extent, double span) {
    if (extent.isFinite && span.isFinite && extent > 0 && span > 0) {
      final margin = span - extent;
      if (margin >= 0) return margin / 2;
      return value.clamp(margin, 0).toDouble();
    }
    return value;
  }

  return Offset(
    axis(offset.dx, image.width, viewport.width),
    axis(offset.dy, image.height, viewport.height),
  );
}

Offset revealSessionInput(
  Offset offset,
  Offset inputInImage,
  Size image,
  Size viewport,
) {
  final current = clampSessionCanvas(offset, image, viewport);
  final inputOnScreen = current + inputInImage;
  final margin = math.min(24.0, viewport.height / 5);
  final dx = inputOnScreen.dx < 0 || inputOnScreen.dx >= viewport.width
      ? viewport.width / 2 - inputOnScreen.dx
      : 0.0;
  final dy =
      inputOnScreen.dy < 0 || inputOnScreen.dy >= viewport.height - margin
          ? viewport.height / 2 - inputOnScreen.dy
          : 0.0;
  return clampSessionCanvas(current + Offset(dx, dy), image, viewport);
}

/// The remote frame can extend into the margin needed to bring its last pixel
/// under the tip, which sits above and to the left of the touch contact.
Offset panNativePointerCanvas(
    Offset origin, Size image, Rect viewport, Offset tip, Offset delta) {
  if (image.isEmpty || viewport.isEmpty || !image.isFinite) return origin;

  double axis(double current, double extent, double start, double end,
      double point, double movement) {
    final cursor = point.clamp(start, math.max(start, end - 1)).toDouble();
    if (movement < 0) {
      final limit = math.min(end - extent, cursor - extent + 1);
      return math.max(current + movement, math.min(current, limit));
    }
    if (movement > 0) {
      final limit = math.max(start, cursor);
      return math.min(current + movement, math.max(current, limit));
    }
    return current;
  }

  return Offset(
    axis(origin.dx, image.width, viewport.left, viewport.right, tip.dx,
        delta.dx),
    axis(origin.dy, image.height, viewport.top, viewport.bottom, tip.dy,
        delta.dy),
  );
}

Offset? clampNativePointer(Offset tip, Rect video, Rect viewport) {
  final visible = video.intersect(viewport);
  if (visible.isEmpty) return null;
  return Offset(
    tip.dx
        .clamp(visible.left, math.max(visible.left, visible.right - 1))
        .toDouble(),
    tip.dy
        .clamp(visible.top, math.max(visible.top, visible.bottom - 1))
        .toDouble(),
  );
}

double nativeKeyboardLift(double fullHeight, double visibleHeight) =>
    (visibleHeight - fullHeight).clamp(-fullHeight, 0.0).toDouble();

class PointerPanStep {
  const PointerPanStep({
    required this.cursorDelta,
    required this.canvasPanScreen,
  });

  final Offset cursorDelta;
  final Offset canvasPanScreen;
}

/// Computes smooth pointer movement and edge-follow canvas panning.
///
/// The viewport stays completely still while the pointer moves inside the
/// central free zone. Panning only engages when the pointer moves outward into
/// an edge margin where additional remote content exists and panning is
/// unlocked. Any residual cursor movement past the canvas boundary continues
/// smoothly to the outermost display pixel.
PointerPanStep computePointerPanStep({
  required Offset cursor,
  required Offset remoteDelta,
  required Rect visible,
  required Rect display,
  required double scale,
  required bool allowCanvasPan,
}) {
  if (!scale.isFinite || scale <= 0 || display.isEmpty || visible.isEmpty) {
    return const PointerPanStep(
      cursorDelta: Offset.zero,
      canvasPanScreen: Offset.zero,
    );
  }

  (double, double) solveAxis({
    required double pos,
    required double delta,
    required double visMin,
    required double visMax,
    required double dispMin,
    required double dispMax,
  }) {
    if (!delta.isFinite || delta == 0) return (0.0, 0.0);

    if (!allowCanvasPan) {
      final minAllowed = math.max(dispMin, visMin);
      final maxAllowed = math.min(dispMax, visMax);
      if (minAllowed > maxAllowed) {
        final next = (pos + delta).clamp(dispMin, dispMax).toDouble();
        return (next - pos, 0.0);
      }
      final next = (pos + delta).clamp(minAllowed, maxAllowed).toDouble();
      return (next - pos, 0.0);
    }

    final next = (pos + delta).clamp(dispMin, dispMax).toDouble();
    final actualDelta = next - pos;
    if (actualDelta == 0) return (0.0, 0.0);

    final screenSpan = (visMax - visMin) * scale;
    final screenMargin =
        math.min(screenSpan * 0.25, (screenSpan * 0.14).clamp(24.0, 56.0));
    final edgeMargin = screenMargin / scale;

    double canvasPanScreen = 0.0;
    if (actualDelta > 0) {
      final remainingHidden = math.max(0.0, dispMax - visMax);
      if (remainingHidden > 0.5) {
        final trigger = visMax - edgeMargin;
        if (next > trigger) {
          final overshoot = next - math.max(pos, trigger);
          if (overshoot > 0) {
            final panRemote = math.min(overshoot, remainingHidden);
            canvasPanScreen = -panRemote * scale;
          }
        }
      }
    } else {
      final remainingHidden = math.max(0.0, visMin - dispMin);
      if (remainingHidden > 0.5) {
        final trigger = visMin + edgeMargin;
        if (next < trigger) {
          final overshoot = math.min(pos, trigger) - next;
          if (overshoot > 0) {
            final panRemote = math.min(overshoot, remainingHidden);
            canvasPanScreen = panRemote * scale;
          }
        }
      }
    }
    return (actualDelta, canvasPanScreen);
  }

  final (dx, panX) = solveAxis(
    pos: cursor.dx,
    delta: remoteDelta.dx,
    visMin: visible.left,
    visMax: visible.right,
    dispMin: display.left,
    dispMax: display.right,
  );
  final (dy, panY) = solveAxis(
    pos: cursor.dy,
    delta: remoteDelta.dy,
    visMin: visible.top,
    visMax: visible.bottom,
    dispMin: display.top,
    dispMax: display.bottom,
  );
  return PointerPanStep(
    cursorDelta: Offset(dx, dy),
    canvasPanScreen: Offset(panX, panY),
  );
}

/// Computes proportional canvas edge-panning velocity (in logical px/s) when
/// pushing the virtual mouse past its clamped viewport bounds.
Offset computeAwesunEdgePanVelocity({
  required Offset requestedCenter,
  required Offset minCenter,
  required Offset maxCenter,
  double deadzone = 4.0,
  double rampDistance = 76.0,
  double minSpeed = 60.0,
  double maxSpeed = 520.0,
}) {
  double axis(double requested, double lower, double upper) {
    final double push;
    final double sign;
    if (requested < lower) {
      push = lower - requested;
      sign = 1.0;
    } else if (requested > upper) {
      push = requested - upper;
      sign = -1.0;
    } else {
      return 0.0;
    }
    if (push <= deadzone) return 0.0;
    final t = ((push - deadzone) / rampDistance).clamp(0.0, 1.0).toDouble();
    final speed = minSpeed + (maxSpeed - minSpeed) * t * t;
    return sign * speed;
  }

  return Offset(
    axis(requestedCenter.dx, minCenter.dx, maxCenter.dx),
    axis(requestedCenter.dy, minCenter.dy, maxCenter.dy),
  );
}

/// Velocity-based pointer acceleration curve for mobile trackpad-style cursor
/// movement.
///
/// Slow finger movements use reduced gain for sub-pixel aiming precision,
/// medium speeds track naturally (~1x), and fast swipes accelerate smoothly so
/// a single thumb flick can cross a large remote display.
double computeMobilePointerGain(double logicalSpeedPxPerSec) {
  if (!logicalSpeedPxPerSec.isFinite || logicalSpeedPxPerSec <= 0) {
    return 0.55;
  }
  const slowCutoff = 55.0;
  const mediumCutoff = 260.0;
  const fastCutoff = 920.0;
  const minGain = 0.55;
  const midLowGain = 0.95;
  const midHighGain = 1.35;
  const maxGain = 2.40;

  if (logicalSpeedPxPerSec <= slowCutoff) {
    final t = logicalSpeedPxPerSec / slowCutoff;
    // Smoothstep for gentle precision entry.
    final s = t * t * (3.0 - 2.0 * t);
    return minGain + (midLowGain - minGain) * s;
  }
  if (logicalSpeedPxPerSec <= mediumCutoff) {
    final t = (logicalSpeedPxPerSec - slowCutoff) / (mediumCutoff - slowCutoff);
    return midLowGain + (midHighGain - midLowGain) * t;
  }
  final t = ((logicalSpeedPxPerSec - mediumCutoff) /
          (fastCutoff - mediumCutoff))
      .clamp(0.0, 1.0)
      .toDouble();
  return midHighGain + (maxGain - midHighGain) * t;
}

/// Stateful velocity tracker that maps mobile logical touch deltas to smooth
/// remote cursor deltas with velocity-based acceleration.
class MobilePointerMotion {
  static const Duration _strokeGap = Duration(milliseconds: 120);
  static const double _speedAlpha = 0.45;

  Duration? _lastTimestamp;
  double _smoothedSpeed = 0.0;

  void reset() {
    _lastTimestamp = null;
    _smoothedSpeed = 0.0;
  }

  /// Transforms a logical screen-space [screenDelta] into a remote-display
  /// pixel delta using [scale] and the touch [timestamp].
  Offset mapDelta(
    Offset screenDelta, {
    required double scale,
    Duration? timestamp,
  }) {
    if (!scale.isFinite || scale <= 0 || screenDelta == Offset.zero) {
      return Offset.zero;
    }
    double gain = 1.0;
    if (timestamp != null) {
      final prev = _lastTimestamp;
      _lastTimestamp = timestamp;
      if (prev != null) {
        final dtUs = (timestamp - prev).inMicroseconds;
        if (dtUs > 0 && dtUs <= _strokeGap.inMicroseconds) {
          final dtSec = dtUs / Duration.microsecondsPerSecond;
          final instantSpeed = screenDelta.distance / dtSec;
          _smoothedSpeed = _smoothedSpeed == 0.0
              ? instantSpeed
              : _smoothedSpeed + (instantSpeed - _smoothedSpeed) * _speedAlpha;
          gain = computeMobilePointerGain(_smoothedSpeed);
        } else if (dtUs > _strokeGap.inMicroseconds) {
          _smoothedSpeed = 0.0;
          gain = computeMobilePointerGain(0.0);
        }
      } else {
        _smoothedSpeed = 0.0;
        gain = computeMobilePointerGain(0.0);
      }
    }
    final factor = gain / scale;
    return Offset(screenDelta.dx * factor, screenDelta.dy * factor);
  }
}

/// Coalesces in-flight async cursor moves so high-frequency touch input
/// (60-120Hz) never queues stale intermediate coordinates over FFI/network,
/// while deduplicating identical rounded remote pixels and flushing cleanly
/// before clicks or button state changes.
class PointerMoveCoalescer {
  PointerMoveCoalescer(this._dispatch);

  final Future<void> Function(int x, int y) _dispatch;

  bool _inFlight = false;
  bool _pendingForce = false;
  int? _pendingX;
  int? _pendingY;
  int? _lastSentX;
  int? _lastSentY;
  final List<_CoalescedBarrier> _barriers = <_CoalescedBarrier>[];
  Future<void>? _activeFuture;

  void invalidateLastSent() {
    _lastSentX = null;
    _lastSentY = null;
  }

  void reset() {
    _pendingForce = false;
    _pendingX = null;
    _pendingY = null;
    invalidateLastSent();
  }

  Future<void> send(double x, double y, {bool force = false}) {
    final rx = x.round();
    final ry = y.round();
    if (!force &&
        !_inFlight &&
        _pendingX == null &&
        _barriers.isEmpty &&
        _lastSentX == rx &&
        _lastSentY == ry) {
      return Future.value();
    }
    _pendingX = rx;
    _pendingY = ry;
    if (force) _pendingForce = true;
    if (_inFlight) {
      return _activeFuture ?? Future.value();
    }
    return _drain();
  }

  /// Runs [action] after any moves queued before this call complete, while
  /// ensuring moves queued after this call execute after [action].
  Future<void> enqueueBarrier(Future<void> Function() action) {
    if (!_inFlight && _pendingX == null && _barriers.isEmpty) {
      invalidateLastSent();
      return action();
    }
    final barrier = _CoalescedBarrier(
      beforeX: _pendingX,
      beforeY: _pendingY,
      beforeForce: _pendingForce,
      action: action,
    );
    _pendingX = null;
    _pendingY = null;
    _pendingForce = false;
    _barriers.add(barrier);
    if (!_inFlight) {
      _drain();
    }
    return barrier.completer.future;
  }

  Future<void> flush() async {
    while (_activeFuture != null) {
      await _activeFuture;
    }
  }

  Future<void> _dispatchMove(int x, int y, bool force) async {
    if (!force && _lastSentX == x && _lastSentY == y) {
      return;
    }
    _lastSentX = x;
    _lastSentY = y;
    await _dispatch(x, y);
  }

  Future<void> _drain() async {
    _inFlight = true;
    final completer = Completer<void>();
    _activeFuture = completer.future;
    try {
      while (_barriers.isNotEmpty || (_pendingX != null && _pendingY != null)) {
        if (_barriers.isNotEmpty) {
          final barrier = _barriers.removeAt(0);
          if (barrier.beforeX != null && barrier.beforeY != null) {
            await _dispatchMove(
                barrier.beforeX!, barrier.beforeY!, barrier.beforeForce);
          }
          try {
            await barrier.action();
            invalidateLastSent();
            barrier.completer.complete();
          } catch (error, stackTrace) {
            barrier.completer.completeError(error, stackTrace);
          }
          continue;
        }
        final x = _pendingX!;
        final y = _pendingY!;
        final force = _pendingForce;
        _pendingX = null;
        _pendingY = null;
        _pendingForce = false;
        await _dispatchMove(x, y, force);
      }
    } finally {
      _inFlight = false;
      _activeFuture = null;
      completer.complete();
    }
  }
}

class _CoalescedBarrier {
  _CoalescedBarrier({
    required this.beforeX,
    required this.beforeY,
    required this.beforeForce,
    required this.action,
  });

  final int? beforeX;
  final int? beforeY;
  final bool beforeForce;
  final Future<void> Function() action;
  final Completer<void> completer = Completer<void>();
}
