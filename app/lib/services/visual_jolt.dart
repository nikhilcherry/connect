import 'dart:typed_data';

/// Crash detection from a camera mounted inside the car. A crash shows up in
/// the video as a violent, sudden change: the whole scene lurches, so frame
/// after frame the picture differs far more than it ever does while driving
/// or sitting parked. This only looks at a coarse grid of brightness values,
/// which is cheap enough to run on every camera frame.
///
/// Everything here is plain logic so it is tested without a camera.

/// A coarse [cols] x [rows] grid of brightness (0..255) sampled from a
/// camera's luma plane.
List<int> lumaGrid(Uint8List y, {required int width, required int height, required int rowStride, int cols = 16, int rows = 24}) {
  final out = List<int>.filled(cols * rows, 0);
  for (var r = 0; r < rows; r++) {
    final py = ((r + 0.5) * height / rows).floor().clamp(0, height - 1);
    for (var c = 0; c < cols; c++) {
      final px = ((c + 0.5) * width / cols).floor().clamp(0, width - 1);
      out[r * cols + c] = y[py * rowStride + px];
    }
  }
  return out;
}

/// Mean absolute brightness change between two grids, 0..255.
double gridDiff(List<int> a, List<int> b) {
  if (a.length != b.length || a.isEmpty) return 0;
  var sum = 0;
  for (var i = 0; i < a.length; i++) {
    sum += (a[i] - b[i]).abs();
  }
  return sum / a.length;
}

/// Spots the frame-to-frame jump. What is normal is learnt as it goes (a
/// moving road is busier than a parked street), and a jolt is a change both
/// large in itself and several times that normal.
class JoltDetector {
  JoltDetector({this.minDiff = 28, this.ratio = 5, this.quiet = const Duration(seconds: 3)});

  /// Smallest mean change that can be a jolt, whatever the scene.
  final double minDiff;

  /// How many times the usual frame-to-frame change it must be.
  final double ratio;

  /// After a jolt the shaking continues for a moment; that is one jolt.
  final Duration quiet;

  List<int>? _prev;
  double _usual = 2;
  DateTime _quietUntil = DateTime.fromMillisecondsSinceEpoch(0);

  /// When the last jolt was seen, or null.
  DateTime? lastJolt;

  /// Feed one frame's grid. True when this frame is a jolt.
  bool feed(List<int> grid, DateTime now) {
    final prev = _prev;
    _prev = grid;
    if (prev == null) return false;
    final d = gridDiff(prev, grid);
    final jolt = d >= minDiff && d >= _usual * ratio && !now.isBefore(_quietUntil);
    if (jolt) {
      _quietUntil = now.add(quiet);
      lastJolt = now;
    } else if (d < minDiff) {
      // only calm frames teach what normal is, so a crash does not become normal
      _usual = _usual * 0.95 + d * 0.05;
      if (_usual < 1) _usual = 1;
    }
    return jolt;
  }
}

/// Whether a bump was a crash, from what the phone felt and what the camera
/// saw. A very hard knock is one by itself; a firm one is when the picture
/// lurched at the same moment. Marked by hand is never a crash.
bool looksLikeCrash({required double peakG, required DateTime bumpAt, DateTime? joltAt, bool manual = false, double hardG = 4.0, double firmG = 1.8}) {
  if (manual) return false;
  if (peakG >= hardG) return true;
  if (peakG < firmG || joltAt == null) return false;
  return joltAt.difference(bumpAt).inMilliseconds.abs() <= 2000;
}
