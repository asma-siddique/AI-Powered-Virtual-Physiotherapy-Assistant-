// The app on a real Android phone or emulator, with the real camera, pose
// tracker, speech engine and notifications. The camera must be allowed
// first; see docs/mobile-and-hosting.md. GitHub runs this on an emulator.
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:physioai/core/alerts/phone_alerts_android.dart';
import 'package:physioai/core/device/android_app.dart';
import 'package:physioai/core/voice/voice_coach_android.dart';
import 'package:physioai/features/session/pose/pose_source_android.dart';
import 'package:physioai/main.dart' as app;

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('the camera and pose tracker deliver frames', (tester) async {
    expect(isAndroidApp, isTrue);
    final source = AndroidPoseSource();

    // Twice: leaving a session and starting another must work too.
    for (var round = 0; round < 2; round++) {
      await tester.runAsync(
        () => source.start().timeout(const Duration(seconds: 90)),
      );
      await tester.pumpWidget(
        MaterialApp(
          home: Center(
            child: AspectRatio(
              aspectRatio: source.aspectRatio,
              child: source.preview(),
            ),
          ),
        ),
      );
      final frames = await tester.runAsync(
        () =>
            source.frames.take(5).toList().timeout(const Duration(seconds: 60)),
      );
      expect(source.aspectRatio, inInclusiveRange(0.4, 2.5));
      expect(frames, hasLength(5));
      expect(frames!.last.timeMs, greaterThan(frames.first.timeMs));
      // The tracker really ran: it says how long it took.
      expect(frames.last.detectMs, greaterThan(0));
      await source.stop();
      await tester.pumpWidget(const SizedBox());
    }
  });

  testWidgets('the spoken coach and alerts answer', (tester) async {
    const voice = AndroidVoiceCoach.channel;
    await voice.invokeMethod<void>('say', {
      'text': 'Good repetition.',
      'priority': 0,
      'tone': 'done',
    });
    await voice.invokeMethod<void>('cue');
    await Future<void>.delayed(const Duration(seconds: 2));
    await voice.invokeMethod<void>('stop');

    const alerts = AndroidAlerts.channel;
    expect(
      await alerts.invokeMethod<String>('permission'),
      isIn(['granted', 'denied', 'default']),
    );
    await alerts.invokeMethod<void>('show', {
      'id': 'test',
      'title': 'PhysioAI',
      'body': 'Time for your exercises.',
      'link': '/patient/plan',
    });
  });

  testWidgets('the app opens', (tester) async {
    app.main();
    for (var i = 0; i < 60; i++) {
      await tester.pump(const Duration(milliseconds: 500));
      if (find.byType(FilledButton).evaluate().isNotEmpty) break;
    }
    expect(find.byType(Scaffold), findsWidgets);
    expect(tester.takeException(), isNull);
  });
}
