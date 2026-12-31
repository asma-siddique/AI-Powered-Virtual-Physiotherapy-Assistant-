import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:physioai/features/guide/guide_figure.dart';
import 'package:physioai/features/guide/guide_figure_android.dart';

/// The figure itself is drawn in a browser, which these tests do not have.
/// They check what would silently break it: missing files, misspelt names
/// and anything fetched from the internet.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const ours = ['figure.js', 'rig.js', 'push_ups.js', 'android_page.html'];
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
    expect(found, {'three.min.js', 'rig.js', 'push_ups.js', 'figure.js'});
    for (final name in found) {
      expect(
        (await rootBundle.load('assets/guide/$name')).lengthInBytes,
        isPositive,
      );
    }
  });

  test('the push-up moves only bones and muscles the body has', () async {
    final file = await rootBundle.load('assets/guide/body.bin');
    final body = Uint8List.fromList(gzip.decode(Uint8List.sublistView(file)));
    final size = ByteData.sublistView(body).getUint32(8, Endian.little);
    final header = jsonDecode(utf8.decode(body.sublist(12, 12 + size))) as Map;
    final code = await source('push_ups.js');

    final limbs = RegExp(r"put\('(\w+)'").allMatches(code).map((m) => m[1]);
    expect({
      'pelvis',
      'chest',
      'head',
      for (final limb in limbs) ...['${limb}L', '${limb}R'],
    }, (header['bones'] as List).toSet());

    final working = RegExp(r'working: t => \(\{(.*)\}\)').firstMatch(code)![1]!;
    final muscles = RegExp(r'(\w+): ').allMatches(working).map((m) => m[1]);
    expect(muscles, isNotEmpty);
    expect(header['muscles'], containsAll(muscles));
  });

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
          onReady: () => fail('nothing was drawn'),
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
      await tester.pumpWidget(
        Directionality(
          textDirection: TextDirection.ltr,
          child: AndroidGuideFigure(
            exercise: 'push-ups',
            onReady: () => told.add('ready'),
            onFailed: told.add,
          ),
        ),
      );
      await tester.pumpAndSettle();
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
      expect(toPhone.single.arguments, {'exercise': 'push-ups'});
      expect(told, isEmpty);
      await fromPhone(tester, 'ready');
      expect(told, ['ready']);
    });

    testWidgets('passes on why it could not be drawn', (tester) async {
      await open(tester);
      await fromPhone(tester, 'failed', 'the web view stopped');
      expect(told, ['the web view stopped']);
    });

    testWidgets('says nothing once it is closed', (tester) async {
      await open(tester);
      await tester.pumpWidget(const SizedBox());
      await fromPhone(tester, 'ready');
      expect(told, isEmpty);
    });
  });
}
