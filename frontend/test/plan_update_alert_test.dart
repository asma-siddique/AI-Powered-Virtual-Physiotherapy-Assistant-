// SCRUM-429: a plan-update notice opens the plan with the changed exercise
// marked, and a plan edited during a session leaves the session alone.
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:physioai/features/auth/auth_models.dart';
import 'package:physioai/features/exercises/exercise_models.dart';
import 'package:physioai/features/notifications/notifications_repository.dart';
import 'package:physioai/features/patient/exercise_plan_page.dart';
import 'package:physioai/features/session/precheck.dart';

import 'auth_flow_test.dart';
import 'live_session_test.dart' hide main;
import 'notice_banner_test.dart' show nextCheck;
import 'notifications_test.dart' show openBell, patient;
import 'plans_test.dart' show lunge, squats;
import 'session_test.dart' show FakeCamera;

/// When the physiotherapist made the change in these tests.
final editedAt = DateTime.utc(2026, 12, 1, 10);

PlanItem item(
  int index,
  ExerciseBrief exercise, {
  int sets = 3,
  int reps = 12,
  DateTime? updatedAt,
}) => PlanItem(
  id: 'item-$index',
  position: index + 1,
  exercise: exercise,
  sets: sets,
  reps: reps,
  restSeconds: 60,
  difficulty: Difficulty.medium,
  revision: updatedAt == null ? 1 : 2,
  updatedAt: updatedAt,
);

ExercisePlan planOf(List<PlanItem> items) => ExercisePlan(
  id: 'plan-1',
  name: 'Knee plan',
  createdAt: DateTime(2026, 11, 1),
  isActive: true,
  assignedBy: const PersonRef(id: 'physio-1', fullName: 'Dr. Sarah Malik'),
  items: items,
);

AppNotification planNotice(String id, {Duration after = Duration.zero}) =>
    AppNotification(
      id: id,
      kind: 'plan_updated',
      title: 'Your exercise plan was updated',
      body: 'Dr. Sarah Malik changed Leg Lunge: reps 12 to 8.',
      link: '/patient/plan',
      createdAt: editedAt.add(after),
    );

void main() {
  group('Which exercise a notice is about', () {
    test('the edit closest to the notice, within a few minutes', () {
      final items = [
        item(0, squats, updatedAt: editedAt.subtract(const Duration(days: 2))),
        item(1, lunge, updatedAt: editedAt),
        item(2, armAbduction),
      ];

      expect(
        changedItemId(items, editedAt.add(const Duration(seconds: 1))),
        'item-1',
      );
      // The older edit is not what this notice is about.
      expect(
        changedItemId(items, editedAt.add(const Duration(minutes: 30))),
        isNull,
      );
      expect(changedItemId(items, null), isNull);
      // Never an exercise that was not edited.
      expect(changedItemId([item(0, squats)], editedAt), isNull);
    });
  });

  testWidgets('opening a plan-update notice marks the changed exercise', (
    tester,
  ) async {
    final patientData = FakePatientRepository()
      ..plan = planOf([
        item(0, squats),
        item(1, lunge, reps: 8, updatedAt: editedAt),
      ]);
    await pumpApp(
      tester,
      auth: FakeAuthRepository(saved: patient()),
      patient: patientData,
      notifications: FakeNotificationsRepository([
        planNotice('n1', after: const Duration(milliseconds: 40)),
      ]),
    );
    await openBell(tester);
    await tester.tap(find.byKey(const Key('notification-n1')));
    await tester.pumpAndSettle();

    expect(find.text('Knee plan'), findsOneWidget);
    expect(find.byKey(const Key('changed-item-1')), findsOneWidget);
    expect(find.byKey(const Key('changed-item-0')), findsNothing);
    expect(find.text('3 sets × 8 reps'), findsOneWidget);
  });

  testWidgets('the plan opened from the menu marks nothing', (tester) async {
    await pumpApp(
      tester,
      auth: FakeAuthRepository(saved: patient()),
      patient: FakePatientRepository()
        ..plan = planOf([
          item(0, squats),
          item(1, lunge, reps: 8, updatedAt: editedAt),
        ]),
    );
    await tester.tap(find.text('My Exercise Plan'));
    await tester.pumpAndSettle();

    expect(find.text('Knee plan'), findsOneWidget);
    expect(find.byKey(const Key('changed-item-1')), findsNothing);
  });

  testWidgets('a plan edited during a session leaves the session alone, and '
      'is shown once it ends', (tester) async {
    final notifications = FakeNotificationsRepository();
    final camera = FakeCamera();
    final patientData = FakePatientRepository()
      ..plan = planOf([item(0, armAbduction, sets: 2, reps: 3)])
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
      camera: camera,
    );
    await tester.tap(find.text('My Exercise Plan'));
    await tester.pumpAndSettle();
    await tapKey(tester, 'start-item-item-0');
    await passCheck(tester, camera);
    await doRep(tester, camera);
    expect(find.text('Set 1 of 2'), findsOneWidget);

    // The physiotherapist changes this very exercise mid-session.
    patientData.plan = planOf([
      item(0, armAbduction, sets: 4, reps: 10, updatedAt: editedAt),
    ]);
    notifications.items = [planNotice('n1')];
    await tester.pump(const Duration(seconds: 61));
    await tester.pump();

    // The session carries on with what it started with.
    expect(find.byKey(const Key('end-session')), findsOneWidget);
    expect(find.text('Set 1 of 2'), findsOneWidget);
    expect(find.byKey(const Key('notice-banner')), findsNothing);
    await doRep(tester, camera);
    expect(find.text('Set 1 of 2'), findsOneWidget);

    await tapKey(tester, 'end-session');
    await tapKey(tester, 'confirm-end-session');
    await tapKey(tester, 'summary-done');

    // Afterwards the change is news, and View shows it marked.
    expect(find.byKey(const Key('notice-banner')), findsOneWidget);
    await tapKey(tester, 'notice-banner-open');
    expect(find.byKey(const Key('changed-item-0')), findsOneWidget);
    expect(find.text('4 sets × 10 reps'), findsOneWidget);
  });

  testWidgets('a later check with nothing new does not move the plan again', (
    tester,
  ) async {
    final notifications = FakeNotificationsRepository();
    await pumpApp(
      tester,
      auth: FakeAuthRepository(saved: patient()),
      notifications: notifications,
      patient: FakePatientRepository()
        ..plan = planOf([item(0, lunge, reps: 8, updatedAt: editedAt)]),
    );
    notifications.items = [planNotice('n1')];
    await nextCheck(tester);
    await tapKey(tester, 'notice-banner-open');
    expect(find.byKey(const Key('changed-item-0')), findsOneWidget);

    await nextCheck(tester);
    expect(find.byKey(const Key('changed-item-0')), findsOneWidget);
    expect(find.byKey(const Key('notice-banner')), findsNothing);
  });
}
