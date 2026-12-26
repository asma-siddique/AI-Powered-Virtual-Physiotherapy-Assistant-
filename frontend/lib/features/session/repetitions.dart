import 'dart:math';

final _random = Random.secure();

/// A key the app makes once for each repetition. Sending a repetition again
/// with the same key (after a lost reply) makes the server answer with the one
/// it already stored, so a retry can never count a repetition twice.
String newClientKey() {
  final bytes = List<int>.generate(16, (_) => _random.nextInt(256));
  // Version 4, variant 1, so the key is a well-formed random UUID.
  bytes[6] = (bytes[6] & 0x0f) | 0x40;
  bytes[8] = (bytes[8] & 0x3f) | 0x80;
  final hex = [
    for (final byte in bytes) byte.toRadixString(16).padLeft(2, '0'),
  ].join();
  return '${hex.substring(0, 8)}-${hex.substring(8, 12)}-'
      '${hex.substring(12, 16)}-${hex.substring(16, 20)}-${hex.substring(20)}';
}

/// How serious the feedback for a repetition is, from least to most. The
/// server decides this from what was measured and the thresholds the session
/// started with; the app never decides it.
enum FeedbackTier {
  ok,
  info,
  amber,
  red;

  static FeedbackTier fromApi(String? value) => switch (value) {
    'info' => info,
    'amber' => amber,
    'red' => red,
    _ => ok,
  };
}

/// One thing the session watches, with the thresholds this session is judged
/// against: its own copy, taken when it started.
class SessionCheck {
  const SessionCheck({
    required this.key,
    required this.label,
    required this.unit,
    required this.info,
    required this.amber,
    this.red,
    required this.message,
    this.validated = true,
    this.validationNote,
  });

  factory SessionCheck.fromJson(Map<String, dynamic> json) => SessionCheck(
    key: json['key'] as String,
    label: json['label'] as String,
    unit: json['unit'] as String? ?? 'degrees',
    info: (json['info'] as num).toDouble(),
    amber: (json['amber'] as num).toDouble(),
    red: (json['red'] as num?)?.toDouble(),
    message: json['corrective_message'] as String,
    validated: json['validated'] as bool? ?? true,
    validationNote: json['validation_note'] as String?,
  );

  final String key;
  final String label;
  final String unit;
  final double info;
  final double amber;

  /// Null for a check that is never a safety matter.
  final double? red;
  final String message;

  /// Only a validated check gives feedback or pauses a session. One that is
  /// not is measured and kept for the physiotherapist's review only.
  final bool validated;
  final String? validationNote;
}

/// How many repetitions a session holds, in all and by tier.
class SessionTotals {
  const SessionTotals({
    this.repetitions = 0,
    this.ok = 0,
    this.info = 0,
    this.amber = 0,
    this.red = 0,
  });

  factory SessionTotals.fromJson(Map<String, dynamic>? json) => SessionTotals(
    repetitions: json?['repetitions'] as int? ?? 0,
    ok: json?['ok'] as int? ?? 0,
    info: json?['info'] as int? ?? 0,
    amber: json?['amber'] as int? ?? 0,
    red: json?['red'] as int? ?? 0,
  );

  final int repetitions;
  final int ok;
  final int info;
  final int amber;
  final int red;
}

/// Why a session is paused: a RED repetition whose corrective message the
/// patient has to acknowledge before carrying on ([red]), or the patient
/// stayed out of the camera's view ([outOfView]), which ends when they are
/// back in position.
class SessionPause {
  const SessionPause({
    this.reason = red,
    this.repetitionId,
    this.check,
    this.pauseId,
    required this.message,
  });

  static const red = 'red';
  static const outOfView = 'out_of_view';

  static SessionPause? fromJson(Map<String, dynamic>? json) => json == null
      ? null
      : SessionPause(
          // An older server sends no reason: its only pauses were RED ones.
          reason: json['reason'] as String? ?? red,
          repetitionId: json['repetition_id'] as String?,
          check: json['check'] as String?,
          pauseId: json['pause_id'] as String?,
          message: json['message'] as String,
        );

  final String reason;

  /// The RED repetition to acknowledge, and its check. Null when the patient
  /// was out of view.
  final String? repetitionId;
  final String? check;

  /// The out-of-view pause to end when the patient is back. Null for RED.
  final String? pauseId;

  /// What the patient is told.
  final String message;

  bool get isOutOfView => reason == outOfView;
}

/// What one check found in a repetition, at INFO or above.
class RepetitionFeedback {
  const RepetitionFeedback({
    required this.check,
    required this.label,
    required this.tier,
    required this.value,
    required this.message,
  });

  factory RepetitionFeedback.fromJson(Map<String, dynamic> json) =>
      RepetitionFeedback(
        check: json['check'] as String,
        label: json['label'] as String,
        tier: FeedbackTier.fromApi(json['tier'] as String?),
        value: (json['value'] as num).toDouble(),
        message: json['message'] as String,
      );

  final String check;
  final String label;
  final FeedbackTier tier;
  final double value;
  final String message;
}

/// What the session's classifier needs measured in every frame of a
/// repetition (US 4.1). Set by the server only while a trained model is to
/// score the session; the rule needs nothing beyond the measures.
class SeriesSpec {
  const SeriesSpec({
    required this.joints,
    required this.checks,
    required this.channels,
    required this.maxFrames,
  });

  static SeriesSpec? fromJson(Map<String, dynamic>? json) => json == null
      ? null
      : SeriesSpec(
          joints: [for (final joint in json['joints'] as List) joint as String],
          checks: [for (final check in json['checks'] as List) check as String],
          channels: [
            for (final channel in json['channels'] as List) channel as String,
          ],
          maxFrames: json['max_frames'] as int,
        );

  /// The joints whose angle is measured on both sides.
  final List<String> joints;
  final List<String> checks;

  /// The order of one frame's values: `left_shoulder`, `right_shoulder`, ...
  /// then each check.
  final List<String> channels;

  /// The most frames of one repetition the server reads.
  final int maxFrames;
}

/// One repetition the app has counted and is about to store.
///
/// It carries what was measured, never a verdict: the server classifies the
/// repetition against the thresholds the session started with.
class RepetitionDraft {
  RepetitionDraft({
    required this.setNumber,
    required this.repNumber,
    required this.startedMs,
    required this.endedMs,
    Map<String, double?> measures = const {},
    this.frames,
    this.frameRate,
    String? clientKey,
  }) : measures = Map.unmodifiable(measures),
       clientKey = clientKey ?? newClientKey() {
    if (setNumber < 1 || repNumber < 1) {
      throw ArgumentError('Sets and repetitions are counted from 1.');
    }
    if (startedMs < 0 || endedMs < startedMs) {
      throw ArgumentError('A repetition cannot end before it starts.');
    }
    for (final entry in measures.entries) {
      if (entry.value != null && !entry.value!.isFinite) {
        throw ArgumentError('The measure "${entry.key}" is not a number.');
      }
    }
  }

  final String clientKey;

  /// Which set of the prescription this repetition belongs to, from 1.
  final int setNumber;

  /// Its place within that set, from 1.
  final int repNumber;

  /// When the movement began and ended, in milliseconds since the session
  /// started on this device.
  final int startedMs;
  final int endedMs;

  /// For each of the session's checks, by its key, the worst value seen
  /// during the repetition in that check's own unit; null when the body parts
  /// it needs were not clearly in view, so nothing is guessed.
  final Map<String, double?> measures;

  /// Only when the session asks for it ([SeriesSpec]): what was measured in
  /// each frame of the repetition, one value per channel, null where it could
  /// not be measured. The session's classifier reads it; it is not stored.
  final List<List<double?>>? frames;

  /// Frames a second the camera was tracked at during the repetition. The
  /// server does not judge one tracked too slowly (SCRUM-345).
  final double? frameRate;

  Map<String, dynamic> toJson() => {
    'client_key': clientKey,
    'set_number': setNumber,
    'rep_number': repNumber,
    'started_ms': startedMs,
    'ended_ms': endedMs,
    'measures': {
      for (final entry in measures.entries)
        entry.key: entry.value == null
            ? null
            : double.parse(entry.value!.toStringAsFixed(2)),
    },
    if (frames != null)
      'frames': [
        for (final frame in frames!)
          [
            for (final value in frame)
              value == null ? null : double.parse(value.toStringAsFixed(2)),
          ],
      ],
    if (frameRate != null)
      'frame_rate': double.parse(frameRate!.toStringAsFixed(1)),
  };
}

/// A repetition the server has stored, with how it classified it. Feedback
/// shown to the patient comes from here and nowhere else.
class RecordedRepetition {
  const RecordedRepetition({
    required this.id,
    required this.setNumber,
    required this.repNumber,
    required this.startedMs,
    required this.endedMs,
    this.tier = FeedbackTier.ok,
    this.feedback = const [],
    this.unmeasured = const [],
    this.sessionStatus = 'active',
    this.pause,
    this.judgedCorrect,
  });

  factory RecordedRepetition.fromJson(Map<String, dynamic> json) =>
      RecordedRepetition(
        id: json['id'] as String,
        setNumber: json['set_number'] as int,
        repNumber: json['rep_number'] as int,
        startedMs: json['started_ms'] as int,
        endedMs: json['ended_ms'] as int,
        tier: FeedbackTier.fromApi(json['tier'] as String?),
        feedback: [
          for (final item in json['feedback'] as List<dynamic>? ?? const [])
            RepetitionFeedback.fromJson(item as Map<String, dynamic>),
        ],
        unmeasured: [
          for (final key in json['unmeasured'] as List<dynamic>? ?? const [])
            key as String,
        ],
        sessionStatus: json['session_status'] as String? ?? 'active',
        pause: SessionPause.fromJson(json['pause'] as Map<String, dynamic>?),
        judgedCorrect: json['judged_correct'] as bool?,
      );

  final String id;
  final int setNumber;
  final int repNumber;
  final int startedMs;
  final int endedMs;

  /// The worst of the repetition's checks.
  final FeedbackTier tier;

  /// One entry for each check at INFO or above, worst first.
  final List<RepetitionFeedback> feedback;

  /// Checks that could not be measured in this repetition.
  final List<String> unmeasured;

  /// active | paused
  final String sessionStatus;

  /// Set when this repetition paused the session.
  final SessionPause? pause;

  /// What the session's classifier made of it; null when none judged it.
  final bool? judgedCorrect;
}
