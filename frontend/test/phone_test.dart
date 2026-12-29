// The app on a phone: the Back button, turning the phone, and a server that
// was asleep.
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart' hide within;
import 'package:physioai/core/api/api_client.dart';
import 'package:physioai/core/api/token_store.dart';
import 'package:physioai/features/auth/auth_models.dart';
import 'package:physioai/features/patient/exercise_plan_page.dart';
import 'package:physioai/features/patient/patient_home_page.dart';
import 'package:physioai/features/session/session_screen.dart';

import 'auth_flow_test.dart' hide main;
import 'live_session_test.dart' hide main;
import 'session_test.dart' hide main;

const phone = Size(390, 844);

/// Presses the phone's Back button; true when that closed the app.
Future<bool> pressBack(WidgetTester tester) async {
  var closed = false;
  tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
    SystemChannels.platform,
    (call) async {
      if (call.method == 'SystemNavigator.pop') closed = true;
      return null;
    },
  );
  await tester.binding.handlePopRoute();
  await tester.pumpAndSettle();
  tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
    SystemChannels.platform,
    null,
  );
  return closed;
}

void main() {
  group('The Back button', () {
    testWidgets('leads from a page to home, and from home out', (tester) async {
      await pumpApp(
        tester,
        auth: FakeAuthRepository(saved: user(UserRole.patient, 'Jane Cooper')),
        size: phone,
      );
      await tester.tap(find.text('Exercises'));
      await tester.pumpAndSettle();
      expect(find.byType(ExercisePlanPage), findsOneWidget);

      expect(await pressBack(tester), isFalse);
      expect(find.byType(PatientHomePage), findsOneWidget);

      expect(await pressBack(tester), isTrue);
    });

    testWidgets('leaves the camera check', (tester) async {
      await openSession(tester, size: phone);
      expect(find.byType(SessionScreen), findsOneWidget);

      expect(await pressBack(tester), isFalse);
      expect(find.byType(SessionScreen), findsNothing);
    });

    testWidgets('asks before it ends a running session', (tester) async {
      await startArmSession(tester, size: phone);

      expect(await pressBack(tester), isFalse);
      expect(find.byKey(const Key('confirm-end-session')), findsOneWidget);

      // Back again closes the question and the session goes on.
      expect(await pressBack(tester), isFalse);
      expect(find.byKey(const Key('confirm-end-session')), findsNothing);
      expect(find.byKey(const Key('rep-count')), findsOneWidget);
    });
  });

  for (final size in const [Size(844, 390), Size(740, 360), Size(640, 360)]) {
    testWidgets('on its side at $size, the whole picture is in sight', (
      tester,
    ) async {
      final opened = await startArmSession(tester, size: size);
      await doRep(tester, opened.camera);
      final picture = tester.getRect(find.byKey(const Key('camera-preview')));
      expect(picture.height, inInclusiveRange(180, size.height));
      // Beside the counter, not above it.
      final count = tester.getRect(find.byKey(const Key('rep-count')));
      expect(count.left, greaterThan(picture.right));
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('counting goes on after the phone is turned', (tester) async {
    final opened = await startArmSession(tester, size: phone);
    await doRep(tester, opened.camera);
    expect(textOf(tester, 'rep-count'), '1');

    opened.camera.turn(3 / 4);
    await doRep(tester, opened.camera);
    expect(textOf(tester, 'rep-count'), '2');
    expect(tester.takeException(), isNull);
  });

  test('a hosted server gets time to wake up, a local one does not', () {
    Duration patience(String url) =>
        ApiClient(baseUrl: url, tokens: InMemoryTokenStore()).patience;
    expect(patience('https://api.example/api/v1').inSeconds, 75);
    expect(patience('http://localhost:8000/api/v1').inSeconds, 20);
  });
}
