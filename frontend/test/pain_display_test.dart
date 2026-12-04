// SCRUM-389: the pain a patient reported, wherever a session is listed or
// opened, for the patient and their physiotherapist. No answer is said as
// such, never shown as 0.
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart' hide within;
import 'package:physioai/features/auth/auth_models.dart';
import 'package:physioai/features/progress/session_widgets.dart';
import 'package:physioai/features/session/session_records.dart';

import 'auth_flow_test.dart';
import 'live_session_test.dart' hide main;
import 'plans_test.dart' show plan;
import 'progress_test.dart' show openAsPatient, openFlagged, past;

/// [session] with the pain reported around it.
SessionBrief withPain(SessionBrief session, {int? before, int? after}) =>
    SessionBrief(
      id: session.id,
      status: session.status,
      startedAt: session.startedAt,
      endedAt: session.endedAt,
      exercise: session.exercise,
      sets: session.sets,
      reps: session.reps,
      durationSeconds: session.durationSeconds,
      totals: session.totals,
      formScore: session.formScore,
      scoringVersion: session.scoringVersion,
      flagReasons: session.flagReasons,
      painBefore: before,
      painAfter: after,
    );

String pill(WidgetTester tester, String id) => tester
    .widget<Text>(
      find.descendant(
        of: find.byKey(Key('pain-$id')),
        matching: find.byType(Text),
      ),
    )
    .data!;

void main() {
  test('in a list, in plain words', () {
    expect(painShort(null, null), 'Pain not answered');
    expect(painShort(3, null), 'Pain 3/10 before');
    expect(painShort(null, 0), 'Pain 0/10 after');
    expect(painShort(3, 5), 'Pain 3/10 before, 5/10 after');
  });

  testWidgets('each session in the history shows its pain, or that there '
      'was no answer', (tester) async {
    await openAsPatient(
      tester,
      'Session History',
      history: [
        withPain(past('s3', daysAgo: 1, score: 80), before: 3, after: 5),
        withPain(past('s2', daysAgo: 2, score: 70), before: 0),
        past('s1', daysAgo: 3, score: 60),
      ],
    );

    expect(pill(tester, 's3'), 'Pain 3/10 before, 5/10 after');
    // A real 0 is shown as 0...
    expect(pill(tester, 's2'), 'Pain 0/10 before');
    // ...and no answer is not.
    expect(pill(tester, 's1'), 'Pain not answered');
  });

  testWidgets('the session opened in full says what was reported', (
    tester,
  ) async {
    final session = withPain(past('s1', daysAgo: 1, score: 80), after: 4);
    final patient = await openAsPatient(
      tester,
      'Session History',
      history: [session],
    );
    patient.sessionDetails['s1'] = SessionDetail(
      id: session.id,
      status: session.status,
      startedAt: session.startedAt,
      exercise: session.exercise,
      sets: session.sets,
      reps: session.reps,
      durationSeconds: session.durationSeconds,
      painAfter: 4,
    );

    await tapKey(tester, 'open-session-s1');

    expect(
      tester.widget<Text>(find.byKey(const Key('detail-pain'))).data,
      'Pain (0 to 10): not answered before, 4 after.',
    );
  });

  testWidgets('the physiotherapist sees it in the flagged queue', (
    tester,
  ) async {
    final flagged = FlaggedSession(
      session: withPain(
        past('f1', daysAgo: 1, score: 40, flagReasons: ['red']),
        before: 2,
        after: 7,
      ),
      patient: const PersonRef(id: 'patient-1', fullName: 'Jane Cooper'),
      flaggedAt: DateTime.now(),
    );

    await openFlagged(tester, [flagged]);

    expect(pill(tester, 'f1'), 'Pain 2/10 before, 7/10 after');
  });

  group('The summary at the end of a session', () {
    testWidgets('repeats the pain given before starting', (tester) async {
      final opened = await openArmCheck(
        tester,
        FakePatientRepository()..plan = plan('Shoulder plan', [armAbduction]),
      );
      await tapKey(tester, 'pain-before-4');
      await passCheck(tester, opened.camera);

      await tapKey(tester, 'end-session');
      await tapKey(tester, 'confirm-end-session');

      expect(
        textOf(tester, 'summary-pain-before'),
        'Pain before you started: 4 out of 10.',
      );
    });

    testWidgets('says when none was given', (tester) async {
      await startArmSession(tester);

      await tapKey(tester, 'end-session');
      await tapKey(tester, 'confirm-end-session');

      expect(
        textOf(tester, 'summary-pain-before'),
        'Pain before you started: not answered.',
      );
    });
  });
}
