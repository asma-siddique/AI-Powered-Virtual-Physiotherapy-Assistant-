// The camera check asks only for what the selected exercise needs, and a
// session framed that way is really counted and measured: passing the check
// alone is not enough. Required landmarks are what the API sends for the
// shipped exercises (backend app/pose.py required_landmarks): the three points
// of the counted angle and what the validated checks measure.
import 'package:flutter_test/flutter_test.dart';
import 'package:physioai/features/session/live_session.dart';
import 'package:physioai/features/session/pose/pose_models.dart';
import 'package:physioai/features/session/precheck.dart';
import 'package:physioai/features/session/repetitions.dart';

import 'live_session_test.dart' as live hide main;
import 'plans_test.dart' show squats;
import 'session_test.dart' as camera hide main;

/// Arm Abduction: counted by the shoulder angle (hip, shoulder, elbow); its
/// checks are review-only, so nothing else is asked for.
const upperBody = [
  'left_shoulder',
  'right_shoulder',
  'left_elbow',
  'right_elbow',
  'left_hip',
  'right_hip',
];

/// Squats: counted by the knee angle (hip, knee, ankle), as its validated
/// knee alignment check is. Not the shoulders.
const lowerBody = [
  'left_hip',
  'right_hip',
  'left_knee',
  'right_knee',
  'left_ankle',
  'right_ankle',
];

const tail = ' Please adjust your camera or step back a little.';

final armNeeds = camera.requirementsFor(squats, landmarks: upperBody);
final squatNeeds = camera.requirementsFor(squats, landmarks: lowerBody);

/// Every landmark other than these is out of view.
Set<String> allBut(List<String> visible) => {
  for (final name in poseLandmarkNames)
    if (!visible.contains(name)) name,
};

final face = {
  for (final name in poseLandmarkNames)
    if (!name.startsWith('left_') && !name.startsWith('right_') ||
        ['eye', 'ear', 'mouth'].any(name.contains))
      name,
};
final hands = {
  for (final name in poseLandmarkNames)
    if (['wrist', 'pinky', 'thumb'].any(name.contains) ||
        (name.contains('index') && !name.contains('foot')))
      name,
};
final legs = {
  for (final name in poseLandmarkNames)
    if (['knee', 'ankle', 'heel', 'foot'].any(name.contains)) name,
};

/// The channels the classifier and the patient's reference are given
/// (backend app/personal.py CHANNELS).
const channels = [
  'left_shoulder',
  'right_shoulder',
  'left_elbow',
  'right_elbow',
  'left_hip',
  'right_hip',
  'left_knee',
  'right_knee',
  'left_ankle',
  'right_ankle',
  'trunk_lean',
  'elbow_bend',
  'knee_bend',
  'knee_valgus',
  'knee_forward',
  'hip_sag',
  'depth',
];

LiveSessionEngine armEngine() => LiveSessionEngine(
  exerciseSlug: 'arm-abduction',
  targetJoints: const ['shoulder', 'elbow', 'hip'],
  checkKeys: const ['trunk_lean', 'elbow_bend'],
  sets: 1,
  repsPerSet: 3,
  minVisibility: 0.6,
  aspectRatio: 4 / 3,
  series: const SeriesSpec(
    joints: ['shoulder', 'elbow', 'hip', 'knee', 'ankle'],
    checks: [
      'trunk_lean',
      'elbow_bend',
      'knee_bend',
      'knee_valgus',
      'knee_forward',
      'hip_sag',
      'depth',
    ],
    channels: channels,
    maxFrames: 60,
  ),
);

/// Three arm raises with everything in [hidden] out of view.
List<RepetitionDraft> threeRaises(Set<String> hidden) {
  final engine = armEngine();
  return live.feed(engine, [
    for (var rep = 0; rep < 3; rep++)
      ...live.repFrames(rep * 1000.0, hidden: hidden),
  ]);
}

void main() {
  group('Arm Abduction', () {
    test('from the neck to the thighs: passes, and is counted', () {
      final hidden = allBut(upperBody);
      final reading = judgeSetup(live.armFrame(0, hidden: hidden), armNeeds);

      expect(reading.ok, isTrue);
      expect(reading.guidance, isNull);
      expect(threeRaises(hidden), hasLength(3));
    });

    for (final (what, hidden) in [
      ('the face', face),
      ('the palms and wrists', hands),
      ('the legs', legs),
      ('all of them', {...face, ...hands, ...legs}),
    ]) {
      test('without $what in view: passes, and is counted', () {
        expect(
          judgeSetup(live.armFrame(0, hidden: hidden), armNeeds).ok,
          isTrue,
        );
        expect(threeRaises(hidden), hasLength(3));
      });
    }

    test('with the whole body in view: passes, and is counted', () {
      expect(judgeSetup(live.armFrame(0), armNeeds).ok, isTrue);
      expect(threeRaises(const {}), hasLength(3));
    });

    test(
      'a required joint really out of view is named, and nothing passes',
      () {
        final hidden = {...allBut(upperBody), 'right_elbow'};
        final reading = judgeSetup(live.armFrame(0, hidden: hidden), armNeeds);

        expect(reading.ok, isFalse);
        expect(reading.missing, ['right_elbow']);
        expect(reading.guidance, 'Your right elbow is not visible.$tail');
      },
    );

    test('what is out of view is never guessed for the scorers', () {
      final [first, ...] = threeRaises(allBut(upperBody));
      // Trunk lean is measured from the shoulders and hips; elbow
      // straightness needs the wrists, so it is reported as not measured.
      expect(first.measures['trunk_lean'], isNotNull);
      expect(first.measures['elbow_bend'], isNull);
      // The classifier and the reference get the shoulder angles, and None
      // for every channel that needs a wrist, a knee or an ankle.
      final frames = first.frames!;
      double? at(List<double?> frame, String channel) =>
          frame[channels.indexOf(channel)];
      expect(frames.every((f) => at(f, 'left_shoulder') != null), isTrue);
      for (final channel in [
        'left_elbow',
        'right_elbow',
        'left_hip',
        'left_knee',
        'left_ankle',
        'elbow_bend',
        'knee_bend',
        'hip_sag',
      ]) {
        expect(
          frames.every((f) => at(f, channel) == null),
          isTrue,
          reason: channel,
        );
      }
    });
  });

  group('Squats', () {
    test('legs in view, face and shoulders out of shot: passes', () {
      final hidden = {
        ...face,
        ...hands,
        'left_shoulder',
        'right_shoulder',
        'left_elbow',
        'right_elbow',
      };
      final reading = judgeSetup(camera.frame(0, hidden: hidden), squatNeeds);

      // Which way the patient faces cannot be told without the shoulders,
      // and that is not held against them.
      expect(reading.shoulderRatio, isNull);
      expect(reading.ok, isTrue);
    });

    test('a knee out of view is named', () {
      final reading = judgeSetup(
        camera.frame(0, hidden: {'left_knee'}),
        squatNeeds,
      );
      expect(reading.guidance, 'Your left knee is not visible.$tail');
    });
  });

  test('too dark: said before anything else', () {
    final reading = judgeSetup(camera.frame(0, brightness: 0.05), squatNeeds);
    expect(reading.ok, isFalse);
    expect(reading.guidance, contains('too dark'));
  });

  test('landmarks no exercise needs never stop anyone', () {
    final unrelated = allBut([...upperBody, ...lowerBody]);
    expect(
      judgeSetup(camera.frame(0, hidden: unrelated), squatNeeds).ok,
      isTrue,
    );
    expect(
      judgeSetup(live.armFrame(0, hidden: unrelated), armNeeds).ok,
      isTrue,
    );
  });
}
