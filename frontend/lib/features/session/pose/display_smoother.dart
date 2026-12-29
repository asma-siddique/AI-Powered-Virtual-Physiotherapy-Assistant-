import 'dart:math' as math;

import 'pose_models.dart';

/// Steadies the skeleton drawn over the camera picture. The pose model's
/// points shake by a few pixels from frame to frame even when someone stands
/// still, which looks as if tracking were failing.
///
/// For the drawing only: counting and every check keep the camera's own
/// points. Replayed over the REHAB24-6 recordings at 10 frames a second, the
/// same smoothing applied to the counting made it slightly worse (the counter
/// already takes the middle of the last three frames), so it is not.
///
/// A One Euro filter (Casiez, Roussel and Vogel, CHI 2012) on each point: it
/// smooths strongly while a point is still and hardly at all while it moves,
/// so the drawing does not trail behind a movement.
class DisplaySmoother {
  DisplaySmoother({
    this.minCutoffHz = 1.5,
    this.beta = 10,
    this.speedCutoffHz = 1,
    this.resetAfterMs = 500,
  });

  /// How much a still point is smoothed: lower is steadier.
  final double minCutoffHz;

  /// How quickly smoothing gives way as a point speeds up.
  final double beta;
  final double speedCutoffHz;

  /// After a gap this long (or a frame with nobody in it) drawing starts
  /// afresh from the camera's points.
  final double resetAfterMs;

  final _points = <String, _Point>{};
  double? _lastMs;

  static double _alpha(double cutoffHz, double seconds) {
    final tau = 1 / (2 * math.pi * cutoffHz);
    return 1 / (1 + tau / seconds);
  }

  /// The frame to draw: [frame] with its points steadied.
  PoseFrame smooth(PoseFrame frame) {
    final last = _lastMs;
    if (frame.landmarks.isEmpty ||
        last == null ||
        frame.timeMs <= last ||
        frame.timeMs - last > resetAfterMs) {
      _points.clear();
    }
    final seconds = last == null ? 0.0 : (frame.timeMs - last) / 1000;
    _lastMs = frame.timeMs;
    if (frame.landmarks.isEmpty) return frame;

    final steadied = <String, Landmark>{};
    for (final MapEntry(key: name, value: seen) in frame.landmarks.entries) {
      final before = _points[name];
      if (before == null || seconds <= 0) {
        _points[name] = _Point(seen.x, seen.y, 0, 0);
        steadied[name] = seen;
        continue;
      }
      final da = _alpha(speedCutoffHz, seconds);
      final vx = da * (seen.x - before.x) / seconds + (1 - da) * before.vx;
      final vy = da * (seen.y - before.y) / seconds + (1 - da) * before.vy;
      final speed = math.sqrt(vx * vx + vy * vy);
      final a = _alpha(minCutoffHz + beta * speed, seconds);
      final x = a * seen.x + (1 - a) * before.x;
      final y = a * seen.y + (1 - a) * before.y;
      _points[name] = _Point(x, y, vx, vy);
      steadied[name] = Landmark(x, y, seen.visibility);
    }
    return PoseFrame(
      timeMs: frame.timeMs,
      brightness: frame.brightness,
      landmarks: steadied,
    );
  }

  /// Forgets everything, for a new camera.
  void reset() {
    _points.clear();
    _lastMs = null;
  }
}

class _Point {
  const _Point(this.x, this.y, this.vx, this.vy);
  final double x;
  final double y;
  final double vx;
  final double vy;
}
