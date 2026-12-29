import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/api/api_client.dart';
import '../auth/auth_models.dart';

/// A kind of notification the server sends (backend app/notifications.py),
/// who receives it, and what it is in plain words (SCRUM-424).
class NotificationKind {
  const NotificationKind(
    this.key,
    this.title,
    this.description, {
    required this.roles,
    this.security = false,
  });

  /// The server's name for it.
  final String key;
  final String title;
  final String description;
  final Set<UserRole> roles;

  /// Always sent, whatever the settings: they tell someone their account
  /// may be in someone else's hands (SCRUM-425).
  final bool security;
}

const _everyone = {UserRole.patient, UserRole.physiotherapist, UserRole.admin};

/// Every kind, in the order they are listed. Who receives each is taken
/// from where the server sends it.
const notificationKinds = <NotificationKind>[
  NotificationKind(
    'plan_assigned',
    'New exercise plan',
    'Your physiotherapist has given you a plan.',
    roles: {UserRole.patient},
  ),
  NotificationKind(
    'plan_updated',
    'Plan changes',
    'An exercise in your plan was added, changed or removed.',
    roles: {UserRole.patient},
  ),
  NotificationKind(
    'session_reminder',
    'Session reminders',
    'On the days and at the time you chose for your reminders.',
    roles: {UserRole.patient},
  ),
  NotificationKind(
    'session_note',
    'Notes on your sessions',
    'Your physiotherapist wrote a note on one of your sessions.',
    roles: {UserRole.patient},
  ),
  NotificationKind(
    'physiotherapist_changed',
    'Change of physiotherapist',
    'You were assigned to a different physiotherapist.',
    roles: {UserRole.patient},
  ),
  NotificationKind(
    'session_flagged',
    'Flagged sessions',
    'A patient\'s session was paused for safety or scored low.',
    roles: {UserRole.physiotherapist},
  ),
  NotificationKind(
    'patient_assigned',
    'New patients',
    'A patient was assigned to you.',
    roles: {UserRole.physiotherapist},
  ),
  NotificationKind(
    'patient_unassigned',
    'Patients moved',
    'A patient was moved to another physiotherapist.',
    roles: {UserRole.physiotherapist},
  ),
  NotificationKind(
    'feedback_received',
    'Patient feedback',
    'A patient sent you feedback.',
    roles: {UserRole.physiotherapist},
  ),
  NotificationKind(
    'physiotherapist_reviewed',
    'Your registration',
    'Your physiotherapist registration was approved or needs changes.',
    roles: {UserRole.physiotherapist},
  ),
  NotificationKind(
    'physiotherapist_applied',
    'New registrations',
    'A physiotherapist applied and is waiting for review.',
    roles: {UserRole.admin},
  ),
  NotificationKind(
    'appointment_requested',
    'Appointment requests',
    'A patient asked to see you in person.',
    roles: {UserRole.physiotherapist},
  ),
  NotificationKind(
    'appointment_answered',
    'Answers to your appointment requests',
    'A physiotherapist accepted or declined a visit you asked for.',
    roles: {UserRole.patient},
  ),
  NotificationKind(
    'appointment_cancelled',
    'Cancelled appointments',
    'An in-person appointment was cancelled.',
    roles: {UserRole.patient, UserRole.physiotherapist},
  ),
  NotificationKind(
    'chat_message',
    'Messages',
    'A new chat message.',
    roles: {UserRole.patient, UserRole.physiotherapist},
  ),
  NotificationKind(
    'feedback_answered',
    'Answers to your feedback',
    'Your physiotherapist answered feedback you sent.',
    roles: {UserRole.patient},
  ),
  NotificationKind(
    'account_role_changed',
    'Changes to your role',
    'Your account was given a different role.',
    roles: {UserRole.physiotherapist, UserRole.admin},
  ),
  NotificationKind(
    'security_lockout',
    'Account locked',
    'Your account was locked after too many wrong passwords.',
    roles: _everyone,
    security: true,
  ),
  NotificationKind(
    'security_password_changed',
    'Password changed',
    'Your password was changed.',
    roles: _everyone,
    security: true,
  ),
];

/// The kinds someone with [role] receives.
List<NotificationKind> kindsFor(UserRole role) => [
  for (final kind in notificationKinds)
    if (kind.roles.contains(role)) kind,
];

/// Where one kind of notification is shown: in the app's bell, and as an
/// alert on the device.
class ChannelChoice {
  const ChannelChoice({this.inApp = true, this.push = true});

  factory ChannelChoice.fromJson(Map<String, dynamic> json) => ChannelChoice(
    inApp: json['in_app'] as bool? ?? true,
    push: json['push'] as bool? ?? true,
  );

  final bool inApp;
  final bool push;

  ChannelChoice copyWith({bool? inApp, bool? push}) =>
      ChannelChoice(inApp: inApp ?? this.inApp, push: push ?? this.push);

  Map<String, dynamic> toJson() => {'in_app': inApp, 'push': push};

  @override
  bool operator ==(Object other) =>
      other is ChannelChoice && other.inApp == inApp && other.push == push;

  @override
  int get hashCode => Object.hash(inApp, push);
}

/// The signed-in person's choices, by kind. A kind not in it is on in both.
abstract class NotificationPreferencesRepository {
  Future<Map<String, ChannelChoice>> load();

  /// Saves one kind and returns what the server now holds for it.
  Future<ChannelChoice> save(String kind, ChannelChoice choice);
}

/// The server's notification settings. The API is SCRUM-426, not built yet;
/// the contract the app expects is in docs/notification-preferences-api.md.
/// Until it exists the screen says the settings are not available yet.
class ApiNotificationPreferencesRepository
    implements NotificationPreferencesRepository {
  ApiNotificationPreferencesRepository(this._api);

  final ApiClient _api;

  @override
  Future<Map<String, ChannelChoice>> load() async {
    final json =
        await _api.get('/notifications/preferences') as Map<String, dynamic>;
    return {
      for (final item in json['preferences'] as List<dynamic>)
        (item as Map<String, dynamic>)['kind'] as String:
            ChannelChoice.fromJson(item),
    };
  }

  @override
  Future<ChannelChoice> save(String kind, ChannelChoice choice) async =>
      ChannelChoice.fromJson(
        await _api.put(
              '/notifications/preferences/$kind',
              body: choice.toJson(),
            )
            as Map<String, dynamic>,
      );
}

final notificationPreferencesRepositoryProvider =
    Provider<NotificationPreferencesRepository>(
      (ref) =>
          ApiNotificationPreferencesRepository(ref.watch(apiClientProvider)),
    );

final notificationPreferencesProvider =
    FutureProvider.autoDispose<Map<String, ChannelChoice>>(
      (ref) => ref.watch(notificationPreferencesRepositoryProvider).load(),
    );
