// The screens that were placeholders: chat between a patient and their
// physiotherapist, patient feedback and its answers, a patient's own page for
// their physiotherapist, and the admin's view of the big-data stores.
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:physioai/features/auth/auth_models.dart';
import 'package:physioai/features/feedback/feedback_repository.dart';

import 'auth_flow_test.dart';
import 'plans_test.dart';
import 'progress_test.dart' hide main;
import 'staff_fakes.dart';

const janeRef = PersonRef(id: 'patient-jane', fullName: 'Jane Cooper');
const marcusRef = PersonRef(id: 'patient-marcus', fullName: 'Marcus Johnson');

Future<void> signedInAs(
  WidgetTester tester,
  UserRole role, {
  FakeChatRepository? chat,
  FakeFeedbackRepository? feedback,
  FakeInsightsRepository? insights,
  FakePhysioRepository? physio,
}) => pumpApp(
  tester,
  auth: FakeAuthRepository(
    saved: user(role, switch (role) {
      UserRole.patient => 'Jane Cooper',
      UserRole.physiotherapist => 'Dr. Sarah Malik',
      UserRole.admin => 'Ayesha Admin',
    }, physiotherapist: role == UserRole.patient ? 'Dr. Sarah Malik' : null),
  ),
  chat: chat,
  feedback: feedback,
  insights: insights,
  physio: physio,
);

Future<void> go(WidgetTester tester, String label) async {
  await tester.tap(find.text(label).first);
  await tester.pumpAndSettle();
}

void main() {
  group('chat', () {
    testWidgets('a patient reads and writes to their physiotherapist', (
      tester,
    ) async {
      final chat = FakeChatRepository();
      chat.patientMessages.add(chat.message('How is the knee?', mine: false));
      await signedInAs(tester, UserRole.patient, chat: chat);
      await go(tester, 'Chat');

      expect(find.text('Dr. Sarah Malik'), findsWidgets);
      expect(find.text('How is the knee?'), findsOneWidget);
      // Opening the conversation marks Sarah's message read.
      expect(chat.patientReads, 1);

      await tester.enterText(find.byKey(const Key('chat-input')), 'Better');
      await tester.tap(find.byKey(const Key('chat-send')));
      await tester.pumpAndSettle();

      expect(chat.patientMessages.last.body, 'Better');
      expect(find.text('Better'), findsOneWidget);
    });

    testWidgets('a patient without a physiotherapist is told why they '
        'cannot write', (tester) async {
      final chat = FakeChatRepository()..physiotherapist = null;
      await signedInAs(tester, UserRole.patient, chat: chat);
      await go(tester, 'Chat');

      expect(find.byKey(const Key('chat-no-partner')), findsOneWidget);
      expect(find.byKey(const Key('chat-input')), findsNothing);
    });

    testWidgets('a physiotherapist sees every patient, unread first, and '
        'answers one', (tester) async {
      final chat = FakeChatRepository()..patients.addAll([janeRef, marcusRef]);
      chat.threads[janeRef.id] = [
        chat.message('My knee hurts', mine: false, from: janeRef),
      ];
      await signedInAs(tester, UserRole.physiotherapist, chat: chat);
      await go(tester, 'Chat');

      expect(find.byKey(Key('unread-${janeRef.id}')), findsOneWidget);
      expect(find.text('No messages yet'), findsOneWidget); // Marcus

      await tester.tap(find.byKey(Key('conversation-${janeRef.id}')));
      await tester.pumpAndSettle();
      expect(find.text('My knee hurts'), findsWidgets);
      expect(chat.physioReads, [janeRef.id]);

      await tester.enterText(
        find.byKey(const Key('chat-input')),
        'Rest it today',
      );
      await tester.tap(find.byKey(const Key('chat-send')));
      await tester.pumpAndSettle();
      expect(chat.threads[janeRef.id]!.last.body, 'Rest it today');
    });
  });

  group('feedback', () {
    testWidgets('a patient sends feedback with a rating and reads the answer', (
      tester,
    ) async {
      final store = FakeFeedbackRepository()
        ..items.add(
          feedback(
            'old',
            'Squats are hard',
            category: FeedbackCategory.exercises,
            status: 'resolved',
            response: 'I lowered the reps.',
          ),
        );
      await signedInAs(tester, UserRole.patient, feedback: store);
      await go(tester, 'Feedback');

      expect(find.byKey(const Key('feedback-response-old')), findsOneWidget);
      Widget submit() =>
          tester.widget(find.byKey(const Key('feedback-submit')));
      expect((submit() as ButtonStyleButton).onPressed, isNull);

      await tester.tap(find.byKey(const Key('feedback-star-4')));
      await tester.enterText(
        find.byKey(const Key('feedback-message')),
        'The voice coach helps a lot',
      );
      await tester.pump();
      await tapKey(tester, 'feedback-submit');

      expect(store.submitted.single.message, 'The voice coach helps a lot');
      expect(store.submitted.single.rating, 4);
      expect(store.submitted.single.category, FeedbackCategory.app);
      expect(find.byKey(const Key('feedback-sent')), findsOneWidget);
    });

    testWidgets('feedback about a session needs the session chosen', (
      tester,
    ) async {
      await signedInAs(tester, UserRole.patient);
      await go(tester, 'Feedback');
      await tester.tap(find.byKey(const Key('feedback-category-session')));
      await tester.enterText(
        find.byKey(const Key('feedback-message')),
        'It stopped me',
      );
      await tester.pumpAndSettle();

      Widget submit() =>
          tester.widget(find.byKey(const Key('feedback-submit')));
      expect((submit() as ButtonStyleButton).onPressed, isNull);
    });

    testWidgets('a physiotherapist answers and resolves feedback', (
      tester,
    ) async {
      final store = FakeFeedbackRepository()
        ..items.add(feedback('f1', 'Too many reps'));
      await signedInAs(tester, UserRole.physiotherapist, feedback: store);
      await go(tester, 'Patient Feedback');

      expect(find.text('Too many reps'), findsOneWidget);
      await tapKey(tester, 'respond-f1');
      await tester.enterText(
        find.byKey(const Key('respond-text')),
        'Down to 8 from tomorrow.',
      );
      await tester.pump();
      await tapKey(tester, 'respond-send');

      expect(store.responses.single.admin, isFalse);
      expect(store.responses.single.resolve, isTrue);
      // Resolved, so it leaves the open list.
      expect(find.byKey(const Key('feedback-none')), findsOneWidget);
    });

    testWidgets('an admin reads every patient\'s feedback', (tester) async {
      final store = FakeFeedbackRepository()
        ..items.add(feedback('f1', 'Crashes on my phone'));
      await signedInAs(tester, UserRole.admin, feedback: store);
      await go(tester, 'Patient Feedback');

      expect(find.text('Crashes on my phone'), findsOneWidget);
      await tapKey(tester, 'respond-f1');
      await tester.enterText(find.byKey(const Key('respond-text')), 'Fixed');
      await tester.pump();
      await tapKey(tester, 'respond-send');
      expect(store.responses.single.admin, isTrue);
    });
  });

  group('a patient\'s page', () {
    FakePhysioRepository clinic() => FakePhysioRepository()
      ..roster.add(jane)
      ..sessionsByPatient[jane.id] = [
        past('s2', daysAgo: 1, score: 90),
        past('s1', daysAgo: 8, score: 70),
      ];

    testWidgets('opens from Patients with progress and sessions', (
      tester,
    ) async {
      await signedInAs(tester, UserRole.physiotherapist, physio: clinic());
      await go(tester, 'Patients');
      await tester.tap(find.byKey(Key('open-patient-${jane.id}')));
      await tester.pumpAndSettle();

      expect(find.byKey(const Key('patient-name')), findsOneWidget);
      expect(find.byKey(const Key('progress-chart')), findsOneWidget);

      await tester.tap(find.text('Sessions').last);
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('open-session-s2')), findsOneWidget);
    });

    testWidgets('insights say plainly when the stores are off', (tester) async {
      await signedInAs(tester, UserRole.physiotherapist, physio: clinic());
      await go(tester, 'Patients');
      await tester.tap(find.byKey(Key('open-patient-${jane.id}')));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Insights'));
      await tester.pumpAndSettle();

      expect(find.byKey(const Key('insight-off')), findsNWidgets(4));
    });

    testWidgets('insights show what each store worked out', (tester) async {
      final insights = FakeInsightsRepository()
        ..analyticsAnswer = {
          'sessions_30d': 3,
          'active_days_30d': 3,
          'adherence_30d': 0.1,
          'avg_score_30d': 86.7,
          'score_change': 46.7,
          'score_trend_per_week': 4.2,
          'weakest_check': {'check_key': 'knee_valgus', 'repetitions': 3},
          'as_of': '2026-11-29',
        }
        ..breakdownAnswer = {
          'exercises': <Object>[],
          'mistakes': [
            {
              'exercise': 'squats',
              'check': 'knee_valgus',
              'tier': 'amber',
              'repetitions': 2,
            },
          ],
        }
        ..recommendationsAnswer = {
          'from_similar_patients': [
            {
              'slug': 'wall-sit',
              'name': 'Wall Sit',
              'peers': 2,
              'peer_avg_score': 88.0,
              'checks': ['knee_valgus'],
            },
          ],
          'practise_your_checks': <Object>[],
        }
        ..archiveAnswer = [];
      await signedInAs(
        tester,
        UserRole.physiotherapist,
        physio: clinic(),
        insights: insights,
      );
      await go(tester, 'Patients');
      await tester.tap(find.byKey(Key('open-patient-${jane.id}')));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Insights'));
      await tester.pumpAndSettle();

      expect(find.text('86.7'), findsOneWidget);
      expect(find.text('10%'), findsOneWidget);
      expect(find.byKey(const Key('insight-weakest')), findsOneWidget);
      expect(find.text('Knee valgus · Squats'), findsOneWidget);
      expect(find.text('Wall Sit'), findsOneWidget);
      expect(find.text('No report has been exported yet.'), findsOneWidget);
    });
  });

  group('data stores', () {
    testWidgets('say how to switch them on when they are off', (tester) async {
      await signedInAs(tester, UserRole.admin);
      await go(tester, 'Data Stores');
      expect(find.byKey(const Key('stores-off')), findsOneWidget);
    });

    testWidgets('show each store and whether it answers', (tester) async {
      final insights = FakeInsightsRepository()
        ..status = {
          'enabled': true,
          'today': {'sessions_started': 4, 'active_patients': 2},
          'stores': [
            {
              'store': 'kv',
              'kind': 'Key-value store',
              'product': 'Redis',
              'ok': true,
              'detail': {'keys': 12},
              'writes': 30,
              'last_write_at': null,
              'last_error': null,
            },
            {
              'store': 'graph',
              'kind': 'Graph database',
              'product': 'Neo4j',
              'ok': false,
              'detail': null,
              'writes': 0,
              'last_write_at': null,
              'last_error': 'Connection refused',
            },
          ],
        };
      await signedInAs(tester, UserRole.admin, insights: insights);
      await go(tester, 'Data Stores');

      expect(find.byKey(const Key('store-kv')), findsOneWidget);
      expect(find.text('Answering'), findsOneWidget);
      expect(find.text('Not answering'), findsOneWidget);
      expect(find.text('Connection refused'), findsOneWidget);
      expect(find.text('Sessions started'), findsOneWidget);
    });
  });
}
