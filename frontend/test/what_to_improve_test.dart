// SCRUM-284: what to improve after a session, from the server's own
// corrective messages, and the comparison with the last session.
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart' hide within;
import 'package:physioai/features/session/improvements.dart';
import 'package:physioai/features/session/repetitions.dart';

import 'auth_flow_test.dart';
import 'live_session_test.dart' hide main;
import 'progress_test.dart' show openAsPatient, past;

RepetitionFeedback flag(String check, FeedbackTier tier) => RepetitionFeedback(
  check: check,
  label: check,
  tier: tier,
  value: 10,
  message: 'Fix your $check.',
);

Future<void> endSession(WidgetTester tester) async {
  await tapKey(tester, 'end-session');
  await tapKey(tester, 'confirm-end-session');
}

void main() {
  group('Ranking the corrections', () {
    test('most frequent first, then the most serious, at most three', () {
      final ranked = whatToImprove([
        [flag('knee', FeedbackTier.info)],
        [flag('knee', FeedbackTier.amber), flag('hip', FeedbackTier.info)],
        [flag('hip', FeedbackTier.info)],
        [flag('back', FeedbackTier.red)],
        [flag('neck', FeedbackTier.info)],
        [],
      ]);

      expect([for (final item in ranked) item.check], ['knee', 'hip', 'back']);
      expect(ranked.first.repetitions, 2);
      expect(ranked.first.worst, FeedbackTier.amber);
      expect(ranked.first.message, 'Fix your knee.');
    });

    test('a check is counted once for each repetition it was flagged on', () {
      final ranked = whatToImprove([
        [flag('knee', FeedbackTier.info), flag('knee', FeedbackTier.amber)],
      ]);

      expect(ranked.single.repetitions, 1);
      expect(ranked.single.worst, FeedbackTier.amber);
    });

    test('good repetitions leave nothing to improve', () {
      expect(
        whatToImprove([
          [],
          [flag('knee', FeedbackTier.ok)],
        ]),
        isEmpty,
      );
    });

    test('how often, in plain words', () {
      const item = Improvement(
        check: 'knee',
        message: 'Fix your knee.',
        repetitions: 2,
        worst: FeedbackTier.amber,
      );
      expect(item.howOften(5), 'on 2 of 5 repetitions');
      expect(item.howOften(1), 'on your only repetition');
    });
  });

  group('The summary at the end of a session', () {
    testWidgets('lists the most frequent corrections in the server\'s words', (
      tester,
    ) async {
      final opened = await startArmSession(tester);
      await doRep(tester, opened.camera, elbow: 25);
      await doRep(tester, opened.camera, elbow: 25);
      await doRep(tester, opened.camera, lean: 7);

      await endSession(tester);

      expect(find.byKey(const Key('summary-improve')), findsOneWidget);
      expect(textOf(tester, 'improve-0-message'), elbowBend.message);
      expect(textOf(tester, 'improve-0-count'), 'on 2 of 3 repetitions');
      expect(textOf(tester, 'improve-1-message'), trunkLean.message);
      expect(textOf(tester, 'improve-1-count'), 'on 1 of 3 repetitions');
      expect(find.byKey(const Key('improve-2')), findsNothing);
    });

    testWidgets('says when there was nothing to correct', (tester) async {
      final opened = await startArmSession(tester);
      await doRep(tester, opened.camera);
      await doRep(tester, opened.camera);

      await endSession(tester);

      expect(find.byKey(const Key('improve-nothing')), findsOneWidget);
      expect(find.byKey(const Key('improve-0')), findsNothing);
    });

    testWidgets('has nothing to say about a session with no repetitions', (
      tester,
    ) async {
      await startArmSession(tester);

      await endSession(tester);

      expect(find.byKey(const Key('summary-improve')), findsNothing);
    });

    testWidgets('a first session shows no comparison and no empty chart', (
      tester,
    ) async {
      final opened = await startArmSession(tester);
      await doRep(tester, opened.camera);

      await endSession(tester);

      expect(
        textOf(tester, 'summary-trend'),
        'This is your first session of this exercise.',
      );
      expect(find.textContaining('Your last'), findsNothing);
      expect(find.textContaining('from your last session'), findsNothing);
    });
  });

  testWidgets('a past session opened from the history says what to improve', (
    tester,
  ) async {
    await openAsPatient(
      tester,
      'Session History',
      history: [past('s1', daysAgo: 1, score: 52)],
    );

    await tapKey(tester, 'open-session-s1');

    expect(find.byKey(const Key('detail-improve')), findsOneWidget);
    // One each: the RED one, being more serious, comes first.
    expect(textOf(tester, 'improve-0-message'), trunkLean.message);
    expect(textOf(tester, 'improve-0-count'), 'on 1 of 3 repetitions');
    expect(textOf(tester, 'improve-1-message'), elbowBend.message);
  });
}
