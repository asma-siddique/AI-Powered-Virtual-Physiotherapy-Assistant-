// The out-of-view pause on the live session screen: out of the camera's view
// for the server's limit, the session pauses and the server keeps the pause;
// back in view, it carries on after the 3-2-1 countdown (SCRUM-245). The
// session's review then lists each pause and how it ended.
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:physioai/core/api/api_exception.dart';
import 'package:physioai/features/auth/auth_models.dart';
import 'package:physioai/features/session/pose/pose_models.dart';
import 'package:physioai/features/session/session_records.dart';

import 'auth_flow_test.dart';
import 'live_session_test.dart' hide main;
import 'progress_test.dart' show openAsPatient, openFlagged, past;
import 'session_test.dart' hide main;

/// [session] opened in full, with [pauses].
SessionDetail withPauses(SessionBrief session, List<PauseRecord> pauses) =>
    SessionDetail(
      id: session.id,
      status: session.status,
      startedAt: session.startedAt,
      endedAt: session.endedAt,
      exercise: session.exercise,
      sets: session.sets,
      reps: session.reps,
      durationSeconds: session.durationSeconds,
      flagReasons: session.flagReasons,
      pauses: pauses,
    );

/// Out of view [intoSeconds] into [session], for [forSeconds], then
/// [outcome]; still paused when [forSeconds] is null.
PauseRecord pausedAt(
  SessionBrief session,
  String id, {
  required int intoSeconds,
  int? forSeconds,
  String? outcome,
}) {
  final started = session.startedAt.add(Duration(seconds: intoSeconds));
  return PauseRecord(
    id: id,
    reason: 'out_of_view',
    startedAt: started,
    outOfViewMs: 10400,
    endedAt: forSeconds == null
        ? null
        : started.add(Duration(seconds: forSeconds)),
    outcome: outcome,
  );
}

/// The camera's clock, after the camera check that started the session.
class Clock {
  double now = 3000;
}

/// Nobody in the picture, as the camera reports it: a frame with no body.
PoseFrame nobody(double timeMs) => PoseFrame(timeMs: timeMs, brightness: 0.6);

/// Jane is out of the picture for [forMs], a frame every half second.
Future<void> away(
  WidgetTester tester,
  FakeCamera camera,
  Clock clock,
  double forMs,
) async {
  final until = clock.now + forMs;
  while (clock.now <= until) {
    await see(tester, camera, nobody(clock.now));
    clock.now += 500;
  }
  await tester.pump();
}

/// Jane stands in view, still, for [forMs], a frame every half second.
Future<void> back(
  WidgetTester tester,
  FakeCamera camera,
  Clock clock,
  double forMs,
) async {
  final until = clock.now + forMs;
  while (clock.now <= until) {
    await see(tester, camera, armFrame(clock.now));
    clock.now += 500;
  }
  await tester.pump();
}

/// Jane does one repetition in front of the camera.
Future<void> rep(WidgetTester tester, FakeCamera camera, Clock clock) async {
  for (final frame in repFrames(clock.now)) {
    await see(tester, camera, frame);
  }
  clock.now += 1000;
  await tester.pump();
}

/// Arm Abduction with the server's limit of 10 seconds out of view.
Future<({FakeCamera camera, FakePatientRepository patient})> start(
  WidgetTester tester, {
  int restSeconds = 30,
}) =>
    startArmSession(tester, restSeconds: restSeconds, outOfViewPauseMs: 10000);

bool pausedOutOfView() =>
    find.byKey(const Key('out-of-view-pause')).evaluate().isNotEmpty;

void main() {
  group('Stepping out of view', () {
    testWidgets('for 10 seconds pauses the session, and the server keeps '
        'the pause', (tester) async {
      final opened = await start(tester);
      final clock = Clock();

      await away(tester, opened.camera, clock, 10000);

      expect(opened.patient.outOfViewReports, [10000]);
      expect(pausedOutOfView(), isTrue);
      expect(
        textOf(tester, 'out-of-view-message'),
        FakePatientRepository.outOfViewMessage,
      );
      expect(find.text('Paused: out of view'), findsOneWidget);
      // Not the safety pause: nothing to read and confirm, and the picture
      // stays clear so she can step back into place.
      expect(find.byKey(const Key('safety-pause')), findsNothing);
      expect(find.byKey(const Key('pause-session')), findsNothing);
      expect(find.byKey(const Key('end-session')), findsOneWidget);
    });

    testWidgets('for a few seconds does not pause it', (tester) async {
      final opened = await start(tester);
      final clock = Clock();

      await away(tester, opened.camera, clock, 6000);
      await back(tester, opened.camera, clock, 1500);
      await away(tester, opened.camera, clock, 6000);

      expect(opened.patient.outOfViewReports, isEmpty);
      expect(pausedOutOfView(), isFalse);
    });

    testWidgets('when the server says not yet, the app keeps watching and '
        'asks again', (tester) async {
      final opened = await start(tester);
      // The server counts a rest the app has already let go of, say.
      opened.patient.outOfViewPauseMs = 20000;
      final clock = Clock();

      await away(tester, opened.camera, clock, 20000);

      expect(opened.patient.outOfViewReports, [10000, 15000, 20000]);
      expect(pausedOutOfView(), isTrue);
    });
  });

  group('Not paused', () {
    testWidgets('while resting between sets', (tester) async {
      final opened = await start(tester);
      final clock = Clock();
      for (var i = 0; i < 3; i++) {
        await rep(tester, opened.camera, clock);
      }
      expect(find.text('Resting'), findsOneWidget);

      await away(tester, opened.camera, clock, 15000);

      expect(opened.patient.outOfViewReports, isEmpty);
      expect(pausedOutOfView(), isFalse);
    });

    testWidgets('while the patient has paused by hand', (tester) async {
      final opened = await start(tester);
      final clock = Clock();
      await tapKey(tester, 'pause-session');

      await away(tester, opened.camera, clock, 15000);

      expect(opened.patient.outOfViewReports, isEmpty);
      expect(find.byKey(const Key('manual-pause')), findsOneWidget);
    });

    testWidgets('after the last set', (tester) async {
      final opened = await start(tester, restSeconds: 0);
      final clock = Clock();
      for (var i = 0; i < 6; i++) {
        await rep(tester, opened.camera, clock);
      }
      expect(find.text('Finish Session'), findsOneWidget);

      await away(tester, opened.camera, clock, 15000);

      expect(opened.patient.outOfViewReports, isEmpty);
    });
  });

  group('Coming back', () {
    testWidgets('a moment back in view ends the pause, then counting '
        'starts again after the countdown', (tester) async {
      final opened = await start(tester);
      final clock = Clock();
      await away(tester, opened.camera, clock, 10000);

      await back(tester, opened.camera, clock, 1000);

      expect(opened.patient.resumed, ['pause-1']);
      expect(pausedOutOfView(), isFalse);
      expect(find.byKey(const Key('resume-countdown')), findsOneWidget);
      await tester.pump(const Duration(seconds: 3));
      expect(find.byKey(const Key('resume-countdown')), findsNothing);
      expect(find.text('Session in progress'), findsOneWidget);

      await rep(tester, opened.camera, clock);
      final counted = opened.patient.repetitionWrites.single.repetition;
      expect((counted.setNumber, counted.repNumber), (1, 1));
    });

    testWidgets('without a connection, it says so and tries again while '
        'she stays in view', (tester) async {
      final opened = await start(tester);
      final clock = Clock();
      await away(tester, opened.camera, clock, 10000);
      opened.patient.resumeFailure = ApiException.network;

      await back(tester, opened.camera, clock, 1000);

      expect(pausedOutOfView(), isTrue);
      expect(find.byKey(const Key('out-of-view-problem')), findsOneWidget);

      opened.patient.resumeFailure = null;
      await back(tester, opened.camera, clock, 1000);

      expect(opened.patient.resumed, ['pause-1']);
      expect(pausedOutOfView(), isFalse);
    });

    testWidgets('the session can be ended while paused out of view', (
      tester,
    ) async {
      final opened = await start(tester);
      final clock = Clock();
      await away(tester, opened.camera, clock, 10000);

      await tapKey(tester, 'end-session');
      await tapKey(tester, 'confirm-end-session');

      expect(opened.patient.ended, ['session-1']);
      expect(find.byKey(const Key('session-summary')), findsOneWidget);
    });
  });

  group('In the session review', () {
    test('a pause is read as the server sends it', () {
      final read = SessionDetail.fromJson({
        'id': 's1',
        'status': 'completed',
        'started_at': '2026-12-15T09:00:00Z',
        'ended_at': '2026-12-15T09:10:00Z',
        'exercise': {
          'id': armAbduction.id,
          'slug': armAbduction.slug,
          'name': armAbduction.name,
          'domain': armAbduction.domain,
          'body_area': 'upper_body',
          'primary_targets': armAbduction.primaryTargets,
          'target_joints': armAbduction.targetJoints,
          'instructions': armAbduction.instructions,
        },
        'sets': 2,
        'reps': 3,
        'duration_seconds': 600,
        'pauses': [
          {
            'id': 'pause-1',
            'reason': 'out_of_view',
            'started_at': '2026-12-15T09:04:05Z',
            'out_of_view_ms': 10400,
            'ended_at': '2026-12-15T09:04:40Z',
            'outcome': 'resumed',
          },
        ],
      });

      final [pause] = read.pauses;
      expect(
        (pause.id, pause.reason, pause.outcome),
        ('pause-1', 'out_of_view', 'resumed'),
      );
      expect(pause.outOfViewMs, 10400);
      expect(
        pause.describe(read),
        'Paused out of view 4 min 05 s into the session; back after '
        '35 seconds.',
      );
    });

    test('says how each pause ended', () {
      final session = past('s1', daysAgo: 1);

      expect(
        pausedAt(
          session,
          'p1',
          intoSeconds: 70,
          forSeconds: 90,
          outcome: 'session_ended',
        ).describe(session),
        'Paused out of view 1 min 10 s into the session; the session ended '
        '1 min 30 s later, before the patient came back.',
      );
      expect(
        pausedAt(session, 'p2', intoSeconds: 30).describe(session),
        'Paused out of view 30 seconds into the session; still paused.',
      );
    });

    testWidgets('the physiotherapist sees each pause and how it ended', (
      tester,
    ) async {
      final session = past('f1', daysAgo: 1, score: 40, flagReasons: ['red']);
      final physio = await openFlagged(tester, [
        FlaggedSession(
          session: session,
          patient: const PersonRef(id: 'patient-1', fullName: 'Jane Cooper'),
          flaggedAt: DateTime.now(),
        ),
      ]);
      physio.sessionDetails['f1'] = withPauses(session, [
        pausedAt(
          session,
          'p1',
          intoSeconds: 65,
          forSeconds: 20,
          outcome: 'resumed',
        ),
        pausedAt(
          session,
          'p2',
          intoSeconds: 200,
          forSeconds: 45,
          outcome: 'session_ended',
        ),
      ]);

      await tapKey(tester, 'open-session-f1');

      expect(find.text('Pauses'), findsOneWidget);
      expect(
        textOf(tester, 'detail-pause-p1'),
        'Paused out of view 1 min 05 s into the session; back after '
        '20 seconds.',
      );
      expect(
        textOf(tester, 'detail-pause-p2'),
        'Paused out of view 3 min 20 s into the session; the session ended '
        '45 seconds later, before the patient came back.',
      );
    });

    testWidgets('the patient sees their own pauses in their history', (
      tester,
    ) async {
      final session = past('s1', daysAgo: 1, score: 80);
      final patient = await openAsPatient(
        tester,
        'Session History',
        history: [session],
      );
      patient.sessionDetails['s1'] = withPauses(session, [
        pausedAt(
          session,
          'p1',
          intoSeconds: 65,
          forSeconds: 20,
          outcome: 'resumed',
        ),
      ]);

      await tapKey(tester, 'open-session-s1');

      expect(find.byKey(const Key('detail-pause-p1')), findsOneWidget);
    });

    testWidgets('a session that never paused shows no pauses', (tester) async {
      final session = past('s1', daysAgo: 1, score: 80);
      await openAsPatient(tester, 'Session History', history: [session]);

      await tapKey(tester, 'open-session-s1');

      expect(find.byKey(const Key('session-detail')), findsOneWidget);
      expect(find.text('Pauses'), findsNothing);
    });
  });
}
