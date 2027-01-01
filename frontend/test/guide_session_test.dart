// The guide opens by itself once: before a patient's first session of an
// exercise, ahead of the camera check.
import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:physioai/features/auth/auth_models.dart';
import 'package:physioai/features/guide/guide_figure.dart';
import 'package:physioai/features/guide/guide_screen.dart';
import 'package:physioai/features/session/precheck.dart';
import 'package:physioai/features/session/session_tips.dart';

import 'auth_flow_test.dart';
import 'guide_plan_test.dart' show heelRaises, pushUps;
import 'plans_test.dart' show plan;
import 'session_test.dart' hide main;
import 'session_tips_test.dart' show atCameraCheck;

const seenPushUps = 'id-patient.push-ups';

bool atGuide() => find.byType(GuideScreen).evaluate().isNotEmpty;

void main() {
  late InMemorySessionTipsStore guides;

  setUp(() {
    guides = InMemorySessionTipsStore();
    // A file kept from the test before would never finish loading in this one.
    rootBundle.clear();
    GuideFigure.figureBuilder = (_) => const SizedBox.expand();
    addTearDown(() => GuideFigure.figureBuilder = GuideFigure.platformFigure);
  });

  /// Push-ups first in the plan, then an exercise without a guide.
  FakePatientRepository patient() => FakePatientRepository()
    ..plan = plan('Arm plan', [pushUps(), heelRaises])
    ..requirements['item-0'] = requirementsFor(pushUps())
    ..requirements['item-1'] = requirementsFor(heelRaises);

  Future<FakeCamera> start(
    WidgetTester tester, {
    SessionTipsStore? tips,
    FakePatientRepository? repository,
  }) async => (await openSession(
    tester,
    patient: repository ?? patient(),
    tipsStore: tips,
    guideStore: guides,
  )).camera;

  testWidgets('it can be skipped, and does not open by itself again', (
    tester,
  ) async {
    final camera = await start(tester);
    expect(atGuide(), isTrue);
    expect(find.text('Skip guide'), findsOneWidget);
    expect(camera.starts, 0, reason: 'the camera waits for the guide');

    await tapKey(tester, 'guide-leave');
    expect(atGuide(), isFalse);
    expect(atCameraCheck(), isTrue);
    expect(camera.starts, 1);
    expect(guides.seenBy, {seenPushUps});

    await tapKey(tester, 'session-back');
    await tapKey(tester, 'start-item-item-0');
    expect(atGuide(), isFalse);
    expect(atCameraCheck(), isTrue);

    // From then on it is the patient's choice.
    await tapKey(tester, 'session-back');
    await tapKey(tester, 'guide-item-item-0');
    expect(atGuide(), isTrue);
  });

  testWidgets('watched to the end, it leads to the camera check', (
    tester,
  ) async {
    final camera = await start(tester);
    for (var i = 0; i < 6; i++) {
      await tapKey(tester, 'guide-next');
    }
    expect(find.text('Start camera check'), findsOneWidget);
    expect(camera.starts, 0);
    await tapKey(tester, 'guide-done');
    expect(atCameraCheck(), isTrue);
    expect(camera.starts, 1);
    expect(guides.seenBy, {seenPushUps});
  });

  testWidgets('before the very first session the tips follow it', (
    tester,
  ) async {
    final tips = InMemorySessionTipsStore();
    final camera = await start(tester, tips: tips);
    expect(atGuide(), isTrue);
    for (var i = 0; i < 6; i++) {
      await tapKey(tester, 'guide-next');
    }
    expect(find.text('Continue'), findsOneWidget);
    await tapKey(tester, 'guide-done');
    expect(find.byKey(const Key('session-tips')), findsOneWidget);
    expect(camera.starts, 0);
    await tapKey(tester, 'tips-skip');
    expect(atCameraCheck(), isTrue);
  });

  testWidgets("the phone's Back button leads to the plan, and it opens again "
      'next time', (tester) async {
    final camera = await start(tester);
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('start-item-item-0')), findsOneWidget);
    expect(camera.starts, 0);
    expect(guides.seenBy, isEmpty);
    await tapKey(tester, 'start-item-item-0');
    expect(atGuide(), isTrue);
  });

  testWidgets('an exercise without a guide starts as before', (tester) async {
    await start(tester);
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    await tapKey(tester, 'start-item-item-1');
    expect(atGuide(), isFalse);
    expect(atCameraCheck(), isTrue);
  });

  testWidgets('another patient, or another exercise, does not count', (
    tester,
  ) async {
    guides.seenBy.addAll(['another-patient.push-ups', 'id-patient.squats']);
    await start(tester);
    expect(atGuide(), isTrue);
  });

  testWidgets('a server that fails does not stop at the guide', (tester) async {
    await start(tester, repository: patient()..requirements.clear());
    expect(atGuide(), isFalse);
    expect(guides.seenBy, isEmpty);
    expect(find.byType(CircularProgressIndicator), findsNothing);
    expect(find.byKey(const Key('session-back')), findsOneWidget);
  });

  testWidgets('while the server is slow there is a way back', (tester) async {
    final slow = _SlowServer()..plan = plan('Arm plan', [pushUps()]);
    final camera = FakeCamera();
    await pumpApp(
      tester,
      auth: FakeAuthRepository(saved: user(UserRole.patient, 'Jane Cooper')),
      patient: slow,
      camera: camera,
      guideStore: guides,
    );
    await tester.tap(find.text('My Exercise Plan'));
    await tester.pumpAndSettle();
    await tester.ensureVisible(find.byKey(const Key('start-item-item-0')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('start-item-item-0')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 600));
    expect(camera.starts, 0);
    await tester.tap(find.byKey(const Key('session-wait-leave')));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('start-item-item-0')), findsOneWidget);
    slow.answer.complete(requirementsFor(pushUps()));
    await tester.pumpAndSettle();
    expect(atGuide(), isFalse);
  });

  test('the device remembers the guide apart from the tips', () async {
    FlutterSecureStorage.setMockInitialValues({});
    SecureSessionTipsStore guide() =>
        SecureSessionTipsStore(const FlutterSecureStorage(), 'guide_seen');
    expect(await guide().seen(seenPushUps), isFalse);
    await guide().markSeen(seenPushUps);
    // As after the app was closed and opened again.
    expect(await guide().seen(seenPushUps), isTrue);
    expect(await SecureSessionTipsStore().seen(seenPushUps), isFalse);
    // The tips keep the name they were always stored under.
    await SecureSessionTipsStore().markSeen('jane');
    expect(
      await const FlutterSecureStorage().read(
        key: 'physioai.session_tips_seen.jane',
      ),
      'true',
    );
  });
}

class _SlowServer extends FakePatientRepository {
  final answer = Completer<PrecheckRequirements>();

  @override
  Future<PrecheckRequirements> precheckRequirements(String itemId) =>
      answer.future;
}
