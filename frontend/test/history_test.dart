// SCRUM-324, SCRUM-328, SCRUM-330: Session History filtered by exercise and
// date, a page at a time, for the patient and for their physiotherapist;
// and coming back from a session to the same filters, page and place.
import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:physioai/core/api/api_exception.dart';
import 'package:physioai/features/auth/auth_models.dart';
import 'package:physioai/features/progress/history_view.dart';
import 'package:physioai/features/progress/session_widgets.dart';
import 'package:physioai/features/session/session_records.dart';

import 'auth_flow_test.dart';
import 'plans_test.dart' show jane, squats;
import 'progress_test.dart' show detailOf, past;

/// The ids of the sessions listed, top to bottom.
List<String> listed(WidgetTester tester) => [
  for (final card in tester.widgetList<SessionCard>(find.byType(SessionCard)))
    card.session.id,
];

String countText(WidgetTester tester) =>
    tester.widget<Text>(find.byKey(const Key('history-count'))).data!;

Future<FakePatientRepository> openHistory(
  WidgetTester tester,
  List<SessionBrief> history,
) async {
  final patient = FakePatientRepository()
    ..history.addAll(history)
    ..sessionDetails.addAll({
      for (final session in history) session.id: detailOf(session),
    });
  await pumpApp(
    tester,
    auth: FakeAuthRepository(saved: user(UserRole.patient, 'Jane Cooper')),
    patient: patient,
  );
  await tester.tap(find.text('Session History'));
  await tester.pumpAndSettle();
  return patient;
}

/// Picks [option] from the drop-down with [key].
Future<void> choose(WidgetTester tester, String key, String option) async {
  await tapKey(tester, key);
  await tester.tap(find.text(option).last);
  await tester.pumpAndSettle();
}

/// Sessions of Arm Abduction and Squats, newest first, one a day.
List<SessionBrief> mixed() => [
  past('a1', daysAgo: 1, score: 90),
  past('q1', daysAgo: 2, score: 70, exercise: squats),
  past('a2', daysAgo: 3, score: 80),
  past('q2', daysAgo: 4, score: 60, exercise: squats),
];

void main() {
  group('Filters', () {
    testWidgets('by exercise, asked of the server', (tester) async {
      final patient = await openHistory(tester, mixed());
      expect(listed(tester), ['a1', 'q1', 'a2', 'q2']);

      await choose(tester, 'history-exercise', 'Squats');

      expect(listed(tester), ['q1', 'q2']);
      expect(patient.historyQueries.last.exerciseId, squats.id);
      expect(find.byKey(const Key('history-clear')), findsOneWidget);
    });

    testWidgets('by how far back', (tester) async {
      await openHistory(tester, [
        past('s1', daysAgo: 1),
        past('s2', daysAgo: 10),
        past('s3', daysAgo: 40),
        past('s4', daysAgo: 100),
      ]);

      await choose(tester, 'history-period', 'Last 7 days');
      expect(listed(tester), ['s1']);
      await choose(tester, 'history-period', 'Last 30 days');
      expect(listed(tester), ['s1', 's2']);
      await choose(tester, 'history-period', 'Last 3 months');
      expect(listed(tester), ['s1', 's2', 's3']);
      await choose(tester, 'history-period', 'Any time');
      expect(listed(tester), ['s1', 's2', 's3', 's4']);
    });

    testWidgets('by dates of the patient\'s choosing', (tester) async {
      final patient = await openHistory(tester, [
        past('s1', daysAgo: 1),
        past('s2', daysAgo: 10),
        past('s3', daysAgo: 40),
      ]);
      final day = DateTime.now().subtract(const Duration(days: 10, hours: 1));
      String typed(DateTime d) =>
          '${d.month.toString().padLeft(2, '0')}/'
          '${d.day.toString().padLeft(2, '0')}/${d.year}';

      await choose(tester, 'history-period', 'Choose dates…');
      await tester.tap(find.byTooltip('Switch to input'));
      await tester.pumpAndSettle();
      final fields = find.byType(TextField);
      await tester.enterText(
        fields.at(0),
        typed(day.subtract(const Duration(days: 1))),
      );
      await tester.enterText(fields.at(1), typed(day));
      // "OK" in the typed-in form of the picker, "Save" in the calendar.
      final ok = find.text('OK');
      await tester.tap(ok.evaluate().isNotEmpty ? ok : find.text('Save'));
      await tester.pumpAndSettle();

      expect(listed(tester), ['s2']);
      final asked = patient.historyQueries.last;
      // The whole of the last day counts.
      expect(asked.until, DateTime(day.year, day.month, day.day + 1));
    });

    testWidgets('a new filter never shows what the last one found', (
      tester,
    ) async {
      final patient = await openHistory(tester, mixed());
      patient.historyGate = Completer<void>();

      await choose(tester, 'history-exercise', 'Squats');

      // Still loading: nothing from the unfiltered list is left showing.
      expect(listed(tester), isEmpty);

      patient.historyGate!.complete();
      await tester.pumpAndSettle();
      expect(listed(tester), ['q1', 'q2']);
    });

    testWidgets('exercise and period together, each kept when the other '
        'changes', (tester) async {
      await openHistory(tester, [
        ...mixed(),
        past('a9', daysAgo: 20, score: 75),
      ]);

      await choose(tester, 'history-period', 'Last 7 days');
      await choose(tester, 'history-exercise', 'Squats');
      expect(listed(tester), ['q1', 'q2']);

      await choose(tester, 'history-exercise', 'Arm Abduction');
      // Still the last 7 days: a9 is older.
      expect(listed(tester), ['a1', 'a2']);
    });

    testWidgets('an empty result offers to clear the filters', (tester) async {
      await openHistory(tester, [
        past('a1', daysAgo: 1),
        past('q1', daysAgo: 40, exercise: squats),
      ]);

      await choose(tester, 'history-exercise', 'Squats');
      await choose(tester, 'history-period', 'Last 7 days');

      expect(find.byKey(const Key('history-no-match')), findsOneWidget);
      expect(listed(tester), isEmpty);

      await tapKey(tester, 'history-clear');

      expect(listed(tester), ['a1', 'q1']);
      expect(find.text('All exercises'), findsOneWidget);
      expect(find.text('Any time'), findsOneWidget);
      expect(find.byKey(const Key('history-clear')), findsNothing);
    });

    testWidgets('a failed filtered load can be tried again', (tester) async {
      final patient = await openHistory(tester, mixed());
      patient.historyFailure = ApiException.network;

      await choose(tester, 'history-exercise', 'Squats');
      expect(find.text('Try again'), findsOneWidget);
      expect(listed(tester), isEmpty);

      patient.historyFailure = null;
      await tester.tap(find.text('Try again'));
      await tester.pumpAndSettle();
      expect(listed(tester), ['q1', 'q2']);
    });
  });

  group('Paging', () {
    List<SessionBrief> many(int count, {String prefix = 's'}) => [
      for (var i = 1; i <= count; i++) past('$prefix$i', daysAgo: i),
    ];

    testWidgets('ten at a time', (tester) async {
      await openHistory(tester, many(23));

      expect(listed(tester), hasLength(10));
      expect(countText(tester), 'Showing 10 of 23 sessions');

      await tapKey(tester, 'history-load-more');
      expect(listed(tester), hasLength(20));

      await tapKey(tester, 'history-load-more');
      expect(listed(tester), hasLength(23));
      expect(countText(tester), '23 sessions');
      expect(find.byKey(const Key('history-load-more')), findsNothing);
    });

    testWidgets('a new filter starts again from the first page', (
      tester,
    ) async {
      await openHistory(tester, many(23));
      await tapKey(tester, 'history-load-more');
      expect(listed(tester), hasLength(20));

      await choose(tester, 'history-period', 'Last 3 months');

      expect(listed(tester), hasLength(10));
    });
  });

  testWidgets('a session opened from the list comes back to the same '
      'filter, page and place', (tester) async {
    await openHistory(tester, [
      for (var i = 1; i <= 12; i++)
        past('q$i', daysAgo: i, score: 60, exercise: squats),
      past('a1', daysAgo: 13, score: 90),
    ]);
    await choose(tester, 'history-exercise', 'Squats');
    await tapKey(tester, 'history-load-more');
    expect(listed(tester), hasLength(12));

    await tapKey(tester, 'open-session-q12');
    expect(find.byKey(const Key('session-detail')), findsOneWidget);
    await tapKey(tester, 'close-session-detail');

    expect(find.byKey(const Key('session-detail')), findsNothing);
    expect(listed(tester), hasLength(12));
    expect(listed(tester), isNot(contains('a1')));
    // Still scrolled to where it was opened from.
    expect(
      find.byKey(const Key('open-session-q12')).hitTestable(),
      findsOneWidget,
    );
  });

  testWidgets('the physiotherapist filters a patient\'s sessions the same '
      'way', (tester) async {
    final physio = FakePhysioRepository()
      ..roster.add(jane)
      ..sessionsByPatient[jane.id] = [
        past('a1', daysAgo: 1, score: 90),
        past('q1', daysAgo: 2, score: 70, exercise: squats),
        for (var i = 3; i <= 14; i++) past('a$i', daysAgo: i, score: 80),
      ];
    await pumpApp(
      tester,
      auth: FakeAuthRepository(
        saved: user(UserRole.physiotherapist, 'Dr. Sarah Malik'),
      ),
      physio: physio,
    );
    await tester.tap(find.text('Patients'));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(Key('open-patient-${jane.id}')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Sessions').last);
    await tester.pumpAndSettle();

    expect(listed(tester), hasLength(10));
    expect(countText(tester), 'Showing 10 of 14 sessions');

    await choose(tester, 'history-exercise', 'Squats');
    expect(listed(tester), ['q1']);
    expect(countText(tester), '1 session');
  });

  test('the local filter matches the server\'s rule', () {
    final sessions = mixed();
    final since = sessions[2].startedAt;
    expect(
      [
        for (final s in applyHistoryFilter(sessions, (
          exerciseId: null,
          since: since,
          until: sessions[0].startedAt,
        )))
          s.id,
      ],
      // From `since` on, and before `until`.
      ['q1', 'a2'],
    );
  });
}
