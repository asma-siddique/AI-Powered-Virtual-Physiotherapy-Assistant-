import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:physioai/core/voice/voice_coach.dart';
import 'package:physioai/features/guide/guide_figure.dart';
import 'package:physioai/features/guide/guide_screen.dart';
import 'package:physioai/features/guide/guide_text.dart';

import '../tool/guide_review_page.dart' show readText, writtenGuides;

/// What was said, with "stop" where the voice was cut off.
class _Voice implements VoiceCoach {
  _Voice({this.supported = true});

  @override
  final bool supported;
  final said = <String>[];

  @override
  void say(
    String text, {
    Urgency urgency = Urgency.background,
    CoachTone? tone,
  }) => said.add(text);

  @override
  void cue() {}

  @override
  void stop() => said.add('stop');
}

void main() {
  final text = GuideText.fromJson(
    jsonDecode(File('assets/guide/push-ups.json').readAsStringSync())
        as Map<String, dynamic>,
  );

  /// The figure as the screen last asked for it; it is not drawn here.
  late GuideFigure figure;
  late List<String> left;

  setUp(() {
    left = [];
    GuideFigure.figureBuilder = (asked) {
      figure = asked;
      return const SizedBox.expand();
    };
    addTearDown(() => GuideFigure.figureBuilder = GuideFigure.platformFigure);
  });

  Future<_Voice> open(
    WidgetTester tester, {
    Size size = const Size(360, 740),
    double textSize = 1,
    bool speaks = true,
    bool ready = true,
    GuideText? shown,
  }) async {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1;
    tester.platformDispatcher.textScaleFactorTestValue = textSize;
    addTearDown(tester.view.reset);
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    final voice = _Voice(supported: speaks);
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          voiceCoachProvider.overrideWithValue(voice),
          guideTextProvider.overrideWith((ref, _) async => shown ?? text),
        ],
        child: MaterialApp(
          home: GuideScreen(
            exercise: 'push-ups',
            onLeave: () => left.add('skipped'),
            leaveLabel: 'Skip guide',
            onDone: () => left.add('done'),
            doneLabel: 'Start camera check',
            onBack: () => left.add('back'),
          ),
        ),
      ),
    );
    await tester.pump();
    if (ready) {
      figure.onReady(true);
      await tester.pump();
    }
    return voice;
  }

  Future<void> tap(WidgetTester tester, String key) async {
    await tester.tap(find.byKey(Key(key)));
    await tester.pump();
  }

  Future<void> round(WidgetTester tester) async {
    figure.onRound(figure.scene.id);
    await tester.pump();
  }

  String title(WidgetTester tester) =>
      tester.widget<Text>(find.byKey(const Key('guide-title'))).data!;

  testWidgets('Next leads through every step and mistake to the end', (
    tester,
  ) async {
    await open(tester);
    for (final part in <GuidePart>[...text.steps, ...text.mistakes]) {
      expect(title(tester), endsWith(part.title));
      expect(find.text(part.text), findsOneWidget);
      if (part.hint case final hint?) {
        expect(find.text(hint), findsOneWidget);
      }
      expect(find.text(part.view), findsOneWidget);
      expect(figure.scene, GuideScene(part.id, part.labels));
      await tap(tester, 'guide-next');
    }
    expect(title(tester), 'You are ready');
    expect(figure.scene.labels, isEmpty);
    expect(find.byKey(const Key('guide-leave')), findsNothing);
    await tap(tester, 'guide-done');
    expect(left, ['done']);
    await tap(tester, 'guide-again');
    expect(title(tester), 'Step 1: ${text.steps.first.title}');
  });

  testWidgets('Back, the bars and Skip', (tester) async {
    await open(tester);
    await tap(tester, 'guide-back');
    expect(title(tester), startsWith('Step 1'), reason: 'nothing before it');
    await tap(tester, 'guide-bar-4');
    expect(title(tester), 'Mistake: ${text.mistakes.first.title}');
    await tap(tester, 'guide-back');
    expect(title(tester), startsWith('Step 4'));
    await tap(tester, 'guide-leave');
    expect(left, ['skipped']);
  });

  testWidgets("the phone's Back button leaves the guide", (tester) async {
    await open(tester);
    await tester.binding.handlePopRoute();
    await tester.pump();
    expect(left, ['back']);
  });

  testWidgets('a step is shown twice and a mistake once before it goes on', (
    tester,
  ) async {
    await open(tester);
    await round(tester);
    expect(title(tester), startsWith('Step 1'));
    await round(tester);
    expect(title(tester), startsWith('Step 2'));
    // A late word about the step before does not count.
    figure
      ..onRound('position')
      ..onRound('position');
    await tester.pump();
    expect(title(tester), startsWith('Step 2'));
    await tap(tester, 'guide-bar-5');
    await round(tester);
    expect(title(tester), 'You are ready');
    await round(tester);
    expect(title(tester), 'You are ready');
  });

  testWidgets('Pause holds the figure and the step', (tester) async {
    await open(tester);
    await tap(tester, 'guide-pause');
    expect(figure.playing, isFalse);
    expect(find.text('Play'), findsOneWidget);
    await round(tester);
    await round(tester);
    expect(title(tester), startsWith('Step 1'));
    await tap(tester, 'guide-pause');
    expect(figure.playing, isTrue);
  });

  testWidgets('less motion asked for: it waits for Play', (tester) async {
    await open(tester, ready: false);
    figure.onReady(false);
    await tester.pump();
    expect(find.text('Play'), findsOneWidget);
  });

  testWidgets('reads each part aloud, only once asked to', (tester) async {
    final voice = await open(tester);
    await tap(tester, 'guide-next');
    expect(voice.said, isEmpty);

    await tap(tester, 'guide-read');
    expect(voice.said.last, text.steps[1].spoken);
    voice.said.clear();
    // Still talking: the next step waits, however often it was shown.
    await round(tester);
    await round(tester);
    await round(tester);
    expect(title(tester), startsWith('Step 2'));
    await tester.pump(const Duration(minutes: 1));
    await round(tester);
    expect(title(tester), startsWith('Step 3'));
    expect(voice.said, ['stop', text.steps[2].spoken]);

    voice.said.clear();
    await tap(tester, 'guide-read');
    expect(voice.said, ['stop']);
    await tap(tester, 'guide-next');
    expect(voice.said, ['stop']);
  });

  testWidgets('goes quiet when paused, put away or closed', (tester) async {
    final voice = await open(tester);
    await tap(tester, 'guide-read');
    await tap(tester, 'guide-pause');
    expect(voice.said.last, 'stop');
    await tap(tester, 'guide-pause');
    expect(voice.said.last, text.steps.first.spoken);

    for (final state in [
      AppLifecycleState.inactive,
      AppLifecycleState.hidden,
    ]) {
      tester.binding.handleAppLifecycleStateChanged(state);
    }
    expect(voice.said.last, 'stop');
    for (final state in [
      AppLifecycleState.inactive,
      AppLifecycleState.resumed,
    ]) {
      tester.binding.handleAppLifecycleStateChanged(state);
    }

    await tap(tester, 'guide-next');
    expect(voice.said.last, text.steps[1].spoken);
    await tester.pumpWidget(const SizedBox());
    expect(voice.said.last, 'stop');
  });

  testWidgets('skipped while reading, it is quiet before the session starts', (
    tester,
  ) async {
    final voice = await open(tester);
    await tap(tester, 'guide-read');
    voice.said.clear();
    await tap(tester, 'guide-leave');
    expect(voice.said, ['stop']);
    // Nothing more once it is removed, or it would cut the coach off.
    await tester.pumpWidget(const SizedBox());
    expect(voice.said, ['stop']);
  });

  testWidgets('no Read aloud where the device cannot speak', (tester) async {
    await open(tester, speaks: false);
    expect(find.byKey(const Key('guide-read')), findsNothing);
  });

  testWidgets('words only, where the figure cannot be drawn', (tester) async {
    final voice = await open(tester, ready: false);
    expect(find.byKey(const Key('guide-loading')), findsOneWidget);
    expect(find.text(text.steps.first.text), findsOneWidget);
    figure.onFailed('no WebGL');
    await tester.pump();
    expect(find.byType(GuideFigure), findsNothing);
    expect(find.byKey(const Key('guide-words-only')), findsOneWidget);
    expect(find.byKey(const Key('guide-pause')), findsNothing);
    expect(find.byKey(const Key('guide-view')), findsNothing);
    await tap(tester, 'guide-read');
    expect(voice.said.last, text.steps.first.spoken);
    for (final part in <GuidePart>[...text.steps, ...text.mistakes]) {
      expect(title(tester), endsWith(part.title));
      await tap(tester, 'guide-next');
    }
    expect(title(tester), 'You are ready');
  });

  testWidgets('words only, when the figure takes too long', (tester) async {
    await open(tester, ready: false);
    await tester.pump(const Duration(seconds: 14));
    expect(find.byKey(const Key('guide-words-only')), findsNothing);
    await tester.pump(const Duration(seconds: 2));
    expect(find.byKey(const Key('guide-words-only')), findsOneWidget);
  });

  testWidgets('a figure that did appear is not given up on', (tester) async {
    await open(tester);
    await tester.pump(const Duration(minutes: 2));
    expect(find.byKey(const Key('guide-loading')), findsNothing);
    expect(find.byType(GuideFigure), findsOneWidget);
  });

  testWidgets('says the wording is a sample until it is approved', (
    tester,
  ) async {
    await open(tester);
    expect(find.text(awaitingApprovalNotice), findsOneWidget);
  });

  testWidgets('a guide that cannot be opened can still be left', (
    tester,
  ) async {
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          guideTextProvider.overrideWith((ref, _) async => throw 'broken'),
        ],
        child: MaterialApp(
          home: GuideScreen(
            exercise: 'push-ups',
            onLeave: () => left.add('skipped'),
            leaveLabel: 'Skip guide',
            onDone: () {},
            doneLabel: '',
            onBack: () {},
          ),
        ),
      ),
    );
    await tester.pump();
    await tap(tester, 'guide-leave');
    expect(left, ['skipped']);
  });

  // The words of every guide, so that none is too long for a small screen.
  for (final (name, size, textSize) in [
    ('a small phone', const Size(320, 568), 1.0),
    ('a phone with large text', const Size(360, 740), 2.0),
    ('a phone on its side', const Size(740, 360), 1.0),
    ('a phone on its side with large text', const Size(740, 360), 1.5),
    ('a computer', const Size(1280, 800), 1.0),
  ]) {
    for (final (exercise, drawn) in [
      for (final exercise in writtenGuides) ...[
        (exercise, true),
        (exercise, false),
      ],
    ]) {
      final words = drawn ? '' : ', words only';
      testWidgets('$exercise: fits $name$words', (tester) async {
        // Anything that does not fit fails the test by itself.
        final shown = readText(exercise);
        await open(
          tester,
          size: size,
          textSize: textSize,
          ready: drawn,
          shown: shown,
        );
        if (!drawn) {
          figure.onFailed('no WebGL');
          await tester.pump();
        }
        final parts = shown.steps.length + shown.mistakes.length;
        for (var i = 0; i < parts; i++) {
          expect(find.byKey(const Key('guide-next')).hitTestable(), findsOne);
          await tap(tester, 'guide-next');
        }
        expect(find.byKey(const Key('guide-done')).hitTestable(), findsOne);
      });
    }
  }
}
