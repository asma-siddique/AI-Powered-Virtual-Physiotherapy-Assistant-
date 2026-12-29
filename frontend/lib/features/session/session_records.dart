import '../auth/auth_models.dart';
import '../exercises/exercise_models.dart';
import 'repetitions.dart';

/// The session of the same exercise before this one, for the comparison.
class PreviousSession {
  const PreviousSession({
    required this.id,
    required this.endedAt,
    required this.repetitions,
    this.formScore,
    this.scoringVersion,
    this.comparable = true,
  });

  factory PreviousSession.fromJson(Map<String, dynamic> json) =>
      PreviousSession(
        id: json['id'] as String,
        endedAt: DateTime.parse(json['ended_at'] as String),
        repetitions: json['repetitions'] as int,
        formScore: json['form_score'] as int?,
        scoringVersion: json['scoring_version'] as String?,
        comparable: json['comparable'] as bool? ?? true,
      );

  final String id;
  final DateTime endedAt;
  final int repetitions;

  /// Null when that session had nothing to score.
  final int? formScore;

  /// What produced its score.
  final String? scoringVersion;

  /// Whether its score can be compared with this one: only when both were
  /// produced the same way (the same model, the same reference).
  final bool comparable;
}

/// What a finished session came to (US 4.2). The server builds it once the
/// session has ended, from repetitions it has already classified.
class SessionSummary {
  const SessionSummary({
    required this.durationSeconds,
    this.totals = const SessionTotals(),
    this.formScore,
    this.scoredRepetitions = 0,
    this.scoringVersion,
    this.referenceId,
    this.previous,
    this.scoreChange,
    this.comparisonNote,
  });

  static SessionSummary? fromJson(Map<String, dynamic>? json) => json == null
      ? null
      : SessionSummary(
          durationSeconds: json['duration_seconds'] as int,
          totals: SessionTotals.fromJson(
            json['totals'] as Map<String, dynamic>?,
          ),
          formScore: json['form_score'] as int?,
          scoredRepetitions: json['scored_repetitions'] as int? ?? 0,
          scoringVersion: json['scoring_version'] as String?,
          referenceId: json['reference_id'] as String?,
          previous: json['previous'] == null
              ? null
              : PreviousSession.fromJson(
                  json['previous'] as Map<String, dynamic>,
                ),
          scoreChange: json['score_change'] as int?,
          comparisonNote: json['comparison_note'] as String?,
        );

  final int durationSeconds;
  final SessionTotals totals;

  /// 0 to 100. Null, never 0, when no repetition could be scored.
  final int? formScore;
  final int scoredRepetitions;

  /// Which rule or model produced the score, and the patient's reference it
  /// was judged against, if any.
  final String? scoringVersion;
  final String? referenceId;
  final PreviousSession? previous;

  /// Which way the score was produced, as SessionBrief.scoredBy says it.
  String get scoredBy => '${scoringVersion ?? '-'}|${referenceId ?? '-'}';

  /// This score minus the previous one; null when either is missing or the
  /// two were scored differently.
  final int? scoreChange;

  /// Why the two are not compared, when they were scored differently.
  final String? comparisonNote;

  /// The comparison with the previous session, in the patient's words.
  String get trend {
    final before = previous;
    if (before == null) {
      return 'This is your first session of this exercise.';
    }
    final change = scoreChange;
    if (change == null && !before.comparable && formScore != null) {
      // A different model or reference scored it: a difference would show
      // the change of scorer, not progress.
      return 'Scored a different way from your last session, so the two '
          'are not compared.';
    }
    if (change == null) {
      return formScore == null
          ? 'There was nothing to score this time, so there is no comparison.'
          : 'Your last session had nothing to score, so there is no comparison.';
    }
    if (change == 0) {
      return 'The same as your last session (${before.formScore}).';
    }
    final points = change.abs() == 1 ? '1 point' : '${change.abs()} points';
    return change > 0
        ? 'Up $points from your last session (${before.formScore}).'
        : 'Down $points from your last session (${before.formScore}).';
  }
}

/// One session in a list: the patient's history (US 5.1) and the
/// physiotherapist's views (US 5.2).
class SessionBrief {
  const SessionBrief({
    required this.id,
    required this.status,
    required this.startedAt,
    this.endedAt,
    required this.exercise,
    required this.sets,
    required this.reps,
    required this.durationSeconds,
    this.totals = const SessionTotals(),
    this.formScore,
    this.scoringVersion,
    this.judgedAgainstReference = false,
    this.referenceId,
    this.flagReasons = const [],
    this.reviewedAt,
    this.painBefore,
    this.painAfter,
    this.hasNotes = false,
    this.slowTrackingRepetitions = 0,
  });

  factory SessionBrief.fromJson(Map<String, dynamic> json) => SessionBrief(
    id: json['id'] as String,
    status: json['status'] as String,
    startedAt: DateTime.parse(json['started_at'] as String),
    endedAt: DateTime.tryParse(json['ended_at'] as String? ?? ''),
    exercise: ExerciseBrief.fromJson(json['exercise'] as Map<String, dynamic>),
    sets: json['sets'] as int,
    reps: json['reps'] as int,
    durationSeconds: json['duration_seconds'] as int,
    totals: SessionTotals.fromJson(json['totals'] as Map<String, dynamic>?),
    formScore: json['form_score'] as int?,
    scoringVersion: json['scoring_version'] as String?,
    judgedAgainstReference: json['judged_against_reference'] as bool? ?? false,
    referenceId: json['reference_id'] as String?,
    flagReasons: [
      for (final reason in json['flag_reasons'] as List<dynamic>? ?? const [])
        reason as String,
    ],
    reviewedAt: DateTime.tryParse(json['reviewed_at'] as String? ?? ''),
    painBefore: json['pain_before'] as int?,
    painAfter: json['pain_after'] as int?,
    hasNotes: json['has_notes'] as bool? ?? false,
    slowTrackingRepetitions: json['slow_tracking_repetitions'] as int? ?? 0,
  );

  final String id;

  /// completed | abandoned; active | paused only in a physiotherapist's
  /// queue, for a session flagged while the patient is still in it.
  final String status;
  final DateTime startedAt;
  final DateTime? endedAt;
  final ExerciseBrief exercise;
  final int sets;
  final int reps;
  final int durationSeconds;
  final SessionTotals totals;

  /// Null when the session had nothing to score. Never shown as 0.
  final int? formScore;
  final String? scoringVersion;

  /// Judged against the patient's own reference rather than by the model
  /// that scores everyone else.
  final bool judgedAgainstReference;
  final String? referenceId;

  /// Which way the score was produced: two sessions are only compared when
  /// this is the same (the same model, the same reference).
  String get scoredBy => '${scoringVersion ?? '-'}|${referenceId ?? '-'}';

  /// red | low_score; empty when the session was not flagged.
  final List<String> flagReasons;
  final DateTime? reviewedAt;

  /// Pain before and after, 0 to 10. Null when the patient chose not to
  /// answer; never shown as 0.
  final int? painBefore;
  final int? painAfter;
  final bool hasNotes;

  /// Repetitions not judged because the camera was tracked too slowly, so
  /// the score covers only the rest.
  final int slowTrackingRepetitions;

  bool get isUnderWay => status == 'active' || status == 'paused';

  /// Left open (a closed tab, a lost connection) and closed by the server.
  bool get wasLeftOpen => status == 'abandoned';
  bool get isReviewed => reviewedAt != null;
}

/// One repetition of a stored session.
class RepetitionDetail {
  const RepetitionDetail({
    this.id = '',
    required this.setNumber,
    required this.repNumber,
    required this.startedMs,
    required this.endedMs,
    required this.tier,
    this.feedback = const [],
    this.unmeasured = const [],
    this.canBeReference = false,
    this.inReference = false,
    this.referenceDistance,
    this.judgedCorrect,
    this.classifierProbability,
    this.classifierCorrect,
    this.review = const [],
    this.label,
  });

  factory RepetitionDetail.fromJson(Map<String, dynamic> json) =>
      RepetitionDetail(
        id: json['id'] as String? ?? '',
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
        canBeReference: json['can_be_reference'] as bool? ?? false,
        inReference: json['in_reference'] as bool? ?? false,
        referenceDistance: (json['reference_distance'] as num?)?.toDouble(),
        judgedCorrect: json['judged_correct'] as bool?,
        classifierProbability: (json['classifier_probability'] as num?)
            ?.toDouble(),
        classifierCorrect: json['classifier_correct'] as bool?,
        review: [
          for (final item in json['review'] as List<dynamic>? ?? const [])
            ReviewObservation.fromJson(item as Map<String, dynamic>),
        ],
        label: json['label'] == null
            ? null
            : RepetitionLabel.fromJson(json['label'] as Map<String, dynamic>),
      );

  final String id;
  final int setNumber;
  final int repNumber;
  final int startedMs;
  final int endedMs;
  final FeedbackTier tier;
  final List<RepetitionFeedback> feedback;
  final List<String> unmeasured;

  /// Its joint angles were kept, so it can be part of the patient's reference.
  final bool canBeReference;

  /// It is part of the patient's current reference for this exercise.
  final bool inReference;

  /// How far it was from the reference it was judged against, in units of
  /// the patient's normal variation on each joint (backend app/personal.py).
  final double? referenceDistance;

  /// Whether the session's scorer judged it done correctly; null when none did.
  final bool? judgedCorrect;

  /// What the session's classifier made of it, whatever scored the session:
  /// beside a reference, a second opinion. Null when no classifier judged it.
  final double? classifierProbability;
  final bool? classifierCorrect;

  /// What the checks that are not validated yet would have said. Only ever
  /// sent to physiotherapists; the patient never saw it.
  final List<ReviewObservation> review;

  /// A physiotherapist's own label of it. Only ever sent to physiotherapists.
  final RepetitionLabel? label;
}

/// A physiotherapist's own judgment of a repetition they watched, kept beside
/// what the system said to validate the app on its own patients (backend
/// migration 0026). It never changes the repetition's tier or score.
class RepetitionLabel {
  const RepetitionLabel({
    required this.correct,
    this.tier,
    this.wrongChecks = const [],
    this.note,
    this.labelledBy = '',
    this.updatedAt,
  });

  factory RepetitionLabel.fromJson(Map<String, dynamic> json) =>
      RepetitionLabel(
        correct: json['correct'] as bool,
        tier: json['tier'] == null
            ? null
            : FeedbackTier.fromApi(json['tier'] as String),
        wrongChecks: [
          for (final key in json['wrong_checks'] as List<dynamic>? ?? const [])
            key as String,
        ],
        note: json['note'] as String?,
        labelledBy:
            (json['labelled_by'] as Map<String, dynamic>?)?['full_name']
                as String? ??
            '',
        updatedAt: DateTime.tryParse(json['updated_at'] as String? ?? ''),
      );

  final bool correct;

  /// The tier the physiotherapist would give it; null when not said.
  final FeedbackTier? tier;

  /// The checks they saw go wrong, by key.
  final List<String> wrongChecks;
  final String? note;
  final String labelledBy;
  final DateTime? updatedAt;

  Map<String, dynamic> toJson() => {
    'correct': correct,
    'tier': tier?.name,
    'wrong_checks': wrongChecks,
    'note': note,
  };
}

/// How quickly feedback appeared on the patient's screen after the movement
/// ended, as the app measured it (US 3.4: within 300 ms).
class FeedbackLatency {
  const FeedbackLatency({
    required this.count,
    required this.medianMs,
    required this.p95Ms,
    required this.maxMs,
    required this.withinTarget,
    this.targetMs = 300,
  });

  static FeedbackLatency? fromJson(Map<String, dynamic>? json) => json == null
      ? null
      : FeedbackLatency(
          count: json['count'] as int,
          medianMs: json['median_ms'] as int,
          p95Ms: json['p95_ms'] as int,
          maxMs: json['max_ms'] as int,
          withinTarget: (json['within_target'] as num).toDouble(),
          targetMs: json['target_ms'] as int? ?? 300,
        );

  final int count;
  final int medianMs;
  final int p95Ms;
  final int maxMs;

  /// The share of repetitions whose feedback appeared within the target.
  final double withinTarget;
  final int targetMs;

  String get sentence =>
      'Feedback appeared within $targetMs ms for '
      '${(withinTarget * 100).round()}% of $count timed repetitions '
      '(median $medianMs ms, 95% within $p95Ms ms).';
}

/// What a check that is not validated yet would have said about a
/// repetition (backend app/severity.py review). It gave the patient no
/// feedback and could not pause the session.
class ReviewObservation {
  const ReviewObservation({
    required this.check,
    required this.label,
    required this.wouldBe,
    required this.value,
    this.unit = 'degrees',
  });

  factory ReviewObservation.fromJson(Map<String, dynamic> json) =>
      ReviewObservation(
        check: json['check'] as String,
        label: json['label'] as String,
        wouldBe: FeedbackTier.fromApi(json['would_be'] as String?),
        value: (json['value'] as num).toDouble(),
        unit: json['unit'] as String? ?? 'degrees',
      );

  final String check;
  final String label;
  final FeedbackTier wouldBe;
  final double value;
  final String unit;
}

/// The reference model shipped with the app (backend migration 0024).
const personalScoringVersion = 'personal-2';

/// Everything about one session.
class SessionDetail extends SessionBrief {
  const SessionDetail({
    required super.id,
    required super.status,
    required super.startedAt,
    super.endedAt,
    required super.exercise,
    required super.sets,
    required super.reps,
    required super.durationSeconds,
    super.totals,
    super.formScore,
    super.scoringVersion,
    super.judgedAgainstReference,
    super.referenceId,
    super.flagReasons,
    super.reviewedAt,
    super.painBefore,
    super.painAfter,
    super.hasNotes,
    this.checks = const [],
    this.repetitions = const [],
    this.patientNote,
    this.clinicianNote,
    this.clinicianNoteAt,
    this.referenceSupported = false,
    this.classifierVersion,
    this.feedbackLatency,
    this.pauses = const [],
  });

  factory SessionDetail.fromJson(Map<String, dynamic> json) {
    final brief = SessionBrief.fromJson(json);
    return SessionDetail(
      id: brief.id,
      status: brief.status,
      startedAt: brief.startedAt,
      endedAt: brief.endedAt,
      exercise: brief.exercise,
      sets: brief.sets,
      reps: brief.reps,
      durationSeconds: brief.durationSeconds,
      totals: brief.totals,
      formScore: brief.formScore,
      scoringVersion: brief.scoringVersion,
      judgedAgainstReference: brief.judgedAgainstReference,
      referenceId: brief.referenceId,
      flagReasons: brief.flagReasons,
      reviewedAt: brief.reviewedAt,
      painBefore: brief.painBefore,
      painAfter: brief.painAfter,
      hasNotes: brief.hasNotes,
      patientNote: json['patient_note'] as String?,
      referenceSupported: json['reference_supported'] as bool? ?? false,
      classifierVersion: json['classifier_version'] as String?,
      feedbackLatency: FeedbackLatency.fromJson(
        json['feedback_latency'] as Map<String, dynamic>?,
      ),
      clinicianNote: json['clinician_note'] as String?,
      clinicianNoteAt: DateTime.tryParse(
        json['clinician_note_at'] as String? ?? '',
      ),
      checks: [
        for (final check in json['checks'] as List<dynamic>? ?? const [])
          SessionCheck.fromJson(check as Map<String, dynamic>),
      ],
      repetitions: [
        for (final item in json['repetitions'] as List<dynamic>? ?? const [])
          RepetitionDetail.fromJson(item as Map<String, dynamic>),
      ],
      // An older server sends none.
      pauses: [
        for (final item in json['pauses'] as List<dynamic>? ?? const [])
          PauseRecord.fromJson(item as Map<String, dynamic>),
      ],
    );
  }

  /// The thresholds the session was judged against.
  final List<SessionCheck> checks;

  /// In the order performed.
  final List<RepetitionDetail> repetitions;

  /// What the patient wrote after the session, if anything.
  final String? patientNote;

  /// The physiotherapist's own note on the session.
  final String? clinicianNote;
  final DateTime? clinicianNoteAt;

  /// The exercise can be judged against a patient's own reference.
  final bool referenceSupported;

  /// The production classifier when the session started: it judged every
  /// repetition beside whatever scored the session.
  final String? classifierVersion;

  /// How quickly feedback appeared, when the app measured it.
  final FeedbackLatency? feedbackLatency;

  /// Its pauses other than RED repetitions, in the order they happened.
  final List<PauseRecord> pauses;
}

/// A time a session paused for a reason other than a RED repetition: the
/// patient stayed out of the camera's view.
class PauseRecord {
  const PauseRecord({
    required this.id,
    required this.reason,
    required this.startedAt,
    this.outOfViewMs,
    this.endedAt,
    this.outcome,
  });

  factory PauseRecord.fromJson(Map<String, dynamic> json) => PauseRecord(
    id: json['id'] as String,
    reason: json['reason'] as String,
    startedAt: DateTime.parse(json['started_at'] as String),
    outOfViewMs: json['out_of_view_ms'] as int?,
    endedAt: DateTime.tryParse(json['ended_at'] as String? ?? ''),
    outcome: json['outcome'] as String?,
  );

  final String id;

  /// out_of_view
  final String reason;
  final DateTime startedAt;

  /// How long the app had not seen the patient when it asked to pause.
  final int? outOfViewMs;

  /// Both null while the session is still paused.
  final DateTime? endedAt;

  /// resumed: the patient came back into position; session_ended: the
  /// session ended first.
  final String? outcome;

  /// What happened, in the physiotherapist's words, timed from the start of
  /// [session].
  String describe(SessionBrief session) {
    final into = startedAt.difference(session.startedAt).inSeconds;
    final paused =
        'Paused out of view ${formatDuration(into < 0 ? 0 : into)} '
        'into the session';
    final ended = endedAt;
    if (ended == null) return '$paused; still paused.';
    final length = formatDuration(ended.difference(startedAt).inSeconds);
    return outcome == 'resumed'
        ? '$paused; back after $length.'
        : '$paused; the session ended $length later, before the patient '
              'came back.';
  }
}

/// A session in a physiotherapist's flagged queue (US 5.2).
class FlaggedSession {
  const FlaggedSession({
    required this.session,
    required this.patient,
    required this.flaggedAt,
    this.flagThreshold,
    this.reviewedBy,
  });

  factory FlaggedSession.fromJson(Map<String, dynamic> json) => FlaggedSession(
    session: SessionBrief.fromJson(json['session'] as Map<String, dynamic>),
    patient: PersonRef.fromJson(json['patient'] as Map<String, dynamic>),
    flaggedAt: DateTime.parse(json['flagged_at'] as String),
    flagThreshold: json['flag_threshold'] as int?,
    reviewedBy: json['reviewed_by'] == null
        ? null
        : PersonRef.fromJson(json['reviewed_by'] as Map<String, dynamic>),
  );

  final SessionBrief session;
  final PersonRef patient;
  final DateTime flaggedAt;

  /// The score threshold in force when it was flagged for a low score.
  final int? flagThreshold;
  final PersonRef? reviewedBy;

  /// Why it is in the queue, in the physiotherapist's words.
  List<String> get reasons => [
    if (session.flagReasons.contains('red')) 'Paused for safety',
    if (session.flagReasons.contains('low_score'))
      flagThreshold == null ? 'Low score' : 'Score below $flagThreshold',
  ];
}

/// "4 min 05 s", "32 seconds".
String formatDuration(int seconds) {
  final minutes = seconds ~/ 60;
  final rest = seconds % 60;
  if (minutes == 0) return rest == 1 ? '1 second' : '$rest seconds';
  return '$minutes min ${rest.toString().padLeft(2, '0')} s';
}

/// Which sessions a history shows: one exercise or all, and sessions
/// started from [since] and before [until] (SCRUM-324).
typedef HistoryFilter = ({
  String? exerciseId,
  DateTime? since,
  DateTime? until,
});

const HistoryFilter noHistoryFilter = (
  exerciseId: null,
  since: null,
  until: null,
);
