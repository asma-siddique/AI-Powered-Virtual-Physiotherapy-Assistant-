// "How to do it" on the exercise plan page: the guide without a session.
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:physioai/features/auth/auth_models.dart';
import 'package:physioai/features/exercises/exercise_models.dart';
import 'package:physioai/features/guide/guide_figure.dart';
import 'package:physioai/features/guide/guide_screen.dart';

import 'auth_flow_test.dart';
import 'notifications_test.dart' show patient;
import 'plan_update_alert_test.dart' show item, planOf;

ExerciseBrief pushUps({bool isActive = true}) => ExerciseBrief(
  id: 'ex-push-ups',
  slug: 'push-ups',
  name: 'Push-ups',
  domain: 'Upper limb',
  bodyArea: 'upper_body',
  primaryTargets: 'Chest, triceps',
  targetJoints: const ['shoulder', 'elbow'],
  instructions: 'Lower your chest, then push back up.',
  isActive: isActive,
);

/// An exercise nobody has made a guide for.
const heelRaises = ExerciseBrief(
  id: 'ex-heel-raises',
  slug: 'heel-raises',
  name: 'Heel Raises',
  domain: 'Ankle rehabilitation',
  bodyArea: 'ankle',
  primaryTargets: 'Calves',
  targetJoints: ['ankle'],
  instructions: 'Rise onto your toes, then lower your heels slowly.',
);

const button = Key('guide-item-item-0');

void main() {
  setUp(() {
    // A file kept from the test before would never finish loading in this one.
    rootBundle.clear();
    GuideFigure.figureBuilder = (_) => const SizedBox.expand();
    addTearDown(() => GuideFigure.figureBuilder = GuideFigure.platformFigure);
  });

  Future<void> openPlan(
    WidgetTester tester, {
    ExerciseBrief? exercise,
    Size size = const Size(1400, 1100),
  }) async {
    await pumpApp(
      tester,
      auth: FakeAuthRepository(saved: patient()),
      patient: FakePatientRepository()
        ..plan = planOf([item(0, exercise ?? pushUps()), item(1, heelRaises)]),
      size: size,
    );
    go(tester, '/patient/plan');
    await tester.pumpAndSettle();
  }

  testWidgets('only an exercise that has a guide has the button', (
    tester,
  ) async {
    await openPlan(tester);
    expect(find.byKey(button), findsOneWidget);
    expect(find.text('How to do it'), findsOneWidget);
    expect(find.byKey(const Key('start-item-item-1')), findsOneWidget);
    expect(find.byKey(const Key('guide-item-item-1')), findsNothing);
  });

  testWidgets('it opens the guide, and Close leads back to the plan', (
    tester,
  ) async {
    await openPlan(tester);
    await tapKey(tester, 'guide-item-item-0');
    expect(find.byType(GuideScreen), findsOneWidget);
    expect(find.text('Step 1: Get into position'), findsOneWidget);
    expect(find.text('Skip guide'), findsNothing);
    expect(find.text('Close'), findsOneWidget);
    await tapKey(tester, 'guide-leave');
    expect(find.byType(GuideScreen), findsNothing);
    expect(find.byKey(button), findsOneWidget);
  });

  testWidgets('squats have their own guide', (tester) async {
    await openPlan(
      tester,
      exercise: const ExerciseBrief(
        id: 'ex-squats',
        slug: 'squats',
        name: 'Squats',
        domain: 'Whole body',
        bodyArea: 'whole_body',
        primaryTargets: 'Quadriceps, glutes',
        targetJoints: ['hip', 'knee'],
        instructions: 'Bend your knees, then stand.',
      ),
    );
    await tapKey(tester, 'guide-item-item-0');
    expect(find.byType(GuideScreen), findsOneWidget);
    expect(find.textContaining('feet shoulder-width apart'), findsOneWidget);
  });

  testWidgets('the end of the guide leads back to the plan', (tester) async {
    await openPlan(tester);
    await tapKey(tester, 'guide-item-item-0');
    for (var i = 0; i < 6; i++) {
      await tapKey(tester, 'guide-next');
    }
    expect(find.text('Back to my plan'), findsOneWidget);
    await tapKey(tester, 'guide-done');
    expect(find.byKey(button), findsOneWidget);
  });

  testWidgets("so does the phone's Back button", (tester) async {
    await openPlan(tester);
    await tapKey(tester, 'guide-item-item-0');
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(find.byType(GuideScreen), findsNothing);
    expect(find.byKey(button), findsOneWidget);
  });

  testWidgets('it can be watched while the exercise is switched off', (
    tester,
  ) async {
    await openPlan(tester, exercise: pushUps(isActive: false));
    expect(
      tester
          .widget<FilledButton>(find.byKey(const Key('start-item-item-0')))
          .onPressed,
      isNull,
    );
    await tapKey(tester, 'guide-item-item-0');
    expect(find.byType(GuideScreen), findsOneWidget);
  });

  testWidgets('an address without a guide leads to the plan', (tester) async {
    await openPlan(tester);
    go(tester, '/patient/guide/juggling');
    await tester.pumpAndSettle();
    expect(find.byType(GuideScreen), findsNothing);
    expect(find.byKey(button), findsOneWidget);
  });

  testWidgets('a physiotherapist is not sent to it', (tester) async {
    await pumpApp(
      tester,
      auth: FakeAuthRepository(
        saved: user(UserRole.physiotherapist, 'Dr. Sarah Malik'),
      ),
    );
    go(tester, '/patient/guide/push-ups');
    await tester.pumpAndSettle();
    expect(find.byType(GuideScreen), findsNothing);
  });

  testWidgets('both buttons fit a small phone', (tester) async {
    await openPlan(tester, size: const Size(320, 640));
    await tester.ensureVisible(find.byKey(button));
    await tester.pumpAndSettle();
    expect(find.byKey(button).hitTestable(), findsOneWidget);
    expect(tester.getRect(find.byKey(button)).right, lessThanOrEqualTo(320));
  });
}

void go(WidgetTester tester, String location) =>
    GoRouter.of(tester.element(find.byType(Scaffold).first)).go(location);
