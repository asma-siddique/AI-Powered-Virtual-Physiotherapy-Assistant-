// SCRUM-424, SCRUM-425, SCRUM-431: notification settings for every role,
// each switch saving on its own, a failed save going back to what is
// stored, security notices always on, and a device that refused alerts.
import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:physioai/core/alerts/desktop_alerts.dart';
import 'package:physioai/core/api/api_exception.dart';
import 'package:physioai/features/auth/auth_models.dart';
import 'package:physioai/features/notifications/notification_preferences.dart';

import 'auth_flow_test.dart';
import 'reminders_test.dart' show FakeAlerts;

Future<FakeNotificationPreferencesRepository> openSettings(
  WidgetTester tester, {
  UserRole role = UserRole.patient,
  FakeNotificationPreferencesRepository? preferences,
  AlertPermission permission = AlertPermission.granted,
}) async {
  final store = preferences ?? FakeNotificationPreferencesRepository();
  await pumpApp(
    tester,
    auth: FakeAuthRepository(saved: user(role, 'Sam Taylor')),
    preferences: store,
    alerts: FakeAlerts(permission),
  );
  // Through Account & Security, as a person would.
  await tester.tap(find.byKey(const Key('open-account')));
  await tester.pumpAndSettle();
  await tapKey(tester, 'open-notification-settings');
  return store;
}

bool switchOn(WidgetTester tester, String key) =>
    tester.widget<Switch>(find.byKey(Key(key))).value;

bool switchEnabled(WidgetTester tester, String key) =>
    tester.widget<Switch>(find.byKey(Key(key))).onChanged != null;

String status(WidgetTester tester, String kind) =>
    tester.widget<Text>(find.byKey(Key('pref-$kind-status'))).data!;

void main() {
  test('each role is offered only what it receives', () {
    final patient = {for (final k in kindsFor(UserRole.patient)) k.key};
    final physio = {for (final k in kindsFor(UserRole.physiotherapist)) k.key};
    final admin = {for (final k in kindsFor(UserRole.admin)) k.key};

    expect(patient, containsAll(['plan_updated', 'session_reminder']));
    expect(patient, isNot(contains('session_flagged')));
    expect(physio, containsAll(['session_flagged', 'patient_assigned']));
    expect(physio, isNot(contains('session_reminder')));
    expect(admin, contains('physiotherapist_applied'));
    expect(admin, isNot(contains('chat_message')));
    for (final role in UserRole.values) {
      expect({
        for (final k in kindsFor(role)) k.key,
      }, containsAll(['security_lockout', 'security_password_changed']));
    }
  });

  for (final role in UserRole.values) {
    testWidgets('renders for ${role.label.toLowerCase()}s', (tester) async {
      await openSettings(tester, role: role);

      for (final kind in kindsFor(role)) {
        expect(find.byKey(Key('pref-${kind.key}')), findsOneWidget);
      }
      for (final kind in notificationKinds) {
        if (!kind.roles.contains(role)) {
          expect(find.byKey(Key('pref-${kind.key}')), findsNothing);
        }
      }
    });
  }

  testWidgets('shows what is stored, and on for anything never chosen', (
    tester,
  ) async {
    await openSettings(
      tester,
      preferences: FakeNotificationPreferencesRepository()
        ..stored['plan_updated'] = const ChannelChoice(push: false),
    );

    expect(switchOn(tester, 'pref-plan_updated-in-app'), isTrue);
    expect(switchOn(tester, 'pref-plan_updated-push'), isFalse);
    expect(switchOn(tester, 'pref-session_reminder-push'), isTrue);
  });

  testWidgets('each switch saves on its own and says so', (tester) async {
    final store = await openSettings(tester);
    store.saveGate = Completer<void>();

    await tapKey(tester, 'pref-session_reminder-push');

    expect(status(tester, 'session_reminder'), 'Saving…');
    expect(switchOn(tester, 'pref-session_reminder-push'), isFalse);
    // Not touched again until this save is done.
    expect(switchEnabled(tester, 'pref-session_reminder-push'), isFalse);
    // Others are untouched and still usable.
    expect(switchEnabled(tester, 'pref-plan_updated-push'), isTrue);

    store.saveGate!.complete();
    await tester.pumpAndSettle();

    expect(status(tester, 'session_reminder'), 'Saved');
    expect(store.saves.single.kind, 'session_reminder');
    expect(store.saves.single.choice, const ChannelChoice(push: false));
    expect(store.stored['session_reminder'], const ChannelChoice(push: false));
  });

  testWidgets('a failed save puts the switch back to what is stored', (
    tester,
  ) async {
    final store = await openSettings(tester);
    store.saveFailure = ApiException.network;

    await tapKey(tester, 'pref-chat_message-in-app');

    expect(switchOn(tester, 'pref-chat_message-in-app'), isTrue);
    expect(status(tester, 'chat_message'), startsWith('Not saved: '));
    expect(store.stored, isEmpty);

    // And a second try that works.
    store.saveFailure = null;
    await tapKey(tester, 'pref-chat_message-in-app');
    expect(switchOn(tester, 'pref-chat_message-in-app'), isFalse);
    expect(status(tester, 'chat_message'), 'Saved');
  });

  testWidgets('security notices are always on, with the reason', (
    tester,
  ) async {
    final store = await openSettings(
      tester,
      // Even if something off were stored, they are shown and sent.
      preferences: FakeNotificationPreferencesRepository()
        ..stored['security_lockout'] = const ChannelChoice(
          inApp: false,
          push: false,
        ),
    );

    for (final kind in ['security_lockout', 'security_password_changed']) {
      expect(find.byKey(Key('locked-$kind')), findsOneWidget);
      expect(switchOn(tester, 'pref-$kind-in-app'), isTrue);
      expect(switchOn(tester, 'pref-$kind-push'), isTrue);
      expect(switchEnabled(tester, 'pref-$kind-in-app'), isFalse);
      expect(switchEnabled(tester, 'pref-$kind-push'), isFalse);
    }
    expect(find.textContaining('someone else may be using'), findsNWidgets(2));
    await tester.tap(find.byKey(const Key('pref-security_lockout-push')));
    await tester.pumpAndSettle();
    expect(store.saves, isEmpty);
  });

  group('Device alerts', () {
    testWidgets('refused: says how to allow them', (tester) async {
      await openSettings(tester, permission: AlertPermission.denied);

      expect(find.byKey(const Key('push-refused')), findsOneWidget);
      expect(find.byKey(const Key('push-allow')), findsNothing);
    });

    testWidgets('not asked yet: can be allowed from here', (tester) async {
      await openSettings(tester, permission: AlertPermission.undecided);

      await tapKey(tester, 'push-allow');

      expect(find.byKey(const Key('push-ask')), findsNothing);
      expect(find.byKey(const Key('push-refused')), findsNothing);
    });

    testWidgets('allowed: nothing to say', (tester) async {
      await openSettings(tester);

      expect(find.byKey(const Key('push-refused')), findsNothing);
      expect(find.byKey(const Key('push-ask')), findsNothing);
      expect(find.byKey(const Key('push-unsupported')), findsNothing);
    });

    testWidgets('a device that cannot show them says so', (tester) async {
      await openSettings(tester, permission: AlertPermission.unsupported);

      expect(find.byKey(const Key('push-unsupported')), findsOneWidget);
    });
  });

  testWidgets('before the server has the settings, says so plainly', (
    tester,
  ) async {
    await openSettings(
      tester,
      preferences: FakeNotificationPreferencesRepository()
        ..loadFailure = const ApiException(
          code: 'not_found',
          message: 'Not Found',
          statusCode: 404,
        ),
    );

    expect(find.byKey(const Key('preferences-unavailable')), findsOneWidget);
    expect(find.text('Not Found'), findsNothing);
  });

  testWidgets('any other failure to load can be tried again', (tester) async {
    final store = FakeNotificationPreferencesRepository()
      ..loadFailure = ApiException.network;
    await openSettings(tester, preferences: store);

    expect(find.text('Try again'), findsOneWidget);
    store.loadFailure = null;
    await tester.tap(find.text('Try again'));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('pref-plan_updated')), findsOneWidget);
  });
}
