// Every feedback tier and the safety pause, on a phone and on a desktop
// (SCRUM-249): INFO, AMBER, RED, a RED after a RED, a RED that arrives
// during the rest, and feedback that arrives while the session is paused.
// A layout that does not fit fails the test by itself.
import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart' hide within;
import 'package:physioai/features/session/repetitions.dart';

import 'auth_flow_test.dart';
import 'live_session_test.dart' hide main;
import 'session_test.dart' hide main;

const screens = {'a phone': Size(360, 740), 'a desktop': Size(1400, 1100)};

/// Lets the reply the server is holding back through, and draws it.
Future<void> release(WidgetTester tester, FakePatientRepository patient) async {
  patient.replyGate!.complete();
  await tester.pump();
  await tester.pump();
}

void main() {
  for (final MapEntry(key: screen, value: size) in screens.entries) {
    group('On $screen', () {
      Future<({FakeCamera camera, FakePatientRepository patient})> start(
        WidgetTester tester,
      ) => startArmSession(tester, size: size);

      testWidgets('INFO shows a tip and the session carries on', (
        tester,
      ) async {
        final opened = await start(tester);

        await doRep(tester, opened.camera, lean: 7);

        expect(within('rep-feedback-info', trunkLean.message), findsOneWidget);
        expect(find.byKey(const Key('safety-pause')), findsNothing);
        expect(find.text('Session in progress'), findsOneWidget);
        await doRep(tester, opened.camera);
        expect(textOf(tester, 'rep-count'), '2');
      });

      testWidgets('AMBER shows the correction and the session carries on', (
        tester,
      ) async {
        final opened = await start(tester);

        await doRep(tester, opened.camera, elbow: 25);

        expect(within('rep-feedback-amber', elbowBend.message), findsOneWidget);
        expect(find.byKey(const Key('safety-pause')), findsNothing);
        await doRep(tester, opened.camera);
        expect(textOf(tester, 'rep-count'), '2');
      });

      testWidgets('RED stops the session until it is acknowledged', (
        tester,
      ) async {
        final opened = await start(tester);
        await doRep(tester, opened.camera);

        await doRep(tester, opened.camera, lean: 25);

        expect(find.byKey(const Key('safety-pause')), findsOneWidget);
        expect(textOf(tester, 'pause-message'), trunkLean.message);
        await doRep(tester, opened.camera);
        expect(opened.patient.repetitionWrites, hasLength(2));

        await acknowledgePause(tester);

        expect(find.byKey(const Key('safety-pause')), findsNothing);
        await doRep(tester, opened.camera);
        expect(opened.patient.repetitionWrites, hasLength(3));
      });

      testWidgets('a second RED pauses again and needs its own confirming', (
        tester,
      ) async {
        final opened = await start(tester);

        await doRep(tester, opened.camera, lean: 25);
        await acknowledgePause(tester);
        await doRep(tester, opened.camera, lean: 25);

        expect(find.byKey(const Key('safety-pause')), findsOneWidget);
        expect(textOf(tester, 'pause-message'), trunkLean.message);
        expect(opened.patient.acknowledged, ['repetition-1']);

        await acknowledgePause(tester);

        expect(opened.patient.acknowledged, ['repetition-1', 'repetition-2']);
        expect(find.byKey(const Key('safety-pause')), findsNothing);
        expect(
          [for (final stored in opened.patient.storedRepetitions) stored.tier],
          [FeedbackTier.red, FeedbackTier.red],
        );
        await doRep(tester, opened.camera);
        expect(opened.patient.repetitionWrites, hasLength(3));
      });

      testWidgets('a RED that arrives during the rest pauses instead', (
        tester,
      ) async {
        final opened = await start(tester);
        await doRep(tester, opened.camera);
        await doRep(tester, opened.camera);
        // A slow connection: the set's last repetition is counted and the
        // rest begins before the server has judged it.
        opened.patient.replyGate = Completer<void>();
        await doRep(tester, opened.camera, lean: 25);
        expect(find.byKey(const Key('rest')), findsOneWidget);

        await release(tester, opened.patient);

        expect(find.byKey(const Key('safety-pause')), findsOneWidget);
        expect(find.byKey(const Key('rest')), findsNothing);
        // The rest's countdown is gone too, not running behind the pause.
        await tester.pump(const Duration(seconds: 31));
        await acknowledgePause(tester);
        expect(find.byKey(const Key('rest')), findsNothing);

        await doRep(tester, opened.camera);
        final next = opened.patient.repetitionWrites.last.repetition;
        expect((next.setNumber, next.repNumber), (2, 1));
      });

      testWidgets('a correction that arrives after pausing is shown, and the '
          'pause holds', (tester) async {
        final opened = await start(tester);
        opened.patient.replyGate = Completer<void>();
        await doRep(tester, opened.camera, elbow: 25);
        await tapKey(tester, 'pause-session');

        await release(tester, opened.patient);

        expect(find.byKey(const Key('manual-pause')), findsOneWidget);
        expect(within('rep-feedback-amber', elbowBend.message), findsOneWidget);
        await doRep(tester, opened.camera);
        expect(opened.patient.repetitionWrites, hasLength(1));

        await tapKey(tester, 'resume-session');
        await doRep(tester, opened.camera);
        expect(opened.patient.repetitionWrites, hasLength(2));
      });

      testWidgets('a RED that arrives after pausing takes the pause over', (
        tester,
      ) async {
        final opened = await start(tester);
        opened.patient.replyGate = Completer<void>();
        await doRep(tester, opened.camera, lean: 25);
        await tapKey(tester, 'pause-session');

        await release(tester, opened.patient);

        expect(find.byKey(const Key('safety-pause')), findsOneWidget);
        expect(find.byKey(const Key('manual-pause')), findsNothing);

        await acknowledgePause(tester);

        // Back to counting: not left in the patient's own pause.
        expect(find.byKey(const Key('manual-pause')), findsNothing);
        await doRep(tester, opened.camera);
        expect(opened.patient.repetitionWrites, hasLength(2));
      });

      testWidgets('a repetition done before the RED reached the screen is '
          'not kept', (tester) async {
        final opened = await start(tester);
        opened.patient.replyGate = Completer<void>();
        await doRep(tester, opened.camera, lean: 25);
        await doRep(tester, opened.camera);

        await release(tester, opened.patient);

        expect(find.byKey(const Key('safety-pause')), findsOneWidget);
        // Only the RED one was sent: the other happened during the pause.
        expect(opened.patient.repetitionWrites, hasLength(1));

        await acknowledgePause(tester);
        await doRep(tester, opened.camera);
        final next = opened.patient.repetitionWrites.last.repetition;
        expect((next.setNumber, next.repNumber), (1, 2));
      });
    });
  }
}
