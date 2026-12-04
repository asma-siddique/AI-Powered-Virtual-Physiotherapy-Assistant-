// Physiotherapist onboarding, B3: an admin reviews registrations. The admin
// checks each number on the council's website; the app only records it.
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:physioai/core/api/api_exception.dart';
import 'package:physioai/features/admin/applications_repository.dart';
import 'package:physioai/features/auth/auth_models.dart';

import 'auth_flow_test.dart';

const ahpc = 'Allied Health Professionals Council (Pakistan)';

PhysioApplication application(
  String id,
  String name, {
  ApplicationStatus status = ApplicationStatus.pending,
  String? number = 'AHPC-12345',
  String? method,
}) => PhysioApplication(
  accountId: id,
  fullName: name,
  email: '$id@example.test',
  licenceNumber: number,
  council: number == null ? null : 'AHPC',
  councilName: number == null ? null : ahpc,
  status: status,
  submittedAt: DateTime(2026, 12, 1),
  reviewMethod: method,
  reviewedAt: method == null ? null : DateTime(2026, 11, 30),
);

Future<FakeApplicationsRepository> openApplications(
  WidgetTester tester,
  List<PhysioApplication> list,
) async {
  final repository = FakeApplicationsRepository(list);
  await pumpApp(
    tester,
    auth: FakeAuthRepository(saved: user(UserRole.admin, 'Alex Morgan')),
    applications: repository,
  );
  await tester.tap(find.text('Applications'));
  await tester.pumpAndSettle();
  return repository;
}

void main() {
  testWidgets('the queue shows what to look up, and never claims it checked '
      'anything itself', (tester) async {
    await openApplications(tester, [application('hina', 'Dr. Hina Shah')]);

    expect(find.text('Physiotherapist applications'), findsOneWidget);
    expect(find.textContaining('does not check it for you'), findsOneWidget);
    expect(find.text('Registration AHPC-12345, $ahpc'), findsOneWidget);
    expect(find.text('Waiting'), findsWidgets);
    expect(find.textContaining('automatic'), findsNothing);
  });

  testWidgets('approving asks the admin to confirm what they checked', (
    tester,
  ) async {
    final repository = await openApplications(tester, [
      application('hina', 'Dr. Hina Shah'),
    ]);

    await tapKey(tester, 'approve-hina');
    expect(find.text('Approve Dr. Hina Shah?'), findsOneWidget);
    expect(
      find.textContaining('found registration AHPC-12345'),
      findsOneWidget,
    );
    // Cancelling changes nothing.
    await tester.tap(find.text('Cancel'));
    await tester.pumpAndSettle();
    expect(repository.calls, isEmpty);

    await tapKey(tester, 'approve-hina');
    await tapKey(tester, 'confirm-approve');

    expect(repository.calls, ['verify hina']);
    expect(find.text('Dr. Hina Shah was approved.'), findsOneWidget);
    // Off the waiting list; there under Approved, with who decided.
    expect(find.byKey(const Key('applications-none')), findsOneWidget);
    await tester.tap(find.text('Approved'));
    await tester.pumpAndSettle();
    expect(find.textContaining('by Alex Morgan on'), findsOneWidget);
    expect(
      find.textContaining("checking the council's website"),
      findsOneWidget,
    );
  });

  testWidgets('rejecting needs a reason, which is what the applicant reads', (
    tester,
  ) async {
    final repository = await openApplications(tester, [
      application('omar', 'Someone Else'),
    ]);

    await tapKey(tester, 'reject-omar');
    await tapKey(tester, 'confirm-reject');
    expect(find.text('Say why, in a few words.'), findsOneWidget);
    expect(repository.calls, isEmpty);

    await fill(
      tester,
      'reject-reason',
      'The council lists this number under another name.',
    );
    await tapKey(tester, 'confirm-reject');

    expect(repository.calls, [
      'reject omar The council lists this number under another name.',
    ]);
    await tester.tap(find.text('Rejected'));
    await tester.pumpAndSettle();
    expect(
      find.text(
        'Reason given: The council lists this number under another name.',
      ),
      findsOneWidget,
    );
  });

  testWidgets('accounts from before onboarding say so, without a number', (
    tester,
  ) async {
    await openApplications(tester, [
      application(
        'sarah',
        'Dr. Sarah Malik',
        status: ApplicationStatus.verified,
        number: null,
        method: 'existing_account',
      ),
    ]);

    await tester.tap(find.text('All'));
    await tester.pumpAndSettle();

    expect(
      find.text('Physiotherapist before onboarding existed'),
      findsOneWidget,
    );
    expect(find.textContaining('Registration'), findsNothing);
    expect(find.byKey(const Key('approve-sarah')), findsNothing);
  });

  testWidgets('a refusal from the server is shown', (tester) async {
    final repository = await openApplications(tester, [
      application('hina', 'Dr. Hina Shah'),
    ]);
    repository.failure = const ApiException(
      code: 'application_decided',
      message: 'This application has already been verified. Refresh the list.',
      statusCode: 409,
    );

    await tapKey(tester, 'approve-hina');
    await tapKey(tester, 'confirm-approve');

    expect(find.textContaining('already been verified'), findsOneWidget);
  });
}
