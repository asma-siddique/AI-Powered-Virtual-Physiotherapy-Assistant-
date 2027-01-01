// Makes the pages a physiotherapist reviews the guides' words on, one for
// each exercise. From frontend/, after changing assets/guide/<exercise>.json:
//
//   dart run tool/guide_review_page.dart
//
// The pages are in docs/guide-review/. They open in any browser, need no
// internet and can be printed. Never change a page by hand.
import 'dart:convert';
import 'dart:io';

import 'package:physioai/features/guide/guide_text.dart';

/// Every guide whose words are written. The app offers only [guideExercises]:
/// an exercise joins those once its figure can show the movement.
const writtenGuides = [
  ...guideExercises,
  'squats',
  'leg-lunge',
  'arm-abduction',
  'leg-abduction',
];

File textFile(String exercise) => File('assets/guide/$exercise.json');
File reviewFile(String exercise) => File('../docs/guide-review/$exercise.html');

GuideText readText(String exercise) => GuideText.fromJson(
  jsonDecode(textFile(exercise).readAsStringSync()) as Map<String, dynamic>,
);

void main() {
  for (final exercise in writtenGuides) {
    final page = reviewFile(exercise);
    page.parent.createSync(recursive: true);
    page.writeAsStringSync(reviewPage(readText(exercise)));
    stdout.writeln(page.path);
  }
}

String _safe(String text) => const HtmlEscape().convert(text);

const _answer =
    '<p class="answer"><span>☐ Correct</span><span>☐ Change to:</span></p>';

String _part(String heading, GuidePart part) =>
    '''
<section>
<h3>$heading: ${_safe(part.title)}</h3>
<p>${_safe(part.text)}</p>
${part.hint == null ? '' : '<p><strong>${_safe(part.hint!)}</strong></p>\n'}<p class="small">Camera: ${_safe(part.view)}. Words on the picture: ${part.labels.values.map((label) => '“${_safe(label)}”').join(', ')}.</p>
$_answer
</section>
''';

/// The page for [text]. The same words always give the same page.
String reviewPage(GuideText text) {
  final approval = text.approval;
  final status = approval.approved
      ? 'Approved by ${_safe(approval.by!)} on ${_safe(approval.on!)}.'
      : 'Awaiting physiotherapist approval. This is sample wording.';
  final questions = [
    for (final (i, question) in text.questions.indexed)
      '<section>\n<h3>Question ${i + 1}</h3>\n<p>${_safe(question)}</p>\n'
          '<p class="answer"><span>Answer:</span></p>\n</section>\n',
  ].join();
  return '''
<!DOCTYPE html>
<!-- Made by frontend/tool/guide_review_page.dart. Do not change it by hand. -->
<html lang="en">
<head>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width,initial-scale=1">
<title>${_safe(text.title)}: guide wording for review</title>
<style>
body { font: 17px/1.5 system-ui, sans-serif; color: #17232d; max-width: 44rem; margin: 0 auto; padding: 24px 16px }
h1 { font-size: 28px; line-height: 1.2; margin: 0 0 8px }
h2 { font-size: 21px; margin: 36px 0 8px }
h3 { font-size: 17px; margin: 0 0 4px }
p { margin: 0 0 8px }
section { border-top: 1px solid #c9d3da; padding: 16px 0 8px; break-inside: avoid }
.status { font-weight: 600 }
.small { color: #4d5f6c; font-size: 15px }
.answer { display: flex; gap: 28px; min-height: 64px; color: #4d5f6c }
</style>
</head>
<body>
<h1>${_safe(text.title)}: guide wording for review</h1>
<p class="status">$status</p>
<p>Patients see and hear these words in the PhysioAI app while a 3D figure shows the movement. Please check that each part is correct, safe and easy to understand.</p>
${questions.isEmpty ? '' : '<h2>Please decide first</h2>\n$questions'}<h2>Steps</h2>
${[for (final (i, step) in text.steps.indexed) _part('Step ${i + 1}', step)].join()}<h2>Common mistakes</h2>
${[for (final (i, mistake) in text.mistakes.indexed) _part('Mistake ${i + 1}', mistake)].join()}<h2>At the end</h2>
<section>
<h3>${_safe(text.finishTitle)}</h3>
<p>${_safe(text.finishText)}</p>
$_answer
</section>
<h2>Is anything missing?</h2>
<section>
<p class="answer"><span>Another common mistake, or a safety warning:</span></p>
</section>
<h2>Reviewed by</h2>
<section>
<p class="answer"><span>Name:</span></p>
<p class="answer"><span>Date and signature:</span></p>
</section>
</body>
</html>
''';
}
