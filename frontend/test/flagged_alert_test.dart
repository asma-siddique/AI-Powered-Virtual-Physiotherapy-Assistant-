// SCRUM-427: a flagged-session notice for physiotherapists has its own
// wording and icon in the bell, the dashboard counts what is waiting, and
// both the count and the queue refresh when such a notice arrives.
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:physioai/features/auth/auth_models.dart';
import 'package:physioai/features/notifications/notification_bell.dart';
import 'package:physioai/features/notifications/notifications_repository.dart';

import 'auth_flow_test.dart';
import 'notice_banner_test.dart' show nextCheck;
import 'notifications_test.dart' show notice, openBell;
import 'progress_test.dart' show flaggedEntry;

FakeAuthRepository physioSignedIn() => FakeAuthRepository(
  saved: user(UserRole.physiotherapist, 'Dr. Sarah Malik'),
);

AppNotification flaggedNotice(String id) => notice(
  id,
  kind: flaggedNoticeKind,
  title: 'A session needs your review',
  body: 'Jane Cooper\'s session was paused for safety.',
  link: '/physio/flagged',
);

String countShown(WidgetTester tester) => tester
    .widget<Text>(
      find
          .descendant(
            of: find.byKey(const Key('flagged-count')),
            matching: find.byType(Text),
          )
          .first,
    )
    .data!;

void main() {
  testWidgets('a flagged notice has its own wording and icon in the bell', (
    tester,
  ) async {
    await pumpApp(
      tester,
      auth: physioSignedIn(),
      notifications: FakeNotificationsRepository([
        flaggedNotice('f'),
        notice(
          'other',
          kind: 'patient_assigned',
          title: 'A new patient',
          body: 'Jane Cooper was assigned to you.',
          link: '/physio/patients',
        ),
      ]),
    );
    await openBell(tester);

    final label = find.byKey(const Key('notification-f-flagged'));
    expect(label, findsOneWidget);
    expect(
      find.descendant(of: label, matching: find.byIcon(Icons.flag_rounded)),
      findsOneWidget,
    );
    expect(find.text('Flagged session: needs your review'), findsOneWidget);
    // Other notices keep their usual look.
    expect(find.byKey(const Key('notification-other-flagged')), findsNothing);

    // Opening it goes to the queue.
    await tester.tap(find.byKey(const Key('notification-f')));
    await tester.pumpAndSettle();
    expect(find.text('Flagged Sessions'), findsWidgets);
  });

  testWidgets('the dashboard counts what is waiting and opens the queue', (
    tester,
  ) async {
    final physio = FakePhysioRepository()
      ..flagged.addAll([
        flaggedEntry('f1', 'Jane Cooper', daysAgo: 1, score: 40),
        flaggedEntry('f2', 'Marcus Johnson', daysAgo: 0, status: 'paused'),
      ]);
    await pumpApp(tester, auth: physioSignedIn(), physio: physio);

    expect(countShown(tester), '2');
    expect(find.text('Flagged sessions to review'), findsOneWidget);

    await tapKey(tester, 'flagged-count');
    expect(find.text('Marcus Johnson'), findsOneWidget);
    expect(find.text('Jane Cooper'), findsOneWidget);
  });

  testWidgets('the dashboard count refreshes when a flagged notice arrives', (
    tester,
  ) async {
    final physio = FakePhysioRepository()
      ..flagged.add(flaggedEntry('f1', 'Jane Cooper', daysAgo: 1, score: 40));
    final notifications = FakeNotificationsRepository();
    await pumpApp(
      tester,
      auth: physioSignedIn(),
      physio: physio,
      notifications: notifications,
    );
    expect(countShown(tester), '1');

    physio.flagged.insert(
      0,
      flaggedEntry('f2', 'Marcus Johnson', daysAgo: 0, status: 'paused'),
    );
    notifications.items = [flaggedNotice('n-f2')];
    await nextCheck(tester);

    expect(countShown(tester), '2');
  });

  testWidgets('the queue on screen refreshes when a flagged notice arrives', (
    tester,
  ) async {
    final physio = FakePhysioRepository()
      ..flagged.add(flaggedEntry('f1', 'Jane Cooper', daysAgo: 1, score: 40));
    final notifications = FakeNotificationsRepository();
    await pumpApp(
      tester,
      auth: physioSignedIn(),
      physio: physio,
      notifications: notifications,
    );
    await tester.tap(find.text('Flagged Sessions'));
    await tester.pumpAndSettle();
    expect(find.text('Marcus Johnson'), findsNothing);

    physio.flagged.insert(
      0,
      flaggedEntry('f2', 'Marcus Johnson', daysAgo: 0, status: 'paused'),
    );
    notifications.items = [flaggedNotice('n-f2')];
    await nextCheck(tester);

    expect(find.text('Marcus Johnson'), findsOneWidget);
    expect(find.text('Jane Cooper'), findsOneWidget);
  });

  testWidgets('another kind of notice leaves the queue as it was', (
    tester,
  ) async {
    final physio = FakePhysioRepository()
      ..flagged.add(flaggedEntry('f1', 'Jane Cooper', daysAgo: 1, score: 40));
    final notifications = FakeNotificationsRepository();
    await pumpApp(
      tester,
      auth: physioSignedIn(),
      physio: physio,
      notifications: notifications,
    );
    expect(countShown(tester), '1');

    // Added on the server without a notice: not fetched until one comes.
    physio.flagged.add(
      flaggedEntry('f2', 'Marcus Johnson', daysAgo: 0, status: 'paused'),
    );
    notifications.items = [
      notice(
        'n1',
        kind: 'patient_assigned',
        title: 'A new patient',
        body: 'Marcus Johnson was assigned to you.',
        link: '/physio/patients',
      ),
    ];
    await nextCheck(tester);

    expect(countShown(tester), '1');
  });
}
