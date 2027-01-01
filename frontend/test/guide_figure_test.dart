import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:physioai/features/guide/guide_figure.dart';
import 'package:physioai/features/guide/guide_figure_android.dart';
import 'package:physioai/features/guide/guide_text.dart';

/// The figure itself is drawn in a browser, which these tests do not have.
/// They check what would silently break it: missing files, misspelt names
/// and anything fetched from the internet.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  /// The file with an exercise's movement: push_ups.js for push-ups.
  String movement(String exercise) => '${exercise.replaceAll('-', '_')}.js';
  final movements = [for (final one in guideExercises) movement(one)];
  final ours = ['figure.js', 'rig.js', ...movements, 'android_page.html'];
  Future<String> source(String name) =>
      rootBundle.loadString('assets/guide/$name');

  test('nothing is fetched from the internet', () async {
    for (final name in ours) {
      expect(await source(name), isNot(contains('://')), reason: name);
    }
  });

  test('every file the figure asks for is packed in the app', () async {
    final asked = RegExp(r"""(?:import|from)\s*\(?\s*'\./([\w.]+)'""");
    final found = <String>{};
    for (final name in ours) {
      found.addAll(asked.allMatches(await source(name)).map((m) => m[1]!));
    }
    expect(found, {'three.min.js', 'rig.js', ...movements, 'figure.js'});
    for (final name in found) {
      expect(
        (await rootBundle.load('assets/guide/$name')).lengthInBytes,
        isPositive,
      );
    }
  });

  for (final exercise in guideExercises) {
    test('$exercise: moves only bones and muscles the body has', () async {
      final file = await rootBundle.load('assets/guide/body.bin');
      final body = Uint8List.fromList(gzip.decode(Uint8List.sublistView(file)));
      final size = ByteData.sublistView(body).getUint32(8, Endian.little);
      final header =
          jsonDecode(utf8.decode(body.sublist(12, 12 + size))) as Map;
      final code = await source(movement(exercise));

      final limbs = RegExp(r"put\('(\w+)'").allMatches(code).map((m) => m[1]);
      expect({
        'pelvis',
        'chest',
        'head',
        for (final limb in limbs) ...['${limb}L', '${limb}R'],
      }, (header['bones'] as List).toSet());

      final glowing = RegExp(
        r'(?:working|hurting): t => (.*?)\}\)',
      ).allMatches(code);
      final muscles = glowing
          .expand((m) => RegExp(r'(\w+): ').allMatches(m[1]!))
          .map((m) => m[1])
          .toSet();
      expect(muscles, hasLength(greaterThan(2)));
      expect(header['muscles'], containsAll(muscles));
    });

    test('$exercise: has a scene for every part of its text, and a place '
        'for every word', () async {
      final text = GuideText.fromJson(
        jsonDecode(await source('$exercise.json')) as Map<String, dynamic>,
      );
      final code = await source(movement(exercise));
      final points = code.substring(
        code.indexOf('points: {'),
        code.indexOf('// Marks drawn'),
      );
      final scenes = {
        for (final m in RegExp(
          r"^    '([\w-]+)': \{\n(.*?)^    \},",
          multiLine: true,
          dotAll: true,
        ).allMatches(code))
          m[1]!: m[2]!,
      };
      final parts = <GuidePart>[...text.steps, ...text.mistakes];
      expect(scenes.keys, [for (final part in parts) part.id]);
      for (final part in parts) {
        final labels = RegExp(
          r"(\w+): \{ to: '(\w+)'",
        ).allMatches(scenes[part.id]!);
        expect(
          labels.map((m) => m[1]).toSet(),
          part.labels.keys.toSet(),
          reason: part.id,
        );
        for (final label in labels) {
          expect(points, contains('${label[2]}: '), reason: part.id);
        }
        // Red is only for mistakes, and every mistake shows where it hurts.
        final scene = scenes[part.id]!,
            sore = RegExp(r"sore: (.*),").firstMatch(scene);
        expect(sore != null, part is GuideMistake, reason: part.id);
        if (sore == null) expect(scene, isNot(contains('hurting')));
        for (final place in RegExp(r"'(\w+)'").allMatches(sore?[1] ?? '')) {
          expect(points, contains('${place[1]}: '), reason: part.id);
        }
      }
    });
  }

  test('the screen behind the figure has its exact colour', () async {
    final hex = guideBackground.toARGB32().toRadixString(16).substring(2);
    expect(await source('figure.js'), contains('BACKGROUND = 0x$hex;'));
    expect(await source('android_page.html'), contains('background: #$hex'));
  });

  testWidgets('where it cannot be drawn, the app is told', (tester) async {
    final reasons = <String>[];
    await tester.pumpWidget(
      MaterialApp(
        home: GuideFigure(
          exercise: 'push-ups',
          scene: const GuideScene('line'),
          onReady: (_) => fail('nothing was drawn'),
          onRound: (_) => fail('nothing was drawn'),
          onFailed: reasons.add,
        ),
      ),
    );
    await tester.pump();
    expect(reasons, hasLength(1));
  });

  group('On Android', () {
    late List<MethodCall> toPhone;
    late List<String> told;
    late int viewId;

    Future<void> show(
      WidgetTester tester, {
      GuideScene scene = const GuideScene('line', {'tummy': 'Tummy tight'}),
      bool playing = true,
    }) async {
      await tester.pumpWidget(
        Directionality(
          textDirection: TextDirection.ltr,
          child: AndroidGuideFigure(
            figure: GuideFigure(
              exercise: 'push-ups',
              scene: scene,
              playing: playing,
              onReady: (moving) => told.add('ready $moving'),
              onRound: (id) => told.add('round $id'),
              onFailed: told.add,
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
    }

    Future<void> open(WidgetTester tester) async {
      toPhone = [];
      told = [];
      final messenger = tester.binding.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(SystemChannels.platform_views, (
        call,
      ) async {
        if (call.method != 'create') return null;
        viewId = (call.arguments as Map)['id'] as int;
        expect(call.arguments['viewType'], AndroidGuideFigure.viewType);
        messenger.setMockMethodCallHandler(
          AndroidGuideFigure.channelOf(viewId),
          (call) async {
            toPhone.add(call);
            return null;
          },
        );
        return 1;
      });
      addTearDown(
        () => messenger.setMockMethodCallHandler(
          SystemChannels.platform_views,
          null,
        ),
      );
      await show(tester);
    }

    /// What GuideFigureView.kt sends.
    Future<void> fromPhone(
      WidgetTester tester,
      String method, [
      Object? what,
    ]) => tester.binding.defaultBinaryMessenger.handlePlatformMessage(
      AndroidGuideFigure.channelOf(viewId).name,
      const StandardMethodCodec().encodeMethodCall(MethodCall(method, what)),
      (_) {},
    );

    testWidgets('asks the phone for the exercise and hears it is ready', (
      tester,
    ) async {
      await open(tester);
      expect(toPhone.single.method, 'start');
      expect(toPhone.single.arguments, {
        'exercise': 'push-ups',
        'scene': '{"id":"line","labels":{"tummy":"Tummy tight"}}',
      });
      expect(told, isEmpty);
      await fromPhone(tester, 'ready', true);
      await fromPhone(tester, 'round', 'line');
      expect(told, ['ready true', 'round line']);
    });

    testWidgets('tells the phone only what changed', (tester) async {
      await open(tester);
      toPhone.clear();
      await show(tester);
      expect(toPhone, isEmpty);
      await show(tester, playing: false);
      await show(tester, playing: false, scene: const GuideScene('push'));
      expect(
        [for (final call in toPhone) (call.method, call.arguments)],
        [('play', false), ('show', '{"id":"push","labels":{}}')],
      );
    });

    testWidgets('passes on why it could not be drawn', (tester) async {
      await open(tester);
      await fromPhone(tester, 'failed', 'the web view stopped');
      expect(told, ['the web view stopped']);
    });

    testWidgets('says nothing once it is closed', (tester) async {
      await open(tester);
      await tester.pumpWidget(const SizedBox());
      await fromPhone(tester, 'ready', true);
      expect(told, isEmpty);
    });
  });
}
