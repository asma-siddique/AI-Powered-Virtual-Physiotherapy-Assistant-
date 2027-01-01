import 'dart:convert';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:physioai/features/guide/guide_text.dart';

import '../tool/guide_review_page.dart';

/// Checks the words of every guide, and that a mistake in a text file is
/// caught here rather than by a patient.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  for (final exercise in writtenGuides) {
    group(exercise, () {
      late GuideText text;
      late List<GuidePart> parts;
      setUp(() {
        text = readText(exercise);
        parts = [...text.steps, ...text.mistakes];
      });

      test('is packed in the app under its own name', () async {
        final packed = await rootBundle.loadString(
          'assets/guide/$exercise.json',
        );
        expect(GuideText.fromJson(jsonDecode(packed)).exercise, exercise);
      });

      test('has steps and at least two common mistakes', () {
        expect(text.steps.length, greaterThanOrEqualTo(3));
        expect(text.mistakes.length, greaterThanOrEqualTo(2));
        final ids = parts.map((part) => part.id);
        expect(ids.toSet(), hasLength(ids.length), reason: 'ids repeat');
      });

      test('every mistake shows what is wrong and what is right', () {
        for (final mistake in text.mistakes) {
          expect(mistake.labels.keys, containsAll(['wrong', 'right']));
        }
      });

      test('is short and in whole sentences', () {
        for (final part in parts) {
          expect(part.title.length, lessThanOrEqualTo(30), reason: part.id);
          expect(part.text.length, lessThanOrEqualTo(150), reason: part.id);
          expect(part.text, endsWith('.'), reason: part.id);
          for (final sentence in part.text.split(RegExp(r'[.:] '))) {
            final words = sentence.split(' ').length;
            expect(words, lessThanOrEqualTo(15), reason: sentence);
          }
          for (final label in part.labels.values) {
            expect(label.length, lessThanOrEqualTo(30), reason: label);
          }
        }
      });

      test('tells the patient when to stop', () {
        expect(text.finishText.toLowerCase(), contains('stop'));
        expect(text.finishText.toLowerCase(), contains('pain'));
      });

      test('is not approved while a question is still open', () {
        if (text.approval.approved) expect(text.questions, isEmpty);
      });

      test('the physiotherapist\'s page has the same words', () {
        final page = reviewFile(
          exercise,
        ).readAsStringSync().replaceAll('\r\n', '\n');
        expect(
          page,
          reviewPage(text),
          reason: 'run: dart run tool/guide_review_page.dart',
        );
      });
    });
  }

  test('every guide waits for a physiotherapist', () {
    // Change this only together with a real approval in the text file.
    for (final exercise in writtenGuides) {
      expect(readText(exercise).approval.approved, isFalse, reason: exercise);
    }
  });

  test('a guide without a figure is not offered to patients', () {
    // The others join when their movements are built, one at a time.
    expect(guideExercises, ['push-ups', 'squats']);
    expect(writtenGuides.toSet(), hasLength(writtenGuides.length));
  });

  test('is read aloud with its hint', () {
    final text = readText('push-ups');
    expect(
      text.steps[1].spoken,
      'Make one straight line. Tighten your tummy and squeeze your buttocks. '
      'Your head, hips and heels should make one straight line. '
      'Feel it in: tummy and buttocks',
    );
    expect(text.steps.first.hint, isNull);
    expect(text.mistakes.first.spoken, startsWith('Mistake: Hips dropping. '));
    expect(text.mistakes.first.spoken, contains('Fix it: Tighten'));
  });

  group('A mistake in a text file is caught:', () {
    void refused(String what, void Function(Map<String, dynamic>) spoil) =>
        test(what, () {
          final json =
              jsonDecode(textFile('push-ups').readAsStringSync())
                  as Map<String, dynamic>;
          spoil(json);
          expect(() => GuideText.fromJson(json), throwsFormatException);
        });

    refused('a missing fix', (g) => g['mistakes'][0].remove('fix'));
    refused('empty words', (g) => g['steps'][0]['text'] = ' ');
    refused('a misspelt name', (g) => g['steps'][0]['feal'] = 'chest');
    refused('no steps', (g) => g['steps'] = <dynamic>[]);
    refused(
      'an approval without a name',
      (g) => g['approval'] = {'status': 'approved', 'on': '2027-01-31'},
    );
    refused(
      'an approval without a real date',
      (g) => g['approval'] = {
        'status': 'approved',
        'by': 'A physiotherapist',
        'on': 'soon',
      },
    );
  });
}
