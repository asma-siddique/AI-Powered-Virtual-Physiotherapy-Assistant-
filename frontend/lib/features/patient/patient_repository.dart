import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/api/api_client.dart';
import '../exercises/exercise_models.dart';
import '../session/precheck.dart';
import '../session/repetitions.dart';
import '../session/session_records.dart';
import 'reminders.dart';

final patientRepositoryProvider = Provider<PatientRepository>(
  (ref) => PatientRepository(ref.watch(apiClientProvider)),
);

/// The plan currently assigned to the signed-in patient, or null.
final patientPlanProvider = FutureProvider.autoDispose<ExercisePlan?>(
  (ref) => ref.watch(patientRepositoryProvider).currentPlan(),
);

/// What the camera must show before a session with this exercise starts.
final precheckRequirementsProvider = FutureProvider.autoDispose
    .family<PrecheckRequirements, String>(
      (ref, itemId) =>
          ref.watch(patientRepositoryProvider).precheckRequirements(itemId),
    );

/// When the signed-in patient is reminded of their exercises.
final patientRemindersProvider = FutureProvider.autoDispose<ReminderSettings>(
  (ref) => ref.watch(patientRepositoryProvider).reminders(),
);

/// How far this device's clock is ahead of UTC, in minutes.
final deviceUtcOffsetProvider = Provider<int>(
  (ref) => DateTime.now().timeZoneOffset.inMinutes,
);

/// Every session the signed-in patient has finished, most recent first.
final patientSessionsProvider = FutureProvider.autoDispose<List<SessionBrief>>(
  (ref) => ref.watch(patientRepositoryProvider).sessions(),
);

/// The patient's history with filters (SCRUM-324): each filter is its own
/// request, so a new filter never shows what an earlier one found.
final patientHistoryProvider = FutureProvider.autoDispose
    .family<List<SessionBrief>, HistoryFilter>(
      (ref, filter) => ref
          .watch(patientRepositoryProvider)
          .sessions(
            exerciseId: filter.exerciseId,
            since: filter.since,
            until: filter.until,
          ),
    );

class PatientRepository {
  PatientRepository(this._api);

  final ApiClient _api;

  Future<ExercisePlan?> currentPlan() async {
    final json = await _api.get('/patient/plan');
    return json == null
        ? null
        : ExercisePlan.fromJson(json as Map<String, dynamic>);
  }

  Future<PrecheckRequirements> precheckRequirements(String itemId) async =>
      PrecheckRequirements.fromJson(
        await _api.get('/patient/plan/items/$itemId/precheck')
            as Map<String, dynamic>,
      );

  /// Starts a session. [evidence] is what the camera check measured; the
  /// server refuses to start unless it passes.
  Future<ExerciseSession> startSession({
    required String itemId,
    required Map<String, dynamic> evidence,
  }) async => ExerciseSession.fromJson(
    await _api.post(
          '/patient/sessions',
          body: {'plan_exercise_id': itemId, 'precheck': evidence},
        )
        as Map<String, dynamic>,
  );

  /// Stores one counted repetition of a session that is under way. Sending
  /// the same [repetition] again after a lost reply is safe: its key makes
  /// the server answer with the repetition it already stored.
  Future<RecordedRepetition> recordRepetition({
    required String sessionId,
    required RepetitionDraft repetition,
  }) async => RecordedRepetition.fromJson(
    await _api.post(
          '/patient/sessions/$sessionId/repetitions',
          body: repetition.toJson(),
        )
        as Map<String, dynamic>,
  );

  /// The session as the server holds it now: its totals, and its pause if it
  /// is paused.
  Future<ExerciseSession> session(String id) async => ExerciseSession.fromJson(
    await _api.get('/patient/sessions/$id') as Map<String, dynamic>,
  );

  /// Tells the server the patient has read the corrective message of the RED
  /// repetition that paused the session, which lets it carry on.
  Future<ExerciseSession> acknowledgePause({
    required String sessionId,
    required String repetitionId,
  }) async => ExerciseSession.fromJson(
    await _api.post(
          '/patient/sessions/$sessionId/acknowledge',
          body: {'repetition_id': repetitionId},
        )
        as Map<String, dynamic>,
  );

  /// Asks the server to pause the session because the camera has not seen
  /// the patient for [outOfViewMs] milliseconds. The server decides: when it
  /// is not long enough yet, or the patient is resting between sets, it
  /// answers `pause_not_due` (an [ApiException]) and the session carries on.
  Future<ExerciseSession> pauseOutOfView({
    required String sessionId,
    required int outOfViewMs,
  }) async => ExerciseSession.fromJson(
    await _api.post(
          '/patient/sessions/$sessionId/pauses',
          body: {
            'reason': SessionPause.outOfView,
            'out_of_view_ms': outOfViewMs,
          },
        )
        as Map<String, dynamic>,
  );

  /// Ends an out-of-view pause because the patient is back in position. The
  /// pause stays on record for the physiotherapist.
  Future<ExerciseSession> resumePause({
    required String sessionId,
    required String pauseId,
  }) async => ExerciseSession.fromJson(
    await _api.post('/patient/sessions/$sessionId/pauses/$pauseId/resume')
        as Map<String, dynamic>,
  );

  /// The patient's finished sessions, most recent first, optionally for one
  /// exercise and for sessions started from [since] and before [until].
  Future<List<SessionBrief>> sessions({
    String? exerciseId,
    DateTime? since,
    DateTime? until,
  }) async {
    final query = {
      'exercise_id': ?exerciseId,
      'since': ?since?.toUtc().toIso8601String(),
      'until': ?until?.toUtc().toIso8601String(),
    };
    final path = Uri(
      path: '/patient/sessions',
      queryParameters: query.isEmpty ? null : query,
    );
    return [
      for (final item in await _api.get('$path') as List<dynamic>)
        SessionBrief.fromJson(item as Map<String, dynamic>),
    ];
  }

  /// One of the patient's sessions with every repetition in it.
  Future<SessionDetail> sessionDetail(String id) async =>
      SessionDetail.fromJson(
        await _api.get('/patient/sessions/$id/detail') as Map<String, dynamic>,
      );

  Future<ReminderSettings> reminders() async => ReminderSettings.fromJson(
    await _api.get('/patient/reminders') as Map<String, dynamic>,
  );

  /// Changes only what is given: whether reminders are on, their time on the
  /// patient's clock ("18:00"), or how far that clock is ahead of UTC.
  Future<ReminderSettings> saveReminders({
    bool? enabled,
    String? time,
    int? utcOffsetMinutes,
  }) async => ReminderSettings.fromJson(
    await _api.put(
          '/patient/reminders',
          body: {
            'enabled': ?enabled,
            'time': ?time,
            'utc_offset_minutes': ?utcOffsetMinutes,
          },
        )
        as Map<String, dynamic>,
  );

  /// Stores the optional pain rating before or after a session. A null
  /// [score] takes an earlier answer back; a null [note] leaves the note as
  /// it is.
  Future<SessionDetail> logPain({
    required String sessionId,
    required String moment,
    int? score,
    String? note,
  }) async => SessionDetail.fromJson(
    await _api.put(
          '/patient/sessions/$sessionId/pain',
          body: {'moment': moment, 'score': score, 'note': ?note},
        )
        as Map<String, dynamic>,
  );

  /// Ends the session, with how many milliseconds each repetition's
  /// feedback took to appear on screen (US 3.4), when they were measured.
  Future<ExerciseSession> endSession(
    String id, {
    List<int> feedbackMs = const [],
  }) async => ExerciseSession.fromJson(
    await _api.post(
          '/patient/sessions/$id/end',
          body: feedbackMs.isEmpty ? null : {'feedback_ms': feedbackMs},
        )
        as Map<String, dynamic>,
  );
}
