import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import 'core/widgets/back_to.dart';
import 'features/account/security_page.dart';
import 'features/account/set_password_screen.dart';
import 'features/admin/admin_pages.dart';
import 'features/admin/applications_page.dart';
import 'features/admin/exercise_form_page.dart';
import 'features/admin/exercise_library_page.dart';
import 'features/admin/scoring_models_page.dart';
import 'features/admin/users_page.dart';
import 'features/appointments/patient_appointments_page.dart';
import 'features/appointments/physio_appointments_page.dart';
import 'features/auth/auth_controller.dart';
import 'features/auth/auth_models.dart';
import 'features/auth/ui/choose_role_screen.dart';
import 'features/auth/ui/apply_screen.dart';
import 'features/auth/ui/awaiting_approval_screen.dart';
import 'features/auth/ui/register_screen.dart';
import 'features/auth/ui/sign_in_screen.dart';
import 'features/auth/ui/welcome_screen.dart';
import 'features/consent/advisory_screen.dart';
import 'features/consent/help_page.dart';
import 'features/guide/guide_screen.dart';
import 'features/guide/guide_text.dart';
import 'features/patient/exercise_plan_page.dart';
import 'features/patient/patient_home_page.dart';
import 'features/physio/flagged_sessions_page.dart';
import 'features/admin/data_stores_page.dart';
import 'features/chat/chat_pages.dart';
import 'features/feedback/feedback_pages.dart';
import 'features/physio/patient_detail_page.dart';
import 'features/physio/plan_builder_page.dart';
import 'features/progress/progress_pages.dart';
import 'features/notifications/notification_settings_page.dart';
import 'features/session/session_tips.dart';
import 'features/physio/physio_pages.dart';
import 'features/shell/page_widgets.dart';
import 'features/shell/role_shell.dart';

/// Full-screen advisory a patient must acknowledge before using the app.
const advisoryPath = '/patient/advisory';

/// Where someone holding a temporary password chooses their own.
const setPasswordPath = '/set-password';

/// Where a physiotherapist waits while an admin checks their registration.
const awaitingApprovalPath = '/awaiting-approval';

bool _isPublic(String location) =>
    location == '/' ||
    location == '/register' ||
    location == '/apply' ||
    location == '/sign-in' ||
    location.startsWith('/sign-in/');

UserRole? _roleFromPath(String? value) {
  for (final role in UserRole.values) {
    if (role.apiValue == value) return role;
  }
  return null;
}

/// Where a request for [location] should go instead, or null to allow it.
/// The server enforces access on every request; this only keeps the UI honest.
String? redirectFor(AuthState auth, String location) {
  // Still checking for a saved session: keep the address as it is, so a
  // refresh or a shared link lands on the same page once that finishes.
  if (auth is AuthLoading) return null;
  if (auth is! SignedIn) {
    return _isPublic(location) ? null : '/sign-in';
  }
  final home = auth.user.account.role.homePath;
  if (auth.user.passwordChangeRequired) {
    // A temporary password opens nothing but the screen that replaces it.
    return location == setPasswordPath ? null : setPasswordPath;
  }
  if (location == setPasswordPath) return home;
  if (auth.user.needsAdvisory) {
    // Nothing else opens until the advisory has been acknowledged.
    return location == advisoryPath ? null : advisoryPath;
  }
  if (location == advisoryPath) return home;
  if (auth.user.awaitingApproval) {
    // Nothing else opens until an admin has approved the registration.
    return location == awaitingApprovalPath ? null : awaitingApprovalPath;
  }
  if (location == awaitingApprovalPath) return home;
  final insideOwnArea = location == home || location.startsWith('$home/');
  return insideOwnArea ? null : home;
}

final routerProvider = Provider<GoRouter>((ref) {
  final refresh = ValueNotifier(0);
  ref.listen(authControllerProvider, (_, _) => refresh.value++);
  ref.onDispose(refresh.dispose);

  ShellRoute area(UserRole role, List<GoRoute> routes) => ShellRoute(
    builder: (context, state, child) =>
        RoleShell(role: role, location: state.matchedLocation, child: child),
    routes: routes,
  );

  // Pages inside a shell appear at once (the sidebar stays put) and each one
  // has its own scrolling body.
  Page<void> shellPage(GoRouterState state, Widget child) => NoTransitionPage(
    key: state.pageKey,
    child: ShellPageBody(child: child),
  );

  GoRoute page(String path, Widget child) => GoRoute(
    path: path,
    pageBuilder: (context, state) => shellPage(state, child),
  );

  return GoRouter(
    initialLocation: '/',
    refreshListenable: refresh,
    redirect: (context, state) =>
        redirectFor(ref.read(authControllerProvider), state.matchedLocation),
    routes: [
      GoRoute(path: '/', builder: (context, state) => const WelcomeScreen()),
      GoRoute(
        path: '/sign-in',
        builder: (context, state) => BackTo(
          onBack: () => context.go('/'),
          child: const ChooseRoleScreen(),
        ),
        routes: [
          GoRoute(
            path: ':role',
            redirect: (context, state) =>
                _roleFromPath(state.pathParameters['role']) == null
                ? '/sign-in'
                : null,
            builder: (context, state) => SignInScreen(
              role: _roleFromPath(state.pathParameters['role'])!,
            ),
          ),
        ],
      ),
      GoRoute(
        path: '/register',
        builder: (context, state) => BackTo(
          onBack: () => context.go('/sign-in/patient'),
          child: const RegisterScreen(),
        ),
      ),
      GoRoute(
        path: '/apply',
        builder: (context, state) => BackTo(
          onBack: () => context.go('/sign-in/physiotherapist'),
          child: const ApplyScreen(),
        ),
      ),
      // Outside the shells on purpose: no sidebar, nowhere else to go.
      GoRoute(
        path: setPasswordPath,
        builder: (context, state) => const SetPasswordScreen(),
      ),
      GoRoute(
        path: awaitingApprovalPath,
        builder: (context, state) => const AwaitingApprovalScreen(),
      ),
      GoRoute(
        path: advisoryPath,
        builder: (context, state) => const AdvisoryScreen(),
      ),
      // Full screen: during a session nothing else competes for attention.
      GoRoute(
        path: '/patient/session/:itemId',
        // The first-session tips come before the camera check (SCRUM-175).
        builder: (context, state) =>
            SessionEntry(itemId: state.pathParameters['itemId']!),
      ),
      // An exercise's guide, opened from the plan without a session.
      GoRoute(
        path: '/patient/guide/:exercise',
        redirect: (context, state) =>
            guideExercises.contains(state.pathParameters['exercise'])
            ? null
            : '/patient/plan',
        builder: (context, state) {
          void toPlan() => context.go('/patient/plan');
          return GuideScreen(
            exercise: state.pathParameters['exercise']!,
            onLeave: toPlan,
            leaveLabel: 'Close',
            onDone: toPlan,
            doneLabel: 'Back to my plan',
            onBack: toPlan,
          );
        },
      ),
      area(UserRole.patient, [
        page('/patient', const PatientHomePage()),
        GoRoute(
          path: '/patient/plan',
          // ?changed_at=<time> marks the exercise changed then (SCRUM-429).
          pageBuilder: (context, state) => shellPage(
            state,
            ExercisePlanPage(
              changedAt: DateTime.tryParse(
                state.uri.queryParameters['changed_at'] ?? '',
              ),
            ),
          ),
        ),
        page('/patient/history', const SessionHistoryPage()),
        page('/patient/progress', const ProgressPage()),
        page('/patient/appointments', const PatientAppointmentsPage()),
        page('/patient/chat', const PatientChatPage()),
        page('/patient/feedback', const PatientFeedbackPage()),
        page('/patient/help', const PatientHelpPage()),
        page('/patient/security', const SecurityPage()),
        page(
          '/patient/notification-settings',
          const NotificationSettingsPage(),
        ),
      ]),
      area(UserRole.physiotherapist, [
        page('/physio', const PhysioDashboardPage()),
        page('/physio/patients', const PhysioPatientsPage()),
        GoRoute(
          path: '/physio/plan-builder',
          // ?patient=<id> opens the builder with that patient selected.
          pageBuilder: (context, state) => shellPage(
            state,
            PlanBuilderPage(
              initialPatientId: state.uri.queryParameters['patient'],
            ),
          ),
        ),
        GoRoute(
          path: '/physio/patients/:id',
          pageBuilder: (context, state) => shellPage(
            state,
            PatientDetailPage(patientId: state.pathParameters['id']!),
          ),
        ),
        page('/physio/flagged', const FlaggedSessionsPage()),
        page('/physio/appointments', const PhysioAppointmentsPage()),
        page(
          '/physio/appointments/clinic',
          const PhysioAppointmentsPage(showSettings: true),
        ),
        GoRoute(
          path: '/physio/chat',
          // ?patient=<id> opens the conversation with that patient.
          pageBuilder: (context, state) => shellPage(
            state,
            PhysioChatPage(
              initialPatientId: state.uri.queryParameters['patient'],
            ),
          ),
        ),
        page('/physio/feedback', const StaffFeedbackPage(admin: false)),
        page('/physio/security', const SecurityPage()),
        page('/physio/notification-settings', const NotificationSettingsPage()),
      ]),
      area(UserRole.admin, [
        page('/admin', const AdminOverviewPage()),
        page('/admin/users', const AdminUsersPage()),
        page('/admin/applications', const PhysioApplicationsPage()),
        page('/admin/exercises', const ExerciseLibraryPage()),
        // "new" is listed before ":id" so it is not read as an exercise id.
        page('/admin/exercises/new', const ExerciseFormPage()),
        GoRoute(
          path: '/admin/exercises/:id',
          pageBuilder: (context, state) => shellPage(
            state,
            ExerciseFormPage(exerciseId: state.pathParameters['id']),
          ),
        ),
        page('/admin/models', const ScoringModelsPage()),
        page('/admin/feedback', const StaffFeedbackPage(admin: true)),
        page('/admin/data-stores', const DataStoresPage()),
        page('/admin/audit-log', const AdminAuditLogPage()),
        page('/admin/security', const SecurityPage()),
        page('/admin/notification-settings', const NotificationSettingsPage()),
      ]),
    ],
  );
});
