/// The words of the exercise guides. Each exercise has one file,
/// assets/guide/`<exercise>`.json, which a physiotherapist reviews as a page
/// (tool/guide_review_page.dart).
library;

/// The exercises that have a guide, by their fixed short names.
const guideExercises = ['push-ups', 'squats'];

/// Shown with every guide until a physiotherapist has approved its words.
const awaitingApprovalNotice =
    'Sample wording. A physiotherapist still has to approve it.';

/// Everything one guide says.
class GuideText {
  const GuideText({
    required this.exercise,
    required this.title,
    required this.approval,
    required this.steps,
    required this.mistakes,
    required this.finishTitle,
    required this.finishText,
    required this.questions,
  });

  /// Throws a [FormatException] that says what is missing or misspelt.
  factory GuideText.fromJson(Map<String, dynamic> json) {
    final fields = _Fields(json, 'the guide');
    final finish = fields.group('finish');
    final text = GuideText(
      exercise: fields.text('exercise'),
      title: fields.text('title'),
      approval: GuideApproval._(fields.group('approval')),
      steps: [for (final step in fields.list('steps')) GuideStep._(step)],
      mistakes: [
        for (final mistake in fields.list('mistakes')) GuideMistake._(mistake),
      ],
      finishTitle: finish.text('title'),
      finishText: finish.text('text'),
      questions: fields.texts('questions'),
    );
    finish.done();
    fields.done();
    return text;
  }

  final String exercise;
  final String title;
  final GuideApproval approval;
  final List<GuideStep> steps;
  final List<GuideMistake> mistakes;

  /// After the last mistake.
  final String finishTitle;
  final String finishText;

  /// Still open for the physiotherapist. Never shown to a patient.
  final List<String> questions;
}

/// Whether a physiotherapist has approved the words, and who and when.
class GuideApproval {
  GuideApproval._(_Fields fields)
    : approved = switch (fields.text('status')) {
        'awaiting' => false,
        'approved' => true,
        final other => throw FormatException('unknown approval "$other"'),
      },
      by = fields.optional('by'),
      on = fields.optional('on') {
    fields.done();
    if (approved != (by != null) || approved != (on != null)) {
      throw const FormatException(
        'an approval says who ("by") and when ("on"); without one, neither',
      );
    }
    if (on != null && DateTime.tryParse(on!) == null) {
      throw FormatException('"$on" is not a date like 2027-01-31');
    }
  }

  final bool approved;
  final String? by;
  final String? on;
}

/// What a step and a mistake have in common.
sealed class GuidePart {
  GuidePart._(_Fields fields)
    : id = fields.text('id'),
      title = fields.text('title'),
      text = fields.text('text'),
      view = fields.text('view'),
      labels = fields.group('labels').allTexts();

  /// Ties the words to the movement the figure shows.
  final String id;
  final String title;
  final String text;

  /// Where the camera is, in words.
  final String view;

  /// The short words that point at the body, by the place they point at.
  final Map<String, String> labels;

  /// The line under [text], as it is shown.
  String? get hint;

  /// What is read aloud.
  String get spoken;
}

/// One step of doing the exercise well.
class GuideStep extends GuidePart {
  GuideStep._(_Fields fields)
    : feel = fields.optional('feel'),
      super._(fields) {
    fields.done();
  }

  /// Where the patient should feel the work, if anywhere in particular.
  final String? feel;

  @override
  String? get hint => feel == null ? null : 'Feel it in: $feel';

  @override
  String get spoken => [title, _open(text), ?hint].join('. ');
}

/// A common mistake and how to put it right.
class GuideMistake extends GuidePart {
  GuideMistake._(_Fields fields) : fix = fields.text('fix'), super._(fields) {
    fields.done();
  }

  final String fix;

  @override
  String get hint => 'Fix it: $fix';

  @override
  String get spoken => ['Mistake: $title', _open(text), hint].join('. ');
}

/// Without its full stop, for joining to what follows.
String _open(String text) =>
    text.endsWith('.') ? text.substring(0, text.length - 1) : text;

/// Reads one group of the file strictly, so that a missing or misspelt name
/// is found by the tests and not by a patient.
class _Fields {
  _Fields(this._json, this._where) : _unread = _json.keys.toSet();

  final Map<String, dynamic> _json;
  final String _where;
  final Set<String> _unread;

  Never _wrong(String name, String what) =>
      throw FormatException('"$name" of $_where $what');

  String _checked(String name, Object? value) {
    if (value is! String || value.trim().isEmpty) _wrong(name, 'has no text');
    return value;
  }

  String text(String name) {
    _unread.remove(name);
    return _checked(name, _json[name]);
  }

  String? optional(String name) => _json.containsKey(name) ? text(name) : null;

  List<String> texts(String name) {
    _unread.remove(name);
    final value = _json[name];
    if (value is! List) _wrong(name, 'is not a list');
    return [for (final one in value) _checked(name, one)];
  }

  _Fields group(String name) {
    _unread.remove(name);
    final value = _json[name];
    if (value is! Map<String, dynamic>) _wrong(name, 'is not a group');
    return _Fields(value, '"$name" in $_where');
  }

  List<_Fields> list(String name) {
    _unread.remove(name);
    final value = _json[name];
    if (value is! List || value.isEmpty) _wrong(name, 'is an empty list');
    return [
      for (final (i, one) in value.indexed)
        if (one is Map<String, dynamic>)
          _Fields(one, '$name number ${i + 1}')
        else
          _wrong(name, 'holds something else than groups'),
    ];
  }

  Map<String, String> allTexts() => {
    for (final name in _json.keys) name: text(name),
  };

  /// Nothing may be left over: it would be a misspelt name.
  void done() {
    if (_unread.isNotEmpty) _wrong(_unread.first, 'is not a known name');
  }
}
