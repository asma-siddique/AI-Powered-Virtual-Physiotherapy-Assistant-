// The exercise guide's 3D figure on a real Android phone or emulator, drawn
// by the phone's own web view:
//
//   flutter test integration_test/guide_test.dart
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:physioai/core/device/android_app.dart';
import 'package:physioai/features/guide/guide_figure.dart';

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  final rounds = <String>[];
  String? told;

  Future<void> show(WidgetTester tester, String exercise, String scene) =>
      tester.pumpWidget(
        MaterialApp(
          home: GuideFigure(
            exercise: exercise,
            scene: GuideScene(scene),
            onReady: (_) => told ??= 'ready',
            onRound: rounds.add,
            onFailed: (reason) => told ??= reason,
          ),
        ),
      );

  /// Opens a figure and waits for what it says: "ready", or why not.
  Future<String> open(WidgetTester tester, String exercise) async {
    told = null;
    await show(tester, exercise, 'position');
    for (var i = 0; i < 300 && told == null; i++) {
      await tester.pump(const Duration(milliseconds: 200));
    }
    return told ?? 'no answer in a minute';
  }

  testWidgets('the figure is drawn, each time it is opened', (tester) async {
    expect(isAndroidApp, isTrue);
    for (var round = 0; round < 3; round++) {
      final clock = Stopwatch()..start();
      expect(await open(tester, 'push-ups'), 'ready');
      debugPrint('Figure ready in ${clock.elapsedMilliseconds} ms');
      await tester.pumpWidget(const SizedBox());
      await tester.pump(const Duration(milliseconds: 500));
    }
  });

  testWidgets('it follows the guide from step to step', (tester) async {
    expect(await open(tester, 'push-ups'), 'ready');
    for (final scene in ['line', 'elbows-wide']) {
      rounds.clear();
      await show(tester, 'push-ups', scene);
      for (var i = 0; i < 150 && !rounds.contains(scene); i++) {
        await tester.pump(const Duration(milliseconds: 200));
      }
      expect(rounds, contains(scene));
    }
  });

  testWidgets('squats are drawn too', (tester) async {
    expect(await open(tester, 'squats'), 'ready');
    rounds.clear();
    await show(tester, 'squats', 'knees-inward');
    for (var i = 0; i < 150 && !rounds.contains('knees-inward'); i++) {
      await tester.pump(const Duration(milliseconds: 200));
    }
    expect(rounds, contains('knees-inward'));
  });

  testWidgets('what it cannot draw is reported', (tester) async {
    expect(await open(tester, 'not-an-exercise'), contains('no guide for'));
  });
}
