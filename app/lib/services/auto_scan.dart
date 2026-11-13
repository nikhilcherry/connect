import 'dart:ui';

import 'plate_detector.dart';

/// Decides when the live camera view has been looking at the same number
/// plate long enough to read it, so nobody has to tap. Pure, so it is tested
/// without a camera: it only sees the boxes the detector found in each frame.
class PlateSteady {
  PlateSteady({this.needed = 3, this.minScore = 0.5, this.minWidthFraction = 0.12, this.maxDrift = 0.12});

  /// Consecutive frames the plate must stay in view.
  final int needed;
  final double minScore;

  /// Narrower than this share of the frame is too small to read.
  final double minWidthFraction;

  /// Largest jump of the box centre between frames, as a share of frame width.
  /// A box that is sweeping across the frame is motion-blurred.
  final double maxDrift;

  int _run = 0;
  Offset? _centre;

  /// Feed one frame's detections. True once, when the plate has been steady
  /// for [needed] frames; the count then starts over.
  bool feed(List<PlateBox> boxes, Size frame) {
    PlateBox? best;
    for (final b in boxes) {
      if (b.score < minScore || b.width < frame.width * minWidthFraction) continue;
      if (best == null || b.area > best.area) best = b;
    }
    if (best == null) {
      reset();
      return false;
    }
    final c = Offset((best.left + best.right) / 2, (best.top + best.bottom) / 2);
    final prev = _centre;
    _centre = c;
    if (prev != null && (c - prev).distance > frame.width * maxDrift) {
      _run = 1;
      return false;
    }
    _run++;
    if (_run < needed) return false;
    _run = 0;
    return true;
  }

  void reset() {
    _run = 0;
    _centre = null;
  }
}

/// Plates already dealt with, so a car that stays in view is not messaged
/// again and again. A plate is forgotten after [hold].
class PlateMemory {
  PlateMemory({this.hold = const Duration(minutes: 10), DateTime Function()? now}) : _now = now ?? DateTime.now;

  final Duration hold;
  final DateTime Function() _now;
  final Map<String, DateTime> _seen = {};

  bool has(String plate) {
    final t = _seen[plate];
    if (t == null) return false;
    if (_now().difference(t) > hold) {
      _seen.remove(plate);
      return false;
    }
    return true;
  }

  void add(String plate) => _seen[plate] = _now();

  void forget(String plate) => _seen.remove(plate);
}
