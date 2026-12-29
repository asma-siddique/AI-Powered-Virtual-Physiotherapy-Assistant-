import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/api/api_exception.dart';
import '../../core/theme/app_colors.dart';
import '../../core/widgets/common.dart';
import '../shell/page_widgets.dart';
import 'applications_repository.dart';

/// Where an admin reviews physiotherapists' registrations. The admin looks
/// each number up on the council's own website; the app only records the
/// decision, who made it and when. Nothing here says the app checked it.
class PhysioApplicationsPage extends ConsumerStatefulWidget {
  const PhysioApplicationsPage({super.key});

  @override
  ConsumerState<PhysioApplicationsPage> createState() =>
      _PhysioApplicationsPageState();
}

class _PhysioApplicationsPageState
    extends ConsumerState<PhysioApplicationsPage> {
  /// "all", or one [ApplicationStatus.apiValue].
  String _shown = ApplicationStatus.pending.apiValue;

  ApplicationStatus? get _status =>
      _shown == 'all' ? null : ApplicationStatus.fromApi(_shown);

  void _refresh() => ref.invalidate(physioApplicationsProvider);

  Future<void> _decide(
    Future<PhysioApplication> Function(ApplicationsRepository) decision,
    String done,
  ) async {
    final messenger = ScaffoldMessenger.of(context);
    try {
      await decision(ref.read(applicationsRepositoryProvider));
      messenger.showSnackBar(SnackBar(content: Text(done)));
    } on ApiException catch (error) {
      messenger.showSnackBar(SnackBar(content: Text(error.message)));
    }
    _refresh();
  }

  Future<void> _approve(PhysioApplication application) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => _ApproveDialog(application: application),
    );
    if (confirmed != true) return;
    await _decide(
      (repository) => repository.verify(application.accountId),
      '${application.fullName} was approved.',
    );
  }

  Future<void> _reject(PhysioApplication application) async {
    final reason = await showDialog<String>(
      context: context,
      builder: (context) => _RejectDialog(application: application),
    );
    if (reason == null) return;
    await _decide(
      (repository) => repository.reject(application.accountId, reason),
      '${application.fullName} was told their application was not approved.',
    );
  }

  @override
  Widget build(BuildContext context) {
    final applications = ref.watch(physioApplicationsProvider(_status));
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        PageIntro(
          title: 'Physiotherapist applications',
          subtitle:
              'Look up each registration number on the council\'s own '
              'website before approving. The app does not check it for you.',
          action: SegmentedButton<String>(
            key: const Key('applications-filter'),
            segments: [
              for (final status in ApplicationStatus.values)
                ButtonSegment(
                  value: status.apiValue,
                  label: Text(status.label),
                ),
              const ButtonSegment(value: 'all', label: Text('All')),
            ],
            selected: {_shown},
            showSelectedIcon: false,
            onSelectionChanged: (selected) =>
                setState(() => _shown = selected.single),
          ),
        ),
        AsyncSection(
          value: applications,
          onRetry: _refresh,
          builder: (list) => list.isEmpty
              ? AppCard(
                  child: EmptyState(
                    key: const Key('applications-none'),
                    icon: Icons.verified_user_outlined,
                    message: _status == ApplicationStatus.pending
                        ? 'No physiotherapist is waiting for a review.'
                        : 'Nothing to show here.',
                  ),
                )
              : Column(
                  children: [
                    for (final application in list)
                      Padding(
                        padding: const EdgeInsets.only(bottom: 12),
                        child: _ApplicationCard(
                          application: application,
                          onApprove: () => _approve(application),
                          onReject: () => _reject(application),
                        ),
                      ),
                  ],
                ),
        ),
      ],
    );
  }
}

class _ApplicationCard extends StatelessWidget {
  const _ApplicationCard({
    required this.application,
    required this.onApprove,
    required this.onReject,
  });

  final PhysioApplication application;
  final VoidCallback onApprove;
  final VoidCallback onReject;

  Widget get _status => switch (application.status) {
    ApplicationStatus.pending => const Pill.warning('Waiting'),
    ApplicationStatus.verified => const Pill.success('Approved'),
    ApplicationStatus.rejected => const Pill.neutral('Rejected'),
  };

  /// Who decided, and how, in words: never "verified automatically".
  String? get _decision {
    final at = application.reviewedAt;
    if (at == null) return null;
    final when = formatDate(at);
    return switch (application.reviewMethod) {
      'existing_account' => 'Physiotherapist before onboarding existed',
      'seeded' => 'Demo account, with no real registration',
      _ =>
        '${application.status.label} by '
            '${application.reviewedBy?.fullName ?? 'an admin'} on $when, '
            'after checking the council\'s website',
    };
  }

  @override
  Widget build(BuildContext context) {
    final text = Theme.of(context).textTheme;
    final muted = text.bodySmall?.copyWith(color: AppColors.textMuted);
    final number = application.licenceNumber;
    return AppCard(
      key: Key('application-${application.accountId}'),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Expanded(
                child: Text(application.fullName, style: text.titleMedium),
              ),
              _status,
            ],
          ),
          const SizedBox(height: 4),
          Text(application.contact, style: muted),
          const SizedBox(height: 12),
          if (number != null)
            SelectableText(
              'Registration $number, ${application.councilName ?? application.council}',
              key: Key('application-number-${application.accountId}'),
              style: text.bodyMedium,
            ),
          Text(
            'Applied on ${formatDate(application.submittedAt)}',
            style: muted,
          ),
          if (_decision case final decision?) ...[
            const SizedBox(height: 8),
            Text(decision, style: muted),
          ],
          if (application.reviewNote case final note?) ...[
            const SizedBox(height: 8),
            InlineBanner(tone: BannerTone.info, message: 'Reason given: $note'),
          ],
          if (application.status == ApplicationStatus.pending) ...[
            const SizedBox(height: 16),
            Wrap(
              spacing: 12,
              runSpacing: 8,
              children: [
                FilledButton.icon(
                  key: Key('approve-${application.accountId}'),
                  onPressed: onApprove,
                  icon: const Icon(Icons.check_rounded, size: 18),
                  label: const Text('Approve'),
                ),
                OutlinedButton.icon(
                  key: Key('reject-${application.accountId}'),
                  onPressed: onReject,
                  icon: const Icon(Icons.close_rounded, size: 18),
                  label: const Text('Reject'),
                ),
              ],
            ),
          ],
        ],
      ),
    );
  }
}

/// Asks the admin to confirm they found this registration, for this person.
class _ApproveDialog extends StatelessWidget {
  const _ApproveDialog({required this.application});

  final PhysioApplication application;

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: Text('Approve ${application.fullName}?'),
      content: SizedBox(
        width: 420,
        child: Text(
          'Approve only if you found registration '
          '${application.licenceNumber} on the '
          '${application.councilName ?? 'council'} website, and it belongs '
          'to this person. They can then work with patients.',
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(false),
          child: const Text('Cancel'),
        ),
        FilledButton(
          key: const Key('confirm-approve'),
          onPressed: () => Navigator.of(context).pop(true),
          child: const Text('Approve'),
        ),
      ],
    );
  }
}

/// Asks why: the physiotherapist reads the reason.
class _RejectDialog extends StatefulWidget {
  const _RejectDialog({required this.application});

  final PhysioApplication application;

  @override
  State<_RejectDialog> createState() => _RejectDialogState();
}

class _RejectDialogState extends State<_RejectDialog> {
  final _formKey = GlobalKey<FormState>();
  final _reason = TextEditingController();

  @override
  void dispose() {
    _reason.dispose();
    super.dispose();
  }

  void _submit() {
    if (_formKey.currentState!.validate()) {
      Navigator.of(context).pop(_reason.text.trim());
    }
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: Text('Reject ${widget.application.fullName}?'),
      content: SizedBox(
        width: 420,
        child: Form(
          key: _formKey,
          child: LabeledField(
            label: 'Reason',
            helper: 'The physiotherapist will read this.',
            child: TextFormField(
              key: const Key('reject-reason'),
              controller: _reason,
              maxLines: 3,
              maxLength: 500,
              validator: (value) => (value ?? '').trim().length < 5
                  ? 'Say why, in a few words.'
                  : null,
            ),
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('Cancel'),
        ),
        FilledButton(
          key: const Key('confirm-reject'),
          onPressed: _submit,
          child: const Text('Reject'),
        ),
      ],
    );
  }
}
