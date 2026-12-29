// SCRUM-345: below the minimum frame rate, repetitions are not counted or
// judged, the patient is told why, and the session keeps a mark of it.
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:physioai/core/api/api_exception.dart';
import 'package:physioai/features/exercises/exercise_models.dart';
import 'package:physioai/features/session/precheck.dart';
import 'package:physioai/features/session/tracking_rate.dart';

import 'auth_flow_test.dart';
import 'live_session_test.dart' hide main;
import 'plans_test.dart';
import 'session_test.dart' hide main;

/// Feeds [TrackingRate] a frame every [gapMs] from [fromMs] for [forMs], and
/// returns the times at which it changed its mind.
List<double> run(TrackingRate rate, double fromMs, double forMs, double gapMs) {
  final changes = <double>[];
  for (var t = fromMs; t < fromMs + forMs; t += gapMs) {
    if (rate.add(t)) changes.add(t);
  }
  return changes;
}

/// Arm abduction with the server's minimum frame rate of 10.
Future<({FakeCamera camera, FakePatientRepository patient})> startTimedSession(
  WidgetTester tester, {
  FakePatientRepository? patient,
}) async {
  final repository = (patient ?? FakePatientRepository())
    ..plan = plan('Shoulder plan', [armAbduction])
    ..checks = const [trunkLean, elbowBend]
    ..requirements['item-0'] = const PrecheckRequirements(
      itemId: 'item-0',
      exercise: armAbduction,
      sets: 2,
      reps: 3,
      restSeconds: 30,
      difficulty: Difficulty.easy,
      requiredLandmarks: arms,
      minVisibility: 0.6,
      minBrightness: 0.25,
      holdMs: 1500,
      minFrameRate: 10,
    );
  final opened = await openSession(tester, patient: repository);
  await passCheck(tester, opened.camera);
  return opened;
}

/// Lifts and lowers the arms over and over, one frame every [gapMs], each
/// position of [lift] held for [hold] frames.
Future<double> exercise(
  WidgetTester tester,
  FakeCamera camera, {
  required double from,
  required double forMs,
  required double gapMs,
  int hold = 1,
}) async {
  var t = from;
  var i = 0;
  while (t < from + forMs) {
    await see(
      tester,
      camera,
      armFrame(t, raise: lift[(i ~/ hold) % lift.length]),
    );
    t += gapMs;
    i++;
  }
  await tester.pump();
  return t;
}

void main() {
  group('Following the frame rate', () {
    test('steady tracking at 30 frames a second is never slow', () {
      final rate = TrackingRate(minRate: 10);
      expect(run(rate, 0, 5000, 1000 / 30), isEmpty);
      expect(rate.slow, isFalse);
      expect(rate.rate, closeTo(30, 0.5));
    });

    test('it turns slow only after a second below the minimum', () {
      final rate = TrackingRate(minRate: 10);
      run(rate, 0, 3000, 1000 / 30);
      final changes = run(rate, 3000, 5000, 250); // 4 frames a second
      expect(changes, hasLength(1));
      expect(rate.slow, isTrue);
    });

    test('it recovers only after two seconds back above the minimum', () {
      final rate = TrackingRate(minRate: 10);
      run(rate, 0, 4000, 250);
      expect(rate.slow, isTrue);
      // 11 a second is above the minimum but below the resume rate of 12.
      run(rate, 4000, 4000, 1000 / 11);
      expect(rate.slow, isTrue);
      final back = run(rate, 8000, 4000, 1000 / 30);
      expect(back, hasLength(1));
      expect(rate.slow, isFalse);
    });

    test('without a minimum from the server it never turns slow', () {
      final rate = TrackingRate(minRate: 0);
      expect(run(rate, 0, 6000, 500), isEmpty);
    });
  });

  test('each repetition carries the frame rate it was tracked at', () {
    final engine = engineFor();
    final [rep] = feed(engine, [
      ...repFrames(0),
      armFrame(1000), // back at rest a moment longer
    ]);
    expect(rep.frameRate, closeTo(10, 1));
    expect(rep.toJson()['frame_rate'], rep.frameRate!.toDouble());
  });

  testWidgets('a throttled session says so and records nothing', (
    tester,
  ) async {
    final opened = await startTimedSession(tester);

    // Four frames a second: too few to trust a single repetition.
    final t = await exercise(
      tester,
      opened.camera,
      from: 2000,
      forMs: 8000,
      gapMs: 250,
    );

    expect(find.byKey(const Key('tracking-slow')), findsOneWidget);
    expect(find.text(trackingSlowMessage), findsOneWidget);
    expect(opened.patient.repetitionWrites, isEmpty);
    expect(spokenCoach.said.last, trackingSlowMessage);

    // Tracking recovers: the message goes and repetitions count again.
    // 30 frames a second, as on a usual laptop.
    await exercise(
      tester,
      opened.camera,
      from: t,
      forMs: 6000,
      gapMs: 1000 / 30,
      hold: 3,
    );
    expect(find.byKey(const Key('tracking-slow')), findsNothing);
    expect(opened.patient.repetitionWrites, isNotEmpty);
    expect(
      opened.patient.repetitionWrites.first.repetition.frameRate,
      greaterThanOrEqualTo(10),
    );
  });

  testWidgets('a repetition the server refuses as too slow is not counted', (
    tester,
  ) async {
    final patient = FakePatientRepository()
      ..repetitionFailure = const ApiException(
        code: 'tracking_too_slow',
        message:
            'Your device could not follow you closely enough, so that '
            'repetition was not scored.',
        statusCode: 422,
      );
    final opened = await startTimedSession(tester, patient: patient);

    await doRep(tester, opened.camera);
    await tester.pumpAndSettle();

    expect(find.byKey(const Key('tracking-slow')), findsOneWidget);
    expect(find.textContaining('was not scored'), findsOneWidget);
    expect(patient.storedRepetitions, isEmpty);
    // Not stopped: the session carries on.
    expect(find.byKey(const Key('session-stopped')), findsNothing);
  });
}
