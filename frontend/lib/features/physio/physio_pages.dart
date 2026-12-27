import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../core/api/api_exception.dart';
import '../../core/theme/app_colors.dart';
import '../../core/widgets/common.dart';
import '../appointments/appointments_repository.dart';
import '../auth/auth_controller.dart';
import '../shell/page_widgets.dart';
import 'physio_repository.dart';
import 'reference_dialog.dart';
import 'report_dialog.dart';

class PhysioDashboardPage extends ConsumerWidget {
  const PhysioDashboardPage({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final user = ref.watch(currentUserProvider);
    if (user == null) return const SizedBox.shrink();
    final roster = ref.watch(rosterProvider);
    final invites = ref.watch(inviteCodesProvider);
    final patientCount = roster.valueOrNull?.length;
    final activeCodes = invites.valueOrNull
        ?.where((code) => code.isActive)
        .length;
    // Refreshed by the bell when a flagged-session notice arrives
    // (SCRUM-427).
    final toReview = ref.watch(flaggedSessionsProvider('unreviewed'));
    final visits = [
      for (final item
          in ref.watch(physioAppointmentsProvider).valueOrNull ??
              const <Appointment>[])
        if (item.isOpen && item.status == AppointmentStatus.pending) item,
    ].length;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        PageIntro(
          title: '${greetingFor(DateTime.now())}, ${user.account.fullName}',
          subtitle: 'Invite patients and see who is on your roster.',
        ),
        if (visits > 0) ...[
          AppCard(
            key: const Key('visits-to-answer'),
            padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 12),
            accent: AppColors.severityAmber,
            child: Row(
              children: [
                Expanded(
                  child: Text(
                    visits == 1
                        ? '1 patient is waiting for an answer about a visit.'
                        : '$visits patients are waiting for an answer about '
                              'a visit.',
                  ),
                ),
                TextButton(
                  onPressed: () => context.go('/physio/appointments'),
                  child: const Text('Answer'),
                ),
              ],
            ),
          ),
          const SizedBox(height: 16),
        ],
        ResponsiveRow(
          breakpoint: 560,
          children: [
            StatCard(
              icon: Icons.groups_outlined,
              value: patientCount?.toString() ?? '-',
              label: 'Active patients',
              accent: AppColors.navy,
            ),
            StatCard(
              icon: Icons.key_outlined,
              value: activeCodes?.toString() ?? '-',
              label: 'Unused invite codes',
              accent: AppColors.primary,
            ),
            Semantics(
              button: true,
              label: 'Open flagged sessions',
              child: InkWell(
                key: const Key('flagged-count'),
                borderRadius: BorderRadius.circular(16),
                onTap: () => context.go('/physio/flagged'),
                child: StatCard(
                  icon: Icons.flag_outlined,
                  value: toReview.valueOrNull?.length.toString() ?? '-',
                  label: 'Flagged sessions to review',
                  accent: AppColors.severityRed,
                ),
              ),
            ),
          ],
        ),
        const SizedBox(height: 24),
        ResponsiveRow(
          breakpoint: 900,
          children: [
            const _InviteCard(),
            AppCard(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Expanded(
                        child: Text(
                          'Your patients',
                          style: Theme.of(context).textTheme.titleLarge,
                        ),
                      ),
                      TextButton(
                        onPressed: () => context.go('/physio/patients'),
                        child: const Text('View all'),
                      ),
                    ],
                  ),
                  const SizedBox(height: 8),
                  AsyncSection(
                    value: roster,
                    onRetry: () => ref.invalidate(rosterProvider),
                    builder: (patients) => patients.isEmpty
                        ? const EmptyState(
                            icon: Icons.person_add_alt_1_outlined,
                            message:
                                'No patients yet.\nGenerate an invite code and share it with a patient.',
                          )
                        : Column(
                            children: [
                              for (final patient in patients.take(5))
                                _PatientRow(patient: patient),
                            ],
                          ),
                  ),
                ],
              ),
            ),
          ],
        ),
      ],
    );
  }
}

class _InviteCard extends ConsumerStatefulWidget {
  const _InviteCard();

  @override
  ConsumerState<_InviteCard> createState() => _InviteCardState();
}

class _InviteCardState extends ConsumerState<_InviteCard> {
  bool _busy = false;
  String? _error;

  Future<void> _generate() async {
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      await ref.read(physioRepositoryProvider).createInviteCode();
      ref.invalidate(inviteCodesProvider);
    } on ApiException catch (error) {
      _error = error.message;
    }
    if (mounted) setState(() => _busy = false);
  }

  @override
  Widget build(BuildContext context) {
    final text = Theme.of(context).textTheme;
    final invites = ref.watch(inviteCodesProvider);
    return AppCard(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text('Invite a patient', style: text.titleLarge),
          const SizedBox(height: 4),
          Text(
            'Each code links one new patient to you. It works once and expires after 7 days.',
            style: text.bodySmall?.copyWith(color: AppColors.textMuted),
          ),
          const SizedBox(height: 16),
          Align(
            alignment: Alignment.centerLeft,
            child: BusyButton(
              key: const Key('generate-invite'),
              label: 'Generate Invite Code',
              icon: Icons.add_rounded,
              busy: _busy,
              onPressed: _generate,
            ),
          ),
          if (_error != null) ...[
            const SizedBox(height: 12),
            InlineBanner(message: _error!),
          ],
          const SizedBox(height: 16),
          AsyncSection(
            value: invites,
            onRetry: () => ref.invalidate(inviteCodesProvider),
            builder: (codes) => codes.isEmpty
                ? Text(
                    'No invite codes yet.',
                    style: text.bodySmall?.copyWith(color: AppColors.textMuted),
                  )
                : Column(
                    children: [
                      for (final code in codes.take(6))
                        _InviteRow(invite: code),
                    ],
                  ),
          ),
        ],
      ),
    );
  }
}

class _InviteRow extends StatelessWidget {
  const _InviteRow({required this.invite});

  final InviteCode invite;

  @override
  Widget build(BuildContext context) {
    final detail = switch (invite.status) {
      'redeemed' => 'Used by ${invite.redeemedBy?.fullName ?? 'a patient'}',
      'expired' => 'Expired ${formatDate(invite.expiresAt)}',
      _ => 'Expires ${formatDate(invite.expiresAt)}',
    };
    return Container(
      padding: const EdgeInsets.symmetric(vertical: 10),
      decoration: const BoxDecoration(
        border: Border(top: BorderSide(color: AppColors.divider)),
      ),
      child: Row(
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                SelectableText(
                  invite.code,
                  style: TextStyle(
                    fontSize: 16,
                    fontWeight: FontWeight.w600,
                    letterSpacing: 1,
                    color: invite.isActive
                        ? AppColors.text
                        : AppColors.textMuted,
                  ),
                ),
                Text(
                  detail,
                  style: const TextStyle(
                    fontSize: 13,
                    color: AppColors.textMuted,
                  ),
                ),
              ],
            ),
          ),
          switch (invite.status) {
            'redeemed' => const Pill.neutral('Used'),
            'expired' => const Pill.warning('Expired'),
            _ => const Pill.success('Active'),
          },
          if (invite.isActive)
            IconButton(
              tooltip: 'Copy code',
              icon: const Icon(Icons.copy_rounded, size: 18),
              onPressed: () async {
                await Clipboard.setData(ClipboardData(text: invite.code));
                if (!context.mounted) return;
                ScaffoldMessenger.of(context).showSnackBar(
                  const SnackBar(content: Text('Invite code copied')),
                );
              },
            )
          else
            const SizedBox(width: 40),
        ],
      ),
    );
  }
}

class _PatientRow extends StatelessWidget {
  const _PatientRow({
    required this.patient,
    this.onOpen,
    this.onPlan,
    this.onReport,
    this.onReference,
  });

  final PatientSummary patient;

  /// Opens the patient's own page; the name becomes a link when set.
  final VoidCallback? onOpen;

  /// Opens the patient's own references; shown as a button when set.
  final VoidCallback? onReference;

  /// Opens the report export for this patient; shown as a button when set.
  final VoidCallback? onReport;

  /// Opens the plan builder for this patient; the row shows a button when set.
  final VoidCallback? onPlan;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(vertical: 12),
      decoration: const BoxDecoration(
        border: Border(top: BorderSide(color: AppColors.divider)),
      ),
      child: LayoutBuilder(
        builder: (context, constraints) => Row(
          children: [
            CircleAvatar(
              radius: 20,
              backgroundColor: AppColors.navy,
              child: Text(
                _initials(patient.fullName),
                style: const TextStyle(
                  fontSize: 14,
                  fontWeight: FontWeight.w700,
                  color: Colors.white,
                ),
              ),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  InkWell(
                    key: Key('open-patient-${patient.id}'),
                    onTap: onOpen,
                    child: Text(
                      patient.fullName,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 15,
                        fontWeight: FontWeight.w600,
                        color: onOpen == null ? null : AppColors.primary,
                      ),
                    ),
                  ),
                  Text(
                    patient.contact,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                      fontSize: 13,
                      color: AppColors.textMuted,
                    ),
                  ),
                ],
              ),
            ),
            // The start date is the first thing to go when the row gets narrow.
            if (constraints.maxWidth >= 440) ...[
              const SizedBox(width: 12),
              Text(
                'Since ${formatDate(patient.assignedAt)}',
                style: const TextStyle(
                  fontSize: 13,
                  color: AppColors.textMuted,
                ),
              ),
            ],
            const SizedBox(width: 12),
            patient.isActive
                ? const Pill.success('Active')
                : const Pill.neutral('Inactive'),
            if (onPlan != null) ...[
              const SizedBox(width: 8),
              TextButton(
                key: Key('plan-for-${patient.id}'),
                onPressed: onPlan,
                child: const Text('Plan'),
              ),
            ],
            if (onReference != null)
              TextButton(
                key: Key('reference-for-${patient.id}'),
                onPressed: onReference,
                child: const Text('Reference'),
              ),
            if (onReport != null)
              TextButton(
                key: Key('report-for-${patient.id}'),
                onPressed: onReport,
                child: const Text('Report'),
              ),
          ],
        ),
      ),
    );
  }
}

class PhysioPatientsPage extends ConsumerWidget {
  const PhysioPatientsPage({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final roster = ref.watch(rosterProvider);
    return AppCard(
      child: AsyncSection(
        value: roster,
        onRetry: () => ref.invalidate(rosterProvider),
        builder: (patients) => Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              '${patients.length} active patient${patients.length == 1 ? '' : 's'}',
              style: Theme.of(context).textTheme.titleLarge,
            ),
            const SizedBox(height: 8),
            if (patients.isEmpty)
              const Center(
                child: EmptyState(
                  icon: Icons.person_add_alt_1_outlined,
                  message:
                      'No patients yet.\nGenerate an invite code on the Dashboard and share it with a patient.',
                ),
              )
            else
              for (final patient in patients)
                _PatientRow(
                  patient: patient,
                  onOpen: () => context.go('/physio/patients/${patient.id}'),
                  onPlan: () =>
                      context.go('/physio/plan-builder?patient=${patient.id}'),
                  onReport: () => showDialog<void>(
                    context: context,
                    builder: (context) => ReportDialog(patient: patient),
                  ),
                  onReference: () => showDialog<void>(
                    context: context,
                    builder: (context) => ReferenceDialog(patient: patient),
                  ),
                ),
          ],
        ),
      ),
    );
  }
}

/// "MJ" for Marcus Johnson; "?" when there is no name.
String _initials(String name) {
  final parts = name.trim().split(RegExp(r'\s+')).where((p) => p.isNotEmpty);
  if (parts.isEmpty) return '?';
  return parts.take(2).map((p) => p[0].toUpperCase()).join();
}
