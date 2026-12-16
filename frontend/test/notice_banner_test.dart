// SCRUM-428: a notice that arrives while the app is open shows a brief
// banner, but never over a live session: it waits until the session ends.
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:physioai/features/auth/auth_models.dart';
import 'package:physioai/features/exercises/exercise_models.dart';
import 'package:physioai/features/notifications/notification_bell.dart';
import 'package:physioai/features/session/precheck.dart';

import 'auth_flow_test.dart';
import 'live_session_test.dart' hide main;
import 'notifications_test.dart' show notice, patient;
import 'plans_test.dart' show plan;
import 'reminders_test.dart' show FakeAlerts;
import 'session_test.dart' hide main;

/// The app's next check for notifications.
Future<void> nextCheck(WidgetTester tester) async {
  await tester.pump(const Duration(seconds: 61));
  await tester.pumpAndSettle();
}

final banner = find.byKey(const Key('notice-banner'));

void main() {
  testWidgets('a notice arriving while the app is open shows a brief '
      'banner', (tester) async {
    final notifications = FakeNotificationsRepository([notice('old')]);
    await pumpApp(
      tester,
      auth: FakeAuthRepository(saved: patient()),
      notifications: notifications,
    );
    // What was there when the app opened is not news.
    expect(banner, findsNothing);

    notifications.items = [
      notice(
        'new',
        kind: 'session_note',
        title: 'A note on your session',
        body: 'Warm up for longer.',
        link: '/patient/history',
      ),
      ...notifications.items,
    ];
    await nextCheck(tester);

    expect(banner, findsOneWidget);
    expect(
      find.text('A note on your session: Warm up for longer.'),
      findsOneWidget,
    );

    // Brief: it goes by itself.
    await tester.pump(noticeBannerDuration);
    await tester.pumpAndSettle();
    expect(banner, findsNothing);

    // Nothing new on the next check: no banner again.
    await nextCheck(tester);
    expect(banner, findsNothing);
  });

  testWidgets('its View goes to what it is about', (tester) async {
    final notifications = FakeNotificationsRepository();
    await pumpApp(
      tester,
      auth: FakeAuthRepository(saved: patient()),
      notifications: notifications,
    );
    notifications.items = [
      notice('n1', kind: 'session_note', link: '/patient/history'),
    ];
    await nextCheck(tester);

    await tester.tap(find.byKey(const Key('notice-banner-open')));
    await tester.pumpAndSettle();

    expect(find.text('Session History'), findsWidgets);
  });

  testWidgets('several at once are counted in one banner', (tester) async {
    final notifications = FakeNotificationsRepository();
    await pumpApp(
      tester,
      auth: FakeAuthRepository(saved: patient()),
      notifications: notifications,
    );
    notifications.items = [notice('n1'), notice('n2'), notice('n3')];
    await nextCheck(tester);

    expect(find.text('3 new notifications'), findsOneWidget);
  });

  testWidgets('no banner over the live session; it shows once the session '
      'ends', (tester) async {
    final notifications = FakeNotificationsRepository();
    final alerts = FakeAlerts();
    final camera = FakeCamera();
    final patientData = FakePatientRepository()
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
      );
    await pumpApp(
      tester,
      auth: FakeAuthRepository(saved: patient()),
      notifications: notifications,
      patient: patientData,
      alerts: alerts,
      camera: camera,
    );
    await tester.tap(find.text('My Exercise Plan'));
    await tester.pumpAndSettle();
    await tapKey(tester, 'start-item-item-0');
    await passCheck(tester, camera);
    await doRep(tester, camera, lean: 25);
    expect(find.byKey(const Key('safety-pause')), findsOneWidget);

    // A notice arrives in the middle of the safety pause.
    notifications.items = [
      notice(
        'during',
        kind: 'session_note',
        title: 'A note on your session',
        body: 'Warm up for longer.',
        link: '/patient/history',
      ),
    ];
    await tester.pump(const Duration(seconds: 61));
    await tester.pump();

    expect(banner, findsNothing);
    expect(alerts.shown, isEmpty);
    expect(find.byKey(const Key('safety-pause')), findsOneWidget);

    await tapKey(tester, 'end-session');
    await tapKey(tester, 'confirm-end-session');
    expect(banner, findsNothing);
    await tapKey(tester, 'summary-done');

    // Back in the app: now it is news.
    expect(banner, findsOneWidget);
    expect(alerts.shown.single.id, 'during');
  });

  testWidgets('a banner already showing is taken away when a session '
      'starts', (tester) async {
    final notifications = FakeNotificationsRepository();
    final patientData = FakePatientRepository()
      ..plan = plan('Shoulder plan', [armAbduction])
      ..requirements['item-0'] = requirementsFor(armAbduction);
    await pumpApp(
      tester,
      auth: FakeAuthRepository(saved: patient()),
      notifications: notifications,
      patient: patientData,
      camera: FakeCamera(),
    );
    await tester.tap(find.text('My Exercise Plan'));
    await tester.pumpAndSettle();
    notifications.items = [notice('n1')];
    await nextCheck(tester);
    expect(banner, findsOneWidget);

    await tapKey(tester, 'start-item-item-0');

    expect(find.byKey(const Key('setup-guidance')), findsOneWidget);
    expect(banner, findsNothing);
  });

  testWidgets('another account on the same device starts afresh', (
    tester,
  ) async {
    final notifications = FakeNotificationsRepository([notice('n1')]);
    await pumpApp(
      tester,
      auth: FakeAuthRepository(
        saved: user(UserRole.physiotherapist, 'Dr. Sarah Malik'),
      ),
      notifications: notifications,
    );

    // Their first check: nothing is news, whatever another account saw.
    expect(banner, findsNothing);
  });
}
