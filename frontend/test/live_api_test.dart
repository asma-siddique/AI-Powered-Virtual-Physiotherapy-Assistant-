// Runs the app's real repositories against a running PhysioAI API, to prove the
// client and server agree on every request and response used so far.
//
// Skipped by default. `tool/live_api_test.sh` starts a throwaway API with its
// own empty database and runs this against it.
@TestOn('vm')
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:physioai/core/api/api_client.dart';
import 'package:physioai/core/api/api_exception.dart';
import 'package:physioai/core/api/token_store.dart';
import 'package:physioai/features/admin/admin_repository.dart';
import 'package:physioai/features/account/account_repository.dart';
import 'package:physioai/features/admin/exercise_library_repository.dart';
import 'package:physioai/features/admin/scoring_models_repository.dart';
import 'package:physioai/features/admin/user_management_repository.dart';
import 'package:physioai/features/appointments/appointments_repository.dart';
import 'package:physioai/features/auth/auth_models.dart';
import 'package:physioai/features/auth/auth_repository.dart';
import 'package:physioai/features/consent/consent_repository.dart';
import 'package:physioai/features/exercises/exercise_models.dart';
import 'package:physioai/features/notifications/notifications_repository.dart';
import 'package:physioai/features/patient/patient_repository.dart';
import 'package:physioai/features/physio/physio_repository.dart';
import 'package:physioai/features/session/live_session.dart';
import 'package:physioai/features/session/precheck.dart';
import 'package:physioai/features/session/repetitions.dart';
import 'package:physioai/features/session/session_records.dart';

import 'live_session_test.dart' show armFrame, repFrames;

const _live = bool.fromEnvironment('LIVE_API');
const _baseUrl = String.fromEnvironment(
  'API_BASE_URL',
  defaultValue: 'http://localhost:8000/api/v1',
);
const _physioEmail = String.fromEnvironment('PHYSIO_EMAIL');
const _physioPassword = String.fromEnvironment('PHYSIO_PASSWORD');
const _adminEmail = String.fromEnvironment('ADMIN_EMAIL');
const _adminPassword = String.fromEnvironment('ADMIN_PASSWORD');

ApiClient _client() =>
    ApiClient(baseUrl: _baseUrl, tokens: InMemoryTokenStore());

void main() {
  test(
    'invite, register, sign in and role boundaries work against the live API',
    () async {
      // A physiotherapist signs in and generates an invite code.
      final physioApi = _client();
      final physioAuth = AuthRepository(physioApi);
      final physio = await physioAuth.signIn(
        identifier: _physioEmail,
        password: _physioPassword,
        role: UserRole.physiotherapist,
      );
      expect(physio.account.role, UserRole.physiotherapist);
      final physioRepo = PhysioRepository(physioApi);
      final invite = await physioRepo.createInviteCode();
      expect(invite.isActive, isTrue);
      expect(
        (await physioRepo.inviteCodes()).map((c) => c.code),
        contains(invite.code),
      );

      // Choosing the wrong role is refused exactly like a wrong password.
      await expectLater(
        AuthRepository(_client()).signIn(
          identifier: _physioEmail,
          password: _physioPassword,
          role: UserRole.admin,
        ),
        throwsA(
          isA<ApiException>().having(
            (e) => e.code,
            'code',
            'invalid_credentials',
          ),
        ),
      );

      // A new patient registers with that code and is linked to the physiotherapist.
      final patientApi = _client();
      final patientAuth = AuthRepository(patientApi);
      final email =
          'live-${DateTime.now().millisecondsSinceEpoch}@physioai.test';
      final patient = await patientAuth.register(
        fullName: 'Live Test Patient',
        identifier: email,
        password: 'Recover-2026',
        inviteCode: invite.code.toLowerCase(),
      );
      expect(patient.account.role, UserRole.patient);
      expect(patient.physiotherapist?.fullName, physio.account.fullName);
      expect((await patientAuth.restore())?.account.id, patient.account.id);

      // A new patient has not acknowledged the advisory; doing so is explicit,
      // tied to the wording they were shown, and remembered by the server.
      expect(patient.advisoryAcknowledged, isFalse);
      expect(physio.advisoryAcknowledged, isNull);
      final consent = ConsentRepository(patientApi);
      final advisory = await consent.status();
      expect(advisory.acknowledged, isFalse);
      expect(advisory.disclaimer.points, isNotEmpty);
      await expectLater(
        consent.acknowledge('1999-01'),
        throwsA(
          isA<ApiException>().having(
            (e) => e.code,
            'code',
            'disclaimer_outdated',
          ),
        ),
      );
      final acknowledged = await consent.acknowledge(
        advisory.disclaimer.version,
      );
      expect(acknowledged.acknowledged, isTrue);
      expect(acknowledged.acknowledgedAt, isNotNull);
      expect((await patientAuth.restore())?.advisoryAcknowledged, isTrue);

      // The code cannot be used a second time.
      await expectLater(
        AuthRepository(_client()).register(
          fullName: 'Second Person',
          identifier:
              'second-${DateTime.now().millisecondsSinceEpoch}@physioai.test',
          password: 'Recover-2026',
          inviteCode: invite.code,
        ),
        throwsA(
          isA<ApiException>().having((e) => e.code, 'code', 'invite_invalid'),
        ),
      );

      // The server, not the UI, keeps a patient out of physiotherapist data.
      await expectLater(
        PhysioRepository(patientApi).patients(),
        throwsA(
          isA<ApiException>().having((e) => e.statusCode, 'statusCode', 403),
        ),
      );

      // The physiotherapist builds a plan from the active library and the
      // patient sees it; a second plan archives the first instead of replacing it.
      final library = await physioRepo.activeExercises();
      expect(library.map((e) => e.name), containsAll(['Squats', 'Leg Lunge']));
      final squats = library.firstWhere((e) => e.name == 'Squats');
      final lunge = library.firstWhere((e) => e.name == 'Leg Lunge');
      final patientRepo = PatientRepository(patientApi);
      expect(await patientRepo.currentPlan(), isNull);
      final weekOne = await physioRepo.assignPlan(
        patientId: patient.account.id,
        name: 'Week 1',
        items: [
          PlanItemDraft(squats)
            ..sets = 2
            ..reps = 12
            ..note = 'Go slowly.',
        ],
      );
      final seen = await patientRepo.currentPlan();
      expect(seen?.id, weekOne.id);

      // Assigning the plan told the patient, and only the patient.
      final notices = NotificationsRepository(patientApi);
      var feed = await notices.feed();
      expect(feed.unreadCount, 1);
      expect(feed.items.single.kind, 'plan_assigned');
      expect(feed.items.single.link, '/patient/plan');
      expect(feed.items.single.body, contains('Week 1'));
      expect((await NotificationsRepository(physioApi).feed()).items, isEmpty);
      await notices.markRead(feed.items.single.id);
      expect((await notices.feed()).unreadCount, 0);
      expect(seen?.items.single.prescription, '2 sets × 12 reps');
      expect(seen?.items.single.note, 'Go slowly.');
      await physioRepo.assignPlan(
        patientId: patient.account.id,
        name: 'Week 2',
        items: [
          PlanItemDraft(squats),
          PlanItemDraft(lunge)..difficulty = Difficulty.easy,
        ],
      );
      feed = await notices.feed();
      expect(feed.unreadCount, 1);
      expect(feed.items.map((n) => n.isUnread), [true, false]);
      await notices.markAllRead();
      expect((await notices.feed()).unreadCount, 0);
      final current = await patientRepo.currentPlan();
      expect(current?.name, 'Week 2');
      expect(current?.items.map((i) => i.exercise.name), [
        'Squats',
        'Leg Lunge',
      ]);
      expect(current?.items.last.difficulty, Difficulty.easy);
      final plans = await physioRepo.plans(patient.account.id);
      expect(plans.map((p) => (p.name, p.isActive)), [
        ('Week 2', true),
        ('Week 1', false),
      ]);

      // Mid-plan the prescription is adjusted in place: the plan stays the
      // same one, the earlier values are kept, and the patient is told.
      final before = current!.items.first;
      final adjusted = await physioRepo.editPrescription(
        patientId: patient.account.id,
        planId: current.id,
        itemId: before.id,
        sets: before.sets + 1,
        reps: before.reps,
        restSeconds: 90,
        difficulty: Difficulty.hard,
        note: 'Pause at the bottom.',
      );
      expect(adjusted.id, current.id);
      expect(adjusted.items.first.revision, 2);
      expect(adjusted.items.first.updatedAt, isNotNull);
      expect(adjusted.items.last.wasEdited, isFalse);
      final nowSeen = (await patientRepo.currentPlan())!.items.first;
      expect((nowSeen.sets, nowSeen.restSeconds), (before.sets + 1, 90));
      expect(nowSeen.note, 'Pause at the bottom.');
      final edits = await physioRepo.prescriptionEdits(
        patientId: patient.account.id,
        planId: current.id,
      );
      expect(edits.single.exerciseName, 'Squats');
      expect(edits.single.editedBy.fullName, physio.account.fullName);
      expect(edits.single.changes.map((c) => c.field), [
        'sets',
        'rest_seconds',
        'difficulty',
        'note',
      ]);
      expect(edits.single.changes.first.description, 'Sets: 3 to 4');
      expect((await notices.feed()).items.first.kind, 'plan_updated');
      await expectLater(
        physioRepo.editPrescription(
          patientId: patient.account.id,
          planId: weekOne.id,
          itemId: weekOne.items.single.id,
          sets: 5,
          reps: 5,
          restSeconds: 60,
          difficulty: Difficulty.easy,
          note: '',
        ),
        throwsA(
          isA<ApiException>().having((e) => e.code, 'code', 'plan_archived'),
        ),
      );
      expect(await physioRepo.plans(patient.account.id), hasLength(2));

      // A session: the camera check is judged by the server from what was
      // measured, and the session keeps the prescription it started with.
      final squatsItem = nowSeen.id;
      final needs = await patientRepo.precheckRequirements(squatsItem);
      expect(needs.exercise.name, 'Squats');
      expect(
        needs.requiredLandmarks,
        containsAll(['left_hip', 'right_knee', 'left_ankle']),
      );
      expect(needs.requiredLandmarks, isNot(contains('left_wrist')));
      Map<String, dynamic> measured({
        double light = 0.6,
        double seen = 0.9,
        double facing = 0.7,
      }) => {
        'brightness': light,
        'held_ms': needs.holdMs + 100,
        'visibility': {for (final name in needs.requiredLandmarks) name: seen},
        'shoulder_ratio': facing,
      };
      expect(needs.cameraView, CameraView.front);
      for (final poor in [
        measured(light: 0.05),
        measured(seen: 0.2),
        measured(facing: 0.2), // side-on to an exercise that faces the camera
      ]) {
        await expectLater(
          patientRepo.startSession(itemId: squatsItem, evidence: poor),
          throwsA(
            isA<ApiException>().having(
              (e) => e.code,
              'code',
              'precheck_failed',
            ),
          ),
        );
      }
      final session = await patientRepo.startSession(
        itemId: squatsItem,
        evidence: measured(),
      );
      expect(session.status, 'active');
      await physioRepo.editPrescription(
        patientId: patient.account.id,
        planId: current.id,
        itemId: squatsItem,
        sets: 2,
        reps: 6,
        restSeconds: 90,
        difficulty: Difficulty.easy,
        note: '',
      );
      final finished = await patientRepo.endSession(session.id);
      expect(finished.status, 'completed');
      expect(finished.endedAt, isNotNull);
      await expectLater(
        patientRepo.startSession(
          itemId: weekOne.items.single.id,
          evidence: measured(),
        ),
        throwsA(isA<ApiException>().having((e) => e.statusCode, 'status', 404)),
      );

      // The physiotherapist now sees the patient and the redeemed code.
      expect(
        (await physioRepo.patients()).map((p) => p.id),
        contains(patient.account.id),
      );
      final redeemed = (await physioRepo.inviteCodes()).firstWhere(
        (c) => c.code == invite.code,
      );
      expect(redeemed.status, 'redeemed');
      expect(redeemed.redeemedBy?.fullName, 'Live Test Patient');

      // An admin sees the account and the audit trail of the registration.
      final adminApi = _client();
      await AuthRepository(adminApi).signIn(
        identifier: _adminEmail,
        password: _adminPassword,
        role: UserRole.admin,
      );
      final admin = AdminRepository(adminApi);
      final listed = (await UserManagementRepository(
        adminApi,
      ).users()).firstWhere((u) => u.id == patient.account.id);
      expect(listed.physiotherapist?.fullName, physio.account.fullName);
      expect(listed.lastSeenAt, isNotNull);
      expect(
        (await admin.auditLog()).map((e) => e.action),
        containsAll([
          'account.registered',
          'invite_code.created',
          'consent.acknowledged',
          'plan.prescription_edited',
          'session.started',
          'session.ended',
        ]),
      );

      // The admin's exercise library: thresholds are visible, a new exercise
      // starts switched off, an edit makes a new version, and physiotherapists
      // are only offered what is switched on.
      final exercises = ExerciseLibraryRepository(adminApi);
      final all = await exercises.all();
      expect(
        all.map((e) => e.name),
        containsAll([
          'Arm Abduction',
          'Leg Abduction',
          'Leg Lunge',
          'Push-ups',
          'Squats',
        ]),
      );
      expect(all.every((e) => e.checks.isNotEmpty), isTrue);
      final exerciseName = 'Live Test ${DateTime.now().millisecondsSinceEpoch}';
      Map<String, dynamic> fields({required double amber}) => {
        'name': exerciseName,
        'domain': 'Hip and gluteal rehabilitation',
        'body_area': 'hip',
        'primary_targets': 'Glutes, hamstrings',
        'target_joints': ['hip', 'knee'],
        'movement_pattern':
            'Lying on the back, the hips lift until the body is straight.',
        'instructions':
            'Lie on your back with your knees bent and lift your hips.',
        'checks': [
          {
            'key': 'hip_height',
            'label': 'Hip height',
            'measure': 'Hip angle short of a straight line',
            'unit': 'degrees',
            'info': 5.0,
            'amber': amber,
            'red': null,
            'corrective_message': 'Lift your hips a little higher.',
          },
        ],
      };
      final added = await exercises.create(fields(amber: 15));
      expect(added.isActive, isFalse);
      expect(added.version, 1);
      expect(added.checks.single.red, isNull);
      Future<Iterable<String>> offered() async =>
          (await physioRepo.activeExercises()).map((e) => e.name);
      expect(await offered(), isNot(contains(exerciseName)));

      final edited = await exercises.update(added.id, fields(amber: 12));
      expect(edited.version, 2);
      expect(edited.checks.single.amber, 12);
      await expectLater(
        exercises.update(added.id, fields(amber: 4)), // not above INFO
        throwsA(
          isA<ApiException>().having((e) => e.statusCode, 'statusCode', 422),
        ),
      );
      expect(
        (await exercises.setActive(added.id, active: true)).isActive,
        isTrue,
      );
      expect(await offered(), contains(exerciseName));
      expect(
        (await exercises.setActive(added.id, active: false)).isActive,
        isFalse,
      );
      expect(await offered(), isNot(contains(exerciseName)));
      await expectLater(
        ExerciseLibraryRepository(physioApi).all(),
        throwsA(
          isA<ApiException>().having((e) => e.statusCode, 'statusCode', 403),
        ),
      );
      expect(
        (await admin.auditLog()).map((e) => e.action),
        containsAll([
          'plan.assigned',
          'exercise_template.created',
          'exercise_template.updated',
          'exercise_template.deactivated',
        ]),
      );

      // Signing out ends the session on the server.
      await patientAuth.signOut();
      expect(await patientAuth.restore(), isNull);
    },
    skip: _live ? false : 'Needs a running API: see tool/live_api_test.sh',
    timeout: const Timeout(Duration(seconds: 60)),
  );

  test(
    'a session of Arm Abduction is counted from camera frames, judged, paused '
    'and summed up by the live API',
    () async {
      Matcher refusedWith(String code) =>
          throwsA(isA<ApiException>().having((e) => e.code, 'code', code));
      final stamp = DateTime.now().millisecondsSinceEpoch;

      // The thresholds learned from REHAB24-6 (migration 0017) leave Arm
      // Abduction with no check that can pause: none of its checks tells
      // incorrect from correct from the front. To exercise the safety pause
      // end to end, an admin gives trunk lean a RED for this test and puts
      // the thresholds back afterwards.
      final adminApi = _client();
      await AuthRepository(adminApi).signIn(
        identifier: _adminEmail,
        password: _adminPassword,
        role: UserRole.admin,
      );
      final library = ExerciseLibraryRepository(adminApi);
      final armTemplate = (await library.all()).firstWhere(
        (e) => e.name == 'Arm Abduction',
      );
      Map<String, dynamic> checkJson(
        SeverityCheck c, {
        double? red,
        bool? validated,
      }) => {
        'key': c.key,
        'label': c.label,
        'measure': c.measure,
        'unit': c.unit,
        'info': c.info,
        'amber': c.amber,
        'red': red ?? c.red,
        'corrective_message': c.correctiveMessage,
        'validated': validated ?? c.validated,
        'validation_note': validated == true
            ? 'Validated for the end-to-end test only; put back afterwards.'
            : c.validationNote,
      };
      final shippedChecks = [for (final c in armTemplate.checks) checkJson(c)];
      // Arm Abduction's checks are review-only (migration 0022): they would
      // say nothing to the patient. The test validates them for its run.
      expect(armTemplate.checks.every((c) => !c.validated), isTrue);
      await library.update(armTemplate.id, {
        'checks': [
          for (final c in armTemplate.checks)
            checkJson(
              c,
              red: c.key == 'trunk_lean' && c.red == null ? c.amber + 10 : null,
              validated: true,
            ),
        ],
      });
      addTearDown(
        () => library.update(armTemplate.id, {'checks': shippedChecks}),
      );

      // A physiotherapist prescribes Arm Abduction to a new patient.
      final physioApi = _client();
      await AuthRepository(physioApi).signIn(
        identifier: _physioEmail,
        password: _physioPassword,
        role: UserRole.physiotherapist,
      );
      final physioRepo = PhysioRepository(physioApi);
      final invite = await physioRepo.createInviteCode();
      final patientApi = _client();
      final patient = await AuthRepository(patientApi).register(
        fullName: 'Live Session Patient',
        identifier: 'session-$stamp@physioai.test',
        password: 'Recover-2026',
        inviteCode: invite.code,
      );
      final consent = ConsentRepository(patientApi);
      await consent.acknowledge((await consent.status()).disclaimer.version);
      final exercise = (await physioRepo.activeExercises()).firstWhere(
        (e) => e.slug == 'arm-abduction',
      );
      final assigned = await physioRepo.assignPlan(
        patientId: patient.account.id,
        name: 'Shoulder week 1',
        items: [
          PlanItemDraft(exercise)
            ..sets = 2
            ..reps = 3,
        ],
        // Every day except tomorrow, so the prescribed frequency is not
        // the default and today is still an exercise day.
        days: [
          for (var day = 0; day < 7; day++)
            if (day != (DateTime.now().weekday % 7)) day,
        ],
      );
      expect(assigned.days, hasLength(6));

      // Reminders (US 6.1): due now, on this device's clock. The server's
      // own scheduler has to notice and send it, linked to the exercise.
      final reminderApi = PatientRepository(patientApi);
      expect((await reminderApi.reminders()).utcOffsetMinutes, isNull);
      final wallClock = DateTime.now();
      String two(int n) => n.toString().padLeft(2, '0');
      final set = await reminderApi.saveReminders(
        time: '${two(wallClock.hour)}:${two(wallClock.minute)}',
        utcOffsetMinutes: wallClock.timeZoneOffset.inMinutes,
      );
      expect(set.enabled, isTrue);
      expect(set.days, assigned.days);
      final inbox = NotificationsRepository(patientApi);
      AppNotification? reminder;
      for (var tries = 0; tries < 30 && reminder == null; tries++) {
        await Future<void>.delayed(const Duration(milliseconds: 500));
        reminder = (await inbox.feed()).items
            .where((n) => n.kind == 'session_reminder')
            .firstOrNull;
      }
      expect(reminder, isNotNull, reason: 'the scheduler sent no reminder');
      expect(reminder!.title, 'Time for your exercises');
      expect(reminder.link, '/patient/session/${assigned.items.single.id}');
      // And only one, however many times the scheduler runs. The wait is
      // kept under five seconds: that is when the test server closes an idle
      // connection, and a request sent at that instant can be lost.
      await Future<void>.delayed(const Duration(seconds: 3));
      expect(
        (await inbox.feed()).items.where((n) => n.kind == 'session_reminder'),
        hasLength(1),
      );

      // The patient opens it: the camera check asks for the arms, because the
      // elbow check needs the wrists.
      final patientRepo = PatientRepository(patientApi);
      final item = (await patientRepo.currentPlan())!.items.single;
      final needs = await patientRepo.precheckRequirements(item.id);
      expect(needs.exercise.slug, 'arm-abduction');
      expect(
        needs.requiredLandmarks,
        containsAll(['left_shoulder', 'right_hip', 'left_wrist']),
      );
      final session = await patientRepo.startSession(
        itemId: item.id,
        evidence: {
          'brightness': 0.6,
          'held_ms': needs.holdMs + 100,
          'visibility': {for (final name in needs.requiredLandmarks) name: 0.9},
          'shoulder_ratio': needs.cameraView == CameraView.side ? 0.2 : 0.7,
        },
      );
      expect(session.status, 'active');
      expect(session.totals.repetitions, 0);
      final checks = {for (final check in session.checks) check.key: check};
      expect(checks.keys, containsAll(['trunk_lean', 'elbow_bend']));
      final trunk = checks['trunk_lean']!;
      final elbow = checks['elbow_bend']!;
      expect(trunk.red, isNotNull);

      // The same engine the screen uses, set up the way the screen sets it
      // up, fed with frames drawn at known angles.
      final engine = LiveSessionEngine(
        exerciseSlug: needs.exercise.slug,
        targetJoints: needs.exercise.targetJoints,
        checkKeys: [for (final check in session.checks) check.key],
        sets: needs.sets,
        repsPerSet: needs.reps,
        minVisibility: needs.minVisibility,
        aspectRatio: 4 / 3,
        // As the screen does: the session says which angles to send with
        // each repetition, so its first ones can become a reference.
        series: session.series,
      );
      expect(engine.canCount, isTrue);
      expect(session.series, isNotNull);
      var clock = 0.0;
      RepetitionDraft perform({double lean = 0, double bend = 0}) {
        final drafts = [
          for (final frame in repFrames(clock, lean: lean, elbow: bend))
            ?engine.add(frame, frame.timeMs),
        ];
        clock += 1000;
        return drafts.single;
      }

      Future<RecordedRepetition> store(RepetitionDraft draft) => patientRepo
          .recordRepetition(sessionId: session.id, repetition: draft);

      // Standing still is not a repetition.
      expect(engine.add(armFrame(clock), clock), isNull);

      // A clean repetition; sending it twice stores it once.
      final first = perform();
      final good = await store(first);
      expect((good.setNumber, good.repNumber), (1, 1));
      expect(good.tier, FeedbackTier.ok);
      expect(good.feedback, isEmpty);
      expect(good.unmeasured, isEmpty);
      expect(good.sessionStatus, 'active');
      expect((await store(first)).id, good.id);
      expect((await patientRepo.session(session.id)).totals.repetitions, 1);

      // Bent elbows, between the check's AMBER and anything worse: the
      // corrective message comes back and the session carries on.
      final bent = await store(perform(bend: elbow.amber + 5));
      expect(bent.tier, FeedbackTier.amber);
      expect(bent.feedback.single.check, 'elbow_bend');
      expect(bent.feedback.single.message, elbow.message);
      expect(bent.feedback.single.value, closeTo(elbow.amber + 5, 0.1));
      expect(bent.sessionStatus, 'active');
      expect(bent.pause, isNull);

      // Leaning past the RED threshold pauses the session.
      final leaning = await store(perform(lean: trunk.red! + 5));
      expect(leaning.tier, FeedbackTier.red);
      expect(leaning.sessionStatus, 'paused');
      expect(leaning.pause!.repetitionId, leaning.id);
      expect(leaning.pause!.check, 'trunk_lean');
      expect(leaning.pause!.message, trunk.message);

      // While it is paused nothing more is taken, whatever the app sends.
      final ignored = perform();
      await expectLater(store(ignored), refusedWith('session_paused'));
      final paused = await patientRepo.session(session.id);
      expect(paused.isPaused, isTrue);
      expect(paused.pause!.repetitionId, leaning.id);
      expect(paused.totals.repetitions, 3);
      engine.rewindToCount(paused.totals.repetitions);
      expect((engine.currentSet, engine.repsInSet), (2, 0));

      // Only acknowledging that repetition's message lets it continue.
      await expectLater(
        patientRepo.acknowledgePause(
          sessionId: session.id,
          repetitionId: good.id,
        ),
        refusedWith('wrong_repetition'),
      );
      final resumed = await patientRepo.acknowledgePause(
        sessionId: session.id,
        repetitionId: leaning.id,
      );
      expect(resumed.status, 'active');
      expect(resumed.pause, isNull);

      final after = await store(perform(lean: trunk.info + 1));
      expect((after.setNumber, after.repNumber), (2, 1));
      expect(after.tier, FeedbackTier.info);

      // The summary is what the server stored.
      final ended = await patientRepo.endSession(session.id);
      expect(ended.status, 'completed');
      final totals = ended.totals;
      expect(
        (totals.repetitions, totals.ok, totals.info, totals.amber, totals.red),
        (4, 1, 1, 1, 1),
      );
      await expectLater(store(perform()), refusedWith('session_not_active'));

      // What it came to (US 4.2): scored by the server, with nothing to
      // compare against yet.
      final summary = ended.summary!;
      expect(summary.formScore, 60); // (100 + 55 + 0 + 85) / 4
      expect(summary.scoredRepetitions, 4);
      expect(summary.scoringVersion, isNotEmpty);
      expect(summary.previous, isNull);
      expect(summary.trend, contains('first session'));

      // History (US 5.1): the session, its score and every repetition.
      final listed = await patientRepo.sessions();
      expect(listed.single.id, session.id);
      expect(
        (listed.single.formScore, listed.single.status),
        (60, 'completed'),
      );
      final hourAgo = DateTime.now().subtract(const Duration(hours: 1));
      expect(
        (await patientRepo.sessions(
          exerciseId: exercise.id,
          since: hourAgo,
        )).single.id,
        session.id,
      );
      expect(await patientRepo.sessions(until: hourAgo), isEmpty);
      final detail = await patientRepo.sessionDetail(session.id);
      expect(
        [for (final repetition in detail.repetitions) repetition.tier],
        [
          FeedbackTier.ok,
          FeedbackTier.amber,
          FeedbackTier.red,
          FeedbackTier.info,
        ],
      );
      expect(detail.repetitions[2].feedback.first.message, trunk.message);

      // A second session of the same exercise is compared with the first.
      final second = await patientRepo.startSession(
        itemId: item.id,
        evidence: {
          'brightness': 0.6,
          'held_ms': needs.holdMs + 100,
          'visibility': {for (final name in needs.requiredLandmarks) name: 0.9},
          'shoulder_ratio': needs.cameraView == CameraView.side ? 0.2 : 0.7,
        },
      );
      await patientRepo.recordRepetition(
        sessionId: second.id,
        repetition: RepetitionDraft(
          setNumber: 1,
          repNumber: 1,
          startedMs: 0,
          endedMs: 2000,
          measures: const {'trunk_lean': 1, 'elbow_bend': 2},
        ),
      );
      final next = (await patientRepo.endSession(second.id)).summary!;
      expect(next.formScore, 100);
      expect(next.previous!.id, session.id);
      expect(next.scoreChange, 40);
      expect(
        [for (final s in await patientRepo.sessions()) s.id],
        [second.id, session.id],
      );

      // The flagged queue (US 5.2): the RED put the first session in front
      // of the physiotherapist, who was told, and it stays until reviewed.
      final waiting = await physioRepo.flaggedSessions();
      final entry = waiting.singleWhere((e) => e.session.id == session.id);
      expect(entry.patient.fullName, 'Live Session Patient');
      expect(entry.reasons, ['Paused for safety']);
      expect(waiting.map((e) => e.session.id), isNot(contains(second.id)));
      expect(
        (await NotificationsRepository(
          physioApi,
        ).feed()).items.map((n) => n.kind),
        contains('session_flagged'),
      );
      expect((await physioRepo.session(session.id)).repetitions, hasLength(4));
      expect(
        (await physioRepo.patientSessions(patient.account.id)).map((s) => s.id),
        [second.id, session.id],
      );
      // The patient's own reference: the physiotherapist makes it from two
      // repetitions of the first session, and the next session is judged
      // against it.
      final supervised = await physioRepo.session(session.id);
      expect(supervised.referenceSupported, isTrue);
      final usable = [
        for (final r in supervised.repetitions)
          if (r.canBeReference && r.tier != FeedbackTier.red) r,
      ];
      expect(usable.length, greaterThanOrEqualTo(2));
      final red = supervised.repetitions.firstWhere(
        (r) => r.tier == FeedbackTier.red,
      );
      await expectLater(
        physioRepo.setReference(patient.account.id, [usable[0].id, red.id]),
        refusedWith('reference_red'),
      );
      final reference = await physioRepo.setReference(patient.account.id, [
        usable[0].id,
        usable[1].id,
      ]);
      expect(reference.exercise.id, exercise.id);
      expect(
        [for (final r in await physioRepo.references(patient.account.id)) r.id],
        [reference.id],
      );
      expect(
        (await physioRepo.session(
          session.id,
        )).repetitions.where((r) => r.inReference).map((r) => r.id),
        [usable[0].id, usable[1].id],
      );
      final judged = await patientRepo.startSession(
        itemId: item.id,
        evidence: {
          'brightness': 0.6,
          'held_ms': needs.holdMs + 100,
          'visibility': {for (final name in needs.requiredLandmarks) name: 0.9},
          'shoulder_ratio': needs.cameraView == CameraView.side ? 0.2 : 0.7,
        },
      );
      final again = LiveSessionEngine(
        exerciseSlug: needs.exercise.slug,
        targetJoints: needs.exercise.targetJoints,
        checkKeys: [for (final check in judged.checks) check.key],
        sets: needs.sets,
        repsPerSet: needs.reps,
        minVisibility: needs.minVisibility,
        aspectRatio: 4 / 3,
        series: judged.series,
      );
      final drafts = [
        for (final frame in repFrames(clock)) ?again.add(frame, frame.timeMs),
      ];
      clock += 1000;
      final clean = await patientRepo.recordRepetition(
        sessionId: judged.id,
        repetition: drafts.single,
      );
      expect(clean.judgedCorrect, isNotNull);
      final judgedSummary = (await patientRepo.endSession(judged.id)).summary!;
      expect(judgedSummary.scoringVersion, personalScoringVersion);
      final judgedDetail = await physioRepo.session(judged.id);
      expect(judgedDetail.judgedAgainstReference, isTrue);
      expect(judgedDetail.repetitions.single.referenceDistance, isNotNull);
      await physioRepo.retireReference(patient.account.id, reference.id);
      expect(await physioRepo.references(patient.account.id), isEmpty);

      final reviewed = await physioRepo.markSessionReviewed(session.id);
      expect(reviewed.isReviewed, isTrue);
      expect(
        (await physioRepo.flaggedSessions()).map((e) => e.session.id),
        isNot(contains(session.id)),
      );
      final done = await physioRepo.flaggedSessions(state: 'reviewed');
      expect(
        done.singleWhere((e) => e.session.id == session.id).reviewedBy,
        isNotNull,
      );
      // Pain, notes and the exported report (US 5.3).
      final rated = await patientRepo.logPain(
        sessionId: second.id,
        moment: 'after',
        score: 4,
        note: 'A little stiff afterwards.',
      );
      expect(
        (rated.painBefore, rated.painAfter, rated.patientNote),
        (null, 4, 'A little stiff afterwards.'),
      );
      final noted = await physioRepo.saveSessionNote(
        session.id,
        'Watch the trunk lean.',
      );
      expect(noted.clinicianNote, 'Watch the trunk lean.');
      expect(
        (await patientRepo.sessionDetail(session.id)).clinicianNote,
        'Watch the trunk lean.',
      );
      final file = await physioRepo.patientReport(
        patient.account.id,
        since: DateTime.now().subtract(const Duration(days: 7)),
        until: DateTime.now().add(const Duration(minutes: 1)),
      );
      expect(String.fromCharCodes(file.bytes.take(8)), '%PDF-1.4');
      expect(file.bytes.length, greaterThan(1500));
      expect(file.filename, matches(RegExp(r'^physioai-report-.+\.pdf$')));
      // A report is the physiotherapist's to export, nobody else's.
      await expectLater(
        PhysioRepository(patientApi).patientReport(
          patient.account.id,
          since: DateTime.now().subtract(const Duration(days: 7)),
          until: DateTime.now(),
        ),
        throwsA(isA<ApiException>().having((e) => e.statusCode, 'status', 403)),
      );

      // A session that was never flagged cannot be marked.
      await expectLater(
        physioRepo.markSessionReviewed(second.id),
        refusedWith('not_flagged'),
      );

      // Another patient cannot read or add to it.
      final otherApi = _client();
      await AuthRepository(otherApi).register(
        fullName: 'Someone Else',
        identifier: 'other-$stamp@physioai.test',
        password: 'Recover-2026',
        inviteCode: (await physioRepo.createInviteCode()).code,
      );
      final otherConsent = ConsentRepository(otherApi);
      await otherConsent.acknowledge(
        (await otherConsent.status()).disclaimer.version,
      );
      await expectLater(
        PatientRepository(otherApi).session(session.id),
        throwsA(isA<ApiException>().having((e) => e.statusCode, 'status', 404)),
      );

      // The pause and its acknowledgment are on the audit trail.
      expect(
        (await AdminRepository(adminApi).auditLog()).map((e) => e.action),
        containsAll([
          'session.paused',
          'session.pause_acknowledged',
          'session.reviewed',
          'session.pain_logged',
          'session.note_saved',
          'report.exported',
        ]),
      );
    },
    skip: _live ? false : 'Needs a running API: see tool/live_api_test.sh',
    timeout: const Timeout(Duration(seconds: 60)),
  );

  test(
    'account management, temporary passwords and devices work against the live API',
    () async {
      Matcher refusedWith(String code) =>
          throwsA(isA<ApiException>().having((e) => e.code, 'code', code));
      final stamp = DateTime.now().millisecondsSinceEpoch;

      final adminApi = _client();
      await AuthRepository(adminApi).signIn(
        identifier: _adminEmail,
        password: _adminPassword,
        role: UserRole.admin,
      );
      final users = UserManagementRepository(adminApi);
      final seededPhysio = (await users.users()).firstWhere(
        (u) => u.account.email == _physioEmail,
      );

      // An admin creates a physiotherapist, who must replace the temporary
      // password before anything else opens.
      final omarEmail = 'omar-$stamp@physioai.test';
      final issued = await users.create(
        fullName: 'Omar Farooq',
        identifier: omarEmail,
        role: UserRole.physiotherapist,
        licenceNumber: 'LIVE-$stamp',
      );
      expect(issued.user.mustChangePassword, isTrue);
      expect(issued.user.patientCount, 0);
      await expectLater(
        users.create(
          fullName: 'Someone Else',
          identifier: omarEmail,
          role: UserRole.admin,
        ),
        refusedWith('identifier_taken'),
      );

      final omarApi = _client();
      final omarAuth = AuthRepository(omarApi);
      final omar = await omarAuth.signIn(
        identifier: omarEmail,
        password: issued.temporaryPassword,
        role: UserRole.physiotherapist,
      );
      expect(omar.passwordChangeRequired, isTrue);
      await expectLater(
        PhysioRepository(omarApi).patients(),
        refusedWith('password_change_required'),
      );
      final omarAccount = AccountRepository(omarApi);
      await expectLater(
        omarAccount.changePassword(
          current: 'not-the-one-1',
          next: 'Chosen-2026',
        ),
        refusedWith('current_password_incorrect'),
      );
      final ready = await omarAccount.changePassword(
        current: issued.temporaryPassword,
        next: 'Chosen-2026',
      );
      expect(ready.passwordChangeRequired, isFalse);
      expect(await PhysioRepository(omarApi).patients(), isEmpty);

      // A patient created for him is on his roster at once.
      final marcus = await users.create(
        fullName: 'Marcus Johnson',
        identifier: 'marcus-$stamp@physioai.test',
        role: UserRole.patient,
        physiotherapistId: issued.user.id,
      );
      expect(marcus.user.physiotherapist?.fullName, 'Omar Farooq');
      expect((await PhysioRepository(omarApi).patients()).map((p) => p.id), [
        marcus.user.id,
      ]);

      // Devices: a second sign-in is listed, and signing it out ends it.
      final phoneApi = _client();
      final phoneAuth = AuthRepository(phoneApi);
      await phoneAuth.signIn(
        identifier: omarEmail,
        password: 'Chosen-2026',
        role: UserRole.physiotherapist,
      );
      final devices = await omarAccount.devices();
      expect(devices.map((d) => d.current), unorderedEquals([true, false]));
      expect(devices.every((d) => d.name.isNotEmpty), isTrue);
      await omarAccount.signOutDevice(devices.firstWhere((d) => !d.current).id);
      expect(await phoneAuth.restore(), isNull);
      expect((await omarAccount.devices()).single.current, isTrue);
      await phoneAuth.signIn(
        identifier: omarEmail,
        password: 'Chosen-2026',
        role: UserRole.physiotherapist,
      );
      expect(await omarAccount.signOutOtherDevices(), 1);

      // He cannot be made an admin while he has a patient; after the patient
      // is reassigned, both rosters change at once and the role can change.
      await expectLater(
        users.changeRole(issued.user.id, UserRole.admin),
        refusedWith('has_active_patients'),
      );
      final moved = await users.reassign(marcus.user.id, seededPhysio.id);
      expect(moved.physiotherapist?.id, seededPhysio.id);
      expect(await PhysioRepository(omarApi).patients(), isEmpty);
      final promoted = await users.changeRole(issued.user.id, UserRole.admin);
      expect(promoted.role, UserRole.admin);
      expect(await omarAuth.restore(), isNull); // signed out by the change
      await expectLater(
        AuthRepository(_client()).signIn(
          identifier: omarEmail,
          password: 'Chosen-2026',
          role: UserRole.physiotherapist,
        ),
        refusedWith('invalid_credentials'),
      );
      final omarAsAdmin = _client();
      await AuthRepository(omarAsAdmin).signIn(
        identifier: omarEmail,
        password: 'Chosen-2026',
        role: UserRole.admin,
      );
      expect(await UserManagementRepository(omarAsAdmin).users(), isNotEmpty);

      // Deactivating stops sign-in without saying why; reactivating restores it.
      final marcusEmail = marcus.user.account.email!;
      Future<SessionUser> marcusSignsIn(String password) =>
          AuthRepository(_client()).signIn(
            identifier: marcusEmail,
            password: password,
            role: UserRole.patient,
          );
      final off = await users.setActive(marcus.user.id, active: false);
      expect(off.isActive, isFalse);
      await expectLater(
        marcusSignsIn(marcus.temporaryPassword),
        refusedWith('invalid_credentials'),
      );
      final on = await users.setActive(marcus.user.id, active: true);
      expect(on.isActive, isTrue);

      // A reset issues a new temporary password and retires the old one.
      final reset = await users.resetPassword(marcus.user.id);
      expect(reset, isNot(marcus.temporaryPassword));
      await expectLater(
        marcusSignsIn(marcus.temporaryPassword),
        refusedWith('invalid_credentials'),
      );
      expect((await marcusSignsIn(reset)).passwordChangeRequired, isTrue);

      // An admin cannot remove their own access.
      final me = (await AuthRepository(adminApi).restore())!.account.id;
      await expectLater(
        users.setActive(me, active: false),
        refusedWith('own_account'),
      );

      final edited = await users.update(
        marcus.user.id,
        fullName: 'Marcus A. Johnson',
        email: marcusEmail,
        mobile: '',
      );
      expect(edited.fullName, 'Marcus A. Johnson');

      expect(
        (await AdminRepository(
          adminApi,
        ).auditLog(limit: 100)).map((e) => e.action),
        containsAll([
          'account.created',
          'account.password_changed',
          'auth.session_revoked',
          'patient.reassigned',
          'account.role_changed',
          'account.deactivated',
          'account.activated',
          'account.password_reset',
          'account.updated',
        ]),
      );
    },
    skip: _live ? false : 'Needs a running API: see tool/live_api_test.sh',
    timeout: const Timeout(Duration(seconds: 90)),
  );

  test(
    'the scoring model registry is read and guarded by the live API',
    () async {
      Matcher refusedWith(String code) =>
          throwsA(isA<ApiException>().having((e) => e.code, 'code', code));
      final adminApi = _client();
      await AuthRepository(adminApi).signIn(
        identifier: _adminEmail,
        password: _adminPassword,
        role: UserRole.admin,
      );
      final models = ScoringModelsRepository(adminApi);

      // Something always scores sessions, and exactly one thing does; beside
      // it, exactly one reference model judges patients with a reference
      // (migration 0024).
      final registry = await models.registry();
      expect(registry.current.version, registry.production);
      expect(
        registry.models.where((m) => m.isProduction && !m.isReference),
        hasLength(1),
      );
      expect(registry.referenceProduction, 'personal-2');
      expect(registry.currentReference!.kind, 'reference');
      expect(registry.models.map((m) => m.version), contains('rules-1'));

      // The validation data is counted, and only an admin can read it.
      final validation = await models.validationSummary();
      expect(validation.labelledRepetitions, greaterThanOrEqualTo(0));

      // Nothing that is not a complete, evaluated model gets in. These
      // leave nothing behind, so they are safe against any database.
      await expectLater(
        models.register({
          'record': {'model_version': 'not-a-model'},
          'splits': '{}',
          'weights_b64': '',
          'weights_sha256': 'a' * 64,
        }),
        refusedWith('record_incomplete'),
      );
      await expectLater(
        models.promote('no-such-model', 'Checking the gate.'),
        refusedWith('not_found'),
      );
      await expectLater(
        models.addEvaluation({
          'model_version': 'no-such-model',
          'eval_set': 'REHAB24-6:test:none:none',
          'metrics': {'agreement': 1.0, 'repetitions': 1},
        }),
        refusedWith('not_found'),
      );
      expect((await models.registry()).production, registry.production);

      // The registry belongs to admins only.
      final physioApi = _client();
      await AuthRepository(physioApi).signIn(
        identifier: _physioEmail,
        password: _physioPassword,
        role: UserRole.physiotherapist,
      );
      await expectLater(
        ScoringModelsRepository(physioApi).registry(),
        refusedWith('forbidden'),
      );
    },
    skip: _live ? false : 'Needs a running API: see tool/live_api_test.sh',
    timeout: const Timeout(Duration(seconds: 60)),
  );

  test(
    'a patient finds a clinic, asks for a visit, and both sides follow it',
    () async {
      Matcher refusedWith(String code) =>
          throwsA(isA<ApiException>().having((e) => e.code, 'code', code));

      final physioApi = _client();
      final physio = await AuthRepository(physioApi).signIn(
        identifier: _physioEmail,
        password: _physioPassword,
        role: UserRole.physiotherapist,
      );
      final invite = await PhysioRepository(physioApi).createInviteCode();
      final patientApi = _client();
      await AuthRepository(patientApi).register(
        fullName: 'Live Visit Patient',
        identifier:
            'visit-${DateTime.now().millisecondsSinceEpoch}@physioai.test',
        password: 'Recover-2026',
        inviteCode: invite.code,
      );
      final clinicSide = AppointmentsRepository(physioApi);
      final patientSide = AppointmentsRepository(patientApi);

      // Put back at the end, so an API that was already running keeps the
      // clinic it had.
      final before = await clinicSide.clinic();
      Clinic clinic({required bool offers}) => Clinic(
        offersInPerson: offers,
        clinicName: 'Live Clinic',
        address: '1 Test Road',
        city: 'Lahore',
        locality: 'Gulberg III',
        visitMinutes: 45,
        hours: [
          for (var day = 0; day < 7; day++)
            HoursWindow(weekday: day, start: '10:00', end: '18:00'),
        ],
        cities: before.cities,
        visitLengths: before.visitLengths,
      );

      try {
        await clinicSide.saveClinic(clinic(offers: false));
        expect((await patientSide.locality()).city, isNull);
        final place = await patientSide.saveLocality('Lahore', 'gulberg');
        expect(place.cities, contains('Karachi'));
        final off = await patientSide.search();
        expect(off.assigned?.id, physio.account.id);
        expect(off.assignedClinic, isNull);
        await expectLater(
          patientSide.slots(physio.account.id),
          refusedWith('clinic_unavailable'),
        );

        final open = await clinicSide.saveClinic(clinic(offers: true));
        expect((open.visitMinutes, open.hours.length), (45, 7));
        final found = (await patientSide.search()).assignedClinic!;
        expect(found.inLocality, isTrue);
        final days = await patientSide.slots(physio.account.id);
        final slot = days.first.slots.first;
        expect(clinicWhen(found.nextFree!), endsWith(slot.time));

        // Asked for, held, accepted, and called off.
        final asked = await patientSide.request(
          physio.account.id,
          slot,
          'My knee is swollen',
        );
        expect(asked.status, AppointmentStatus.pending);
        expect(asked.isOpen, isTrue);
        await expectLater(
          patientSide.request(physio.account.id, slot, null),
          refusedWith('time_taken'),
        );
        final seen = (await clinicSide.physioList()).firstWhere(
          (a) => a.id == asked.id,
        );
        expect((seen.reason, seen.assigned), ('My knee is swollen', true));
        final accepted = await clinicSide.accept(asked.id, 'Bring your X-ray');
        expect(accepted.status, AppointmentStatus.accepted);
        await expectLater(
          clinicSide.reject(asked.id, null),
          refusedWith('appointment_answered'),
        );
        final notices = await NotificationsRepository(patientApi).feed();
        expect(
          notices.items.map((n) => (n.kind, n.link)),
          contains(('appointment_answered', '/patient/appointments')),
        );
        final cancelled = await patientSide.patientCancel(asked.id, null);
        expect(cancelled.cancelledBy, 'patient');
        expect((await patientSide.patientList()).single.isOpen, isFalse);
      } finally {
        await clinicSide.saveClinic(before);
      }
    },
    skip: _live ? false : 'Needs a running API: see tool/live_api_test.sh',
    timeout: const Timeout(Duration(seconds: 90)),
  );
}
