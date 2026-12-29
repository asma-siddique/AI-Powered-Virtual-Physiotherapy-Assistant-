// SCRUM-310: the camera check refuses setups in which the angles cannot be
// trusted: a body too small in the picture (too far away) and one far off to
// one side (filmed at a slant). Limits from docs/camera-setup-study.md.
import 'package:flutter_test/flutter_test.dart';
import 'package:physioai/features/exercises/exercise_models.dart';
import 'package:physioai/features/session/pose/pose_models.dart';
import 'package:physioai/features/session/precheck.dart';

import 'camera_view_test.dart' show legs;
import 'plans_test.dart' show squats;
import 'session_test.dart' hide main, legs;

PrecheckRequirements squatNeeds() => PrecheckRequirements(
  itemId: 'item-0',
  exercise: squats,
  sets: 2,
  reps: 5,
  restSeconds: 30,
  difficulty: Difficulty.easy,
  requiredLandmarks: legs,
  minVisibility: 0.6,
  minBrightness: 0.25,
  holdMs: 1500,
  minTrunkSize: 0.2,
  maxCentreOffset: 0.06,
);

/// The test patient, made [scale] times as big in the picture (further away
/// below 1) and moved [shift] of the picture's width to the right.
PoseFrame placed(double timeMs, {double scale = 1, double shift = 0}) {
  final original = frame(timeMs);
  return PoseFrame(
    timeMs: original.timeMs,
    brightness: original.brightness,
    landmarks: {
      for (final MapEntry(:key, :value) in original.landmarks.entries)
        key: Landmark(
          0.5 + (value.x - 0.5) * scale + shift,
          0.5 + (value.y - 0.5) * scale,
          value.visibility,
        ),
    },
  );
}

void main() {
  test('the trunk and the hips are measured from the landmarks', () {
    // The test patient's trunk is a quarter of the picture's height.
    expect(trunkSize(placed(0), 4 / 3), closeTo(0.25, 1e-9));
    expect(trunkSize(placed(0, scale: 0.5), 4 / 3), closeTo(0.125, 1e-9));
    expect(hipCentre(placed(0)), closeTo(0, 1e-9));
    expect(hipCentre(placed(0, shift: 0.1)), closeTo(0.1, 1e-9));
    expect(trunkSize(frame(0, nobody: true), 4 / 3), isNull);
  });

  test('a body close enough and in the middle passes', () {
    final reading = judgeSetup(placed(0), squatNeeds());
    expect(reading.ok, isTrue);
    expect(reading.guidance, isNull);
  });

  test('too far away: asked to come closer', () {
    final reading = judgeSetup(placed(0, scale: 0.6), squatNeeds());
    expect(reading.closeEnough, isFalse);
    expect(reading.ok, isFalse);
    expect(reading.guidance, 'Come a little closer to the camera.');
  });

  test('off to one side is measured but never holds the patient back', () {
    // Team decision, 3 Dec 2026: off-centre is recorded, not refused.
    for (final shift in [0.1, -0.1, 0.3]) {
      final reading = judgeSetup(placed(0, shift: shift), squatNeeds());
      expect(reading.centred, isFalse);
      expect(reading.ok, isTrue);
      expect(reading.guidance, isNull);
    }
    expect(judgeSetup(placed(0, shift: 0.04), squatNeeds()).centred, isTrue);
  });

  test('the evidence carries the smallest trunk and the furthest offset', () {
    final tracker = PrecheckTracker(squatNeeds());
    for (final (i, shift) in [0.0, 0.05, -0.02, 0.01].indexed) {
      tracker.add(placed(i * 600.0, scale: i == 2 ? 0.9 : 1, shift: shift));
    }
    expect(tracker.ready, isTrue);

    final evidence = tracker.evidence();
    expect(evidence['trunk_size'], closeTo(0.225, 1e-4));
    expect(evidence['centre_offset'], closeTo(0.05, 1e-4));
  });

  test('the limits come from the server', () {
    final json = <String, dynamic>{
      'item_id': 'item-0',
      'exercise': {
        'id': squats.id,
        'slug': 'squats',
        'name': 'Squats',
        'domain': 'Functional rehabilitation',
        'body_area': 'lower_body',
        'primary_targets': 'Quadriceps, glutes',
        'target_joints': ['hip', 'knee', 'ankle'],
        'instructions': 'Stand tall, bend your knees, then stand back up.',
      },
      'sets': 2,
      'reps': 5,
      'rest_seconds': 30,
      'difficulty': 'easy',
      'required_landmarks': legs,
      'min_visibility': 0.6,
      'min_brightness': 0.25,
      'hold_ms': 1500,
      'min_trunk_size': 0.2,
      'max_centre_offset': 0.06,
      'out_of_view_pause_ms': 10000,
    };
    final read = PrecheckRequirements.fromJson(json);
    expect((read.minTrunkSize, read.maxCentreOffset), (0.2, 0.06));
    expect(read.outOfViewPauseMs, 10000);

    // A server that does not say never pauses a patient out of view.
    final older = PrecheckRequirements.fromJson(
      {...json}..remove('out_of_view_pause_ms'),
    );
    expect(older.outOfViewPauseMs, 0);
  });
}
