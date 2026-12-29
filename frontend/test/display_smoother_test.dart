// The skeleton drawn over the camera picture is steadied; counting is not.
import 'package:flutter_test/flutter_test.dart';
import 'package:physioai/features/session/pose/display_smoother.dart';
import 'package:physioai/features/session/pose/pose_models.dart';

PoseFrame at(double timeMs, double x, {double y = 0.5}) => PoseFrame(
  timeMs: timeMs,
  brightness: 0.6,
  landmarks: {'left_hip': Landmark(x, y, 0.9)},
);

void main() {
  test('a point shaking while still is drawn steadier', () {
    final smoother = DisplaySmoother();
    var raw = 0.0;
    var drawn = 0.0;
    double? lastRaw;
    double? lastDrawn;
    for (var i = 0; i < 60; i++) {
      final x = 0.5 + (i.isEven ? 0.01 : -0.01);
      final shown = smoother.smooth(at(i * 100.0, x)).landmarks['left_hip']!;
      if (lastRaw != null) {
        raw += (x - lastRaw).abs();
        drawn += (shown.x - lastDrawn!).abs();
      }
      lastRaw = x;
      lastDrawn = shown.x;
    }
    expect(drawn, lessThan(raw * 0.6));
  });

  test('a real movement is followed closely', () {
    final smoother = DisplaySmoother();
    for (var i = 0; i < 5; i++) {
      smoother.smooth(at(i * 100.0, 0.3));
    }
    late Landmark shown;
    for (var i = 5; i < 10; i++) {
      shown = smoother.smooth(at(i * 100.0, 0.6)).landmarks['left_hip']!;
    }
    expect(shown.x, closeTo(0.6, 0.02));
  });

  test('visibility is kept, and nobody in the picture starts afresh', () {
    final smoother = DisplaySmoother();
    smoother.smooth(at(0, 0.3));
    expect(
      smoother.smooth(at(100, 0.3)).landmarks['left_hip']!.visibility,
      0.9,
    );
    expect(
      smoother.smooth(const PoseFrame(timeMs: 200, brightness: 0.6)).landmarks,
      isEmpty,
    );
    expect(smoother.smooth(at(300, 0.8)).landmarks['left_hip']!.x, 0.8);
  });
}
