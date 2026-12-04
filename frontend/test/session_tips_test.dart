// The first-session tips (SCRUM-175, SCRUM-248): shown once, before the
// camera check, skippable, and there to read again from Help.
import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:physioai/features/auth/auth_models.dart';
import 'package:physioai/features/session/session_tips.dart';

import 'auth_flow_test.dart';
import 'live_session_test.dart' show textOf;
import 'plans_test.dart' show plan, squats;
import 'session_test.dart' hide main;

/// Whatever tip is on the screen.
String tipTitle(WidgetTester tester) =>
    tester.widget<Text>(find.byKey(const Key('tip-title'))).data!;

bool atCameraCheck() =>
    find.byKey(const Key('setup-guidance')).evaluate().isNotEmpty;

void main() {
  group('A new patient', () {
    testWidgets('sees every tip before the camera check, once', (tester) async {
      final tips = InMemorySessionTipsStore();
      final opened = await openSession(tester, tipsStore: tips);

      expect(find.byKey(const Key('session-tips')), findsOneWidget);
      expect(textOf(tester, 'tips-step'), 'Tip 1 of ${sessionTips.length}');
      expect(tipTitle(tester), 'Prop your device up');
      // The camera waits until the tips are read.
      expect(opened.camera.starts, 0);
      expect(atCameraCheck(), isFalse);

      final titles = [tipTitle(tester)];
      for (var i = 1; i < sessionTips.length; i++) {
        await tapKey(tester, 'tips-next');
        titles.add(tipTitle(tester));
      }
      expect(titles, [for (final tip in sessionTips) tip.title]);
      expect(titles, contains('What the colours mean'));
      expect(titles, contains('What a pause is'));
      expect(find.byKey(const Key('tips-next')), findsNothing);
      // Nothing to skip on the last one.
      expect(find.byKey(const Key('tips-skip')), findsNothing);

      await tapKey(tester, 'tips-done');

      expect(find.byKey(const Key('session-tips')), findsNothing);
      expect(atCameraCheck(), isTrue);
      expect(opened.camera.starts, 1);
      expect(tips.seenBy, {'id-patient'});
    });

    testWidgets('the colours tip names all four feedback colours', (
      tester,
    ) async {
      await openSession(tester, tipsStore: InMemorySessionTipsStore());
      while (tipTitle(tester) != 'What the colours mean') {
        await tapKey(tester, 'tips-next');
      }

      for (final colour in ['Green', 'Blue', 'Amber', 'Red']) {
        expect(find.textContaining('$colour: ', findRichText: true), findsOne);
      }
    });

    testWidgets('can go back a tip', (tester) async {
      await openSession(tester, tipsStore: InMemorySessionTipsStore());
      expect(find.byKey(const Key('tips-back')), findsNothing);

      await tapKey(tester, 'tips-next');
      await tapKey(tester, 'tips-back');

      expect(tipTitle(tester), 'Prop your device up');
    });

    testWidgets('can skip them, and is not shown them again', (tester) async {
      final tips = InMemorySessionTipsStore();
      final opened = await openSession(tester, tipsStore: tips);

      await tapKey(tester, 'tips-skip');

      expect(atCameraCheck(), isTrue);
      expect(opened.camera.starts, 1);
      expect(tips.seenBy, {'id-patient'});

      // The next session goes straight to the camera check.
      await tapKey(tester, 'session-back');
      await tapKey(tester, 'start-item-item-0');
      expect(find.byKey(const Key('session-tips')), findsNothing);
      expect(atCameraCheck(), isTrue);
    });

    testWidgets('who leaves before finishing sees them next time', (
      tester,
    ) async {
      final tips = InMemorySessionTipsStore();
      final opened = await openSession(tester, tipsStore: tips);

      await tapKey(tester, 'tips-leave');

      expect(find.byKey(const Key('start-item-item-0')), findsOneWidget);
      expect(opened.camera.starts, 0);
      expect(tips.seenBy, isEmpty);

      await tapKey(tester, 'start-item-item-0');
      expect(find.byKey(const Key('session-tips')), findsOneWidget);
    });

    testWidgets('sees them even if someone else on the device already has', (
      tester,
    ) async {
      final tips = InMemorySessionTipsStore()..seenBy.add('another-patient');

      await openSession(tester, tipsStore: tips);

      expect(find.byKey(const Key('session-tips')), findsOneWidget);
    });

    testWidgets('reads them on a phone without anything cut off', (
      tester,
    ) async {
      await openSession(tester, tipsStore: InMemorySessionTipsStore());
      tester.view.physicalSize = const Size(360, 740);
      await tester.pumpAndSettle();

      expect(tester.takeException(), isNull);
      for (var i = 1; i < sessionTips.length; i++) {
        await tapKey(tester, 'tips-next');
        expect(tester.takeException(), isNull);
      }
      expect(find.byKey(const Key('tips-done')), findsOneWidget);
    });
  });

  testWidgets('a returning patient goes straight to the camera check', (
    tester,
  ) async {
    final tips = InMemorySessionTipsStore()..seenBy.add('id-patient');

    final opened = await openSession(tester, tipsStore: tips);

    expect(find.byKey(const Key('session-tips')), findsNothing);
    expect(atCameraCheck(), isTrue);
    expect(opened.camera.starts, 1);
  });

  testWidgets('waits for a device that is slow to say, starting nothing', (
    tester,
  ) async {
    final slow = _SlowTipsStore();
    final camera = FakeCamera();
    await pumpApp(
      tester,
      auth: FakeAuthRepository(saved: user(UserRole.patient, 'Jane Cooper')),
      patient: FakePatientRepository()
        ..plan = plan('Knee plan', [squats])
        ..requirements['item-0'] = requirementsFor(squats),
      camera: camera,
      tipsStore: slow,
    );
    await tester.tap(find.text('My Exercise Plan'));
    await tester.pumpAndSettle();
    await tester.ensureVisible(find.byKey(const Key('start-item-item-0')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('start-item-item-0')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 600));

    expect(find.byType(CircularProgressIndicator), findsOneWidget);
    expect(find.byKey(const Key('session-tips')), findsNothing);
    expect(camera.starts, 0);

    slow.answer.complete(false);
    await tester.pumpAndSettle();

    expect(find.byKey(const Key('session-tips')), findsOneWidget);
    expect(camera.starts, 0);
  });

  testWidgets('Help opens the tips again, with nothing to skip', (
    tester,
  ) async {
    final tips = InMemorySessionTipsStore()..seenBy.add('id-patient');
    await pumpApp(
      tester,
      auth: FakeAuthRepository(saved: user(UserRole.patient, 'Jane Cooper')),
      tipsStore: tips,
    );
    await tester.tap(find.text('Help'));
    await tester.pumpAndSettle();

    await tapKey(tester, 'open-session-tips');

    expect(find.byKey(const Key('session-tips')), findsOneWidget);
    expect(tipTitle(tester), 'Prop your device up');
    expect(find.byKey(const Key('tips-skip')), findsNothing);
    for (var i = 1; i < sessionTips.length; i++) {
      await tapKey(tester, 'tips-next');
    }
    expect(find.text('Close'), findsOneWidget);
    await tapKey(tester, 'tips-done');

    expect(find.byKey(const Key('session-tips')), findsNothing);
    expect(find.byKey(const Key('open-session-tips')), findsOneWidget);
  });
}

/// A device that takes its time to say whether the tips were seen.
class _SlowTipsStore implements SessionTipsStore {
  final answer = Completer<bool>();

  @override
  Future<bool> seen(String userId) => answer.future;

  @override
  Future<void> markSeen(String userId) async {}
}
