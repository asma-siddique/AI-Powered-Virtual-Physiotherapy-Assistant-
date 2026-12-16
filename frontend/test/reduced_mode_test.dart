// SCRUM-344: on a slow device the tracker steps down to smaller frames, then
// to fewer of them at a steady pace, and steps back up when it can.
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:physioai/features/session/pose/pose_models.dart';
import 'package:physioai/features/session/pose/pose_modes.dart';

PoseFrame tick(double timeMs, double detectMs) =>
    PoseFrame(timeMs: timeMs, brightness: 0.6, detectMs: detectMs);

/// Feeds the controller a frame every [gapMs] for [forMs], each taking
/// [detectMs] to detect, and returns the modes it moved to, with when.
List<(double, int)> run(
  PoseModeController modes, {
  required double from,
  required double forMs,
  required double gapMs,
  required double detectMs,
}) {
  final changes = <(double, int)>[];
  for (var t = from; t < from + forMs; t += gapMs) {
    if (modes.add(tick(t, detectMs)) case final mode?) {
      changes.add((t, mode.level));
    }
  }
  return changes;
}

/// A device on which detecting one frame takes [costMs] in each mode. The
/// camera gives a picture every 33 ms; the tracker handles the next one only
/// once it has finished the last, and in a paced mode not sooner than its
/// gap. Returns the frame rate over each of the last [seconds] seconds.
List<double> device(
  PoseModeController modes,
  List<double> costMs, {
  double forMs = 60000,
  int seconds = 10,
}) {
  final rng = math.Random(344);
  var t = 0.0;
  final times = <double>[];
  while (t < forMs) {
    final mode = modes.mode;
    // Some jitter in how long detection takes, as on a real device.
    final cost = costMs[mode.level] * (0.9 + 0.2 * rng.nextDouble());
    final next = math.max(t + math.max(cost, 1000 / 30), t + mode.minGapMs);
    t = next;
    times.add(t);
    modes.add(tick(t, cost));
  }
  return [
    for (var s = seconds; s > 0; s--)
      times
          .where((x) => x > forMs - s * 1000 && x <= forMs - (s - 1) * 1000)
          .length
          .toDouble(),
  ];
}

void main() {
  group('What each frame carries', () {
    Float32List packed(int length) =>
        Float32List.fromList([0.5, 1000, for (var i = 2; i < length; i++) 0.4])
          ..[length - 2] = 42
          ..[length - 1] = 2;

    test('a frame with a person, then timing and mode', () {
      final frame = PoseFrame.fromPacked(packed(2 + 99 + 2));
      expect(frame.landmarks, hasLength(33));
      expect((frame.detectMs, frame.modeLevel), (42.0, 2));
    });

    test('a frame with nobody, then timing and mode', () {
      final frame = PoseFrame.fromPacked(packed(4));
      expect(frame.landmarks, isEmpty);
      expect((frame.detectMs, frame.modeLevel), (42.0, 2));
    });

    test('an older bridge sends neither', () {
      final withPose = PoseFrame.fromPacked(
        Float32List.fromList([0.5, 1000, for (var i = 0; i < 99; i++) 0.4]),
      );
      expect(withPose.landmarks, hasLength(33));
      expect((withPose.detectMs, withPose.modeLevel), (null, 0));
      final nobody = PoseFrame.fromPacked(Float32List.fromList([0.5, 1000]));
      expect((nobody.landmarks.isEmpty, nobody.detectMs), (true, null));
    });
  });

  group('Choosing the mode', () {
    test('a fast device stays in full mode', () {
      final modes = PoseModeController();
      expect(
        run(modes, from: 0, forMs: 30000, gapMs: 1000 / 30, detectMs: 12),
        isEmpty,
      );
      expect(modes.mode.level, 0);
    });

    test('a slow device steps down a step at a time, not at once', () {
      final modes = PoseModeController();
      final changes = run(
        modes,
        from: 0,
        forMs: 12000,
        gapMs: 125, // 8 frames a second
        detectMs: 110,
      );
      expect([for (final (_, level) in changes) level], [1, 2]);
      // Each step waits for the last one to settle.
      expect(changes[1].$1 - changes[0].$1, greaterThanOrEqualTo(3000));
      expect(modes.mode.reduced, isTrue);
    });

    test('it steps back up once detection is fast again', () {
      final modes = PoseModeController();
      run(modes, from: 0, forMs: 8000, gapMs: 125, detectMs: 110);
      expect(modes.mode.level, 2);
      final back = run(
        modes,
        from: 8000,
        forMs: 25000,
        gapMs: 1000 / 15,
        detectMs: 15,
      );
      expect([for (final (_, level) in back) level], [1, 0]);
    });

    test('a step up that does not hold makes the next try wait longer', () {
      final modes = PoseModeController();
      run(modes, from: 0, forMs: 8000, gapMs: 125, detectMs: 110);
      // Fast enough to try a step up after 10 s...
      final up = run(modes, from: 8000, forMs: 12000, gapMs: 70, detectMs: 20);
      expect(up.last.$2, 1);
      // ...but too slow in the mode above, so it steps down again.
      final down = run(
        modes,
        from: 20000,
        forMs: 5000,
        gapMs: 125,
        detectMs: 20,
      );
      expect(down.single.$2, 2);
      // The next step up waits 20 s after stepping down, not 10.
      final retry = run(
        modes,
        from: 25000,
        forMs: 25000,
        gapMs: 70,
        detectMs: 20,
      );
      expect(retry.first.$1 - down.single.$1, greaterThanOrEqualTo(20000));
    });
  });

  group('A slow device holds a steady rate', () {
    test('one that manages 9 frames a second in full mode', () {
      // Detection takes 110 ms on full frames, 75 ms on smaller ones.
      final modes = PoseModeController();
      final perSecond = device(modes, const [110, 75, 75]);

      expect(modes.mode.reduced, isTrue);
      // At least the minimum of 10 every second, and steady.
      expect(perSecond.reduce(math.min), greaterThanOrEqualTo(10));
      expect(
        perSecond.reduce(math.max) - perSecond.reduce(math.min),
        lessThanOrEqualTo(2),
      );
    });

    test('one fast enough stays in full mode at full rate', () {
      final modes = PoseModeController();
      final perSecond = device(modes, const [20, 15, 15]);

      expect(modes.mode.level, 0);
      expect(perSecond.reduce(math.min), greaterThanOrEqualTo(28));
    });
  });
}
