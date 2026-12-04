import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../core/theme/app_colors.dart';
import '../../core/widgets/common.dart';
import '../chat/chat_pages.dart';
import '../insights/insights_repository.dart';
import '../insights/insights_widgets.dart';
import '../progress/progress_pages.dart';
import '../progress/history_view.dart';
import '../progress/session_widgets.dart';
import '../session/session_records.dart';
import '../shell/page_widgets.dart';
import 'physio_repository.dart';
import 'reference_dialog.dart';
import 'report_dialog.dart';

enum _Section {
  progress('Progress'),
  sessions('Sessions'),
  insights('Insights');

  const _Section(this.label);

  final String label;
}

/// One patient, for their physiotherapist: progress, every session, and
/// what the big-data stores have worked out. Opened from Patients.
class PatientDetailPage extends ConsumerStatefulWidget {
  const PatientDetailPage({super.key, required this.patientId});

  final String patientId;

  @override
  ConsumerState<PatientDetailPage> createState() => _PatientDetailPageState();
}

class _PatientDetailPageState extends ConsumerState<PatientDetailPage> {
  _Section _section = _Section.progress;

  void _open(SessionBrief session, PatientSummary patient) => showSessionDetail(
    context,
    patientName: patient.fullName,
    load: () => ref.read(physioRepositoryProvider).session(session.id),
    onLabel: (repetition, label) async {
      final physio = ref.read(physioRepositoryProvider);
      label == null
          ? await physio.removeLabel(repetition.id)
          : await physio.labelRepetition(repetition.id, label);
    },
  );

  @override
  Widget build(BuildContext context) {
    final roster = ref.watch(rosterProvider);
    return AsyncSection(
      value: roster,
      onRetry: () => ref.invalidate(rosterProvider),
      builder: (patients) {
        final patient = patients
            .where((p) => p.id == widget.patientId)
            .firstOrNull;
        if (patient == null) {
          return const AppCard(
            child: EmptyState(
              key: Key('patient-not-found'),
              icon: Icons.person_search_outlined,
              message: 'This patient is not assigned to you.',
            ),
          );
        }
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            _Header(patient: patient),
            const SizedBox(height: 16),
            Align(
              alignment: Alignment.centerLeft,
              child: SegmentedButton<_Section>(
                key: const Key('patient-section'),
                segments: [
                  for (final section in _Section.values)
                    ButtonSegment(value: section, label: Text(section.label)),
                ],
                selected: {_section},
                showSelectedIcon: false,
                onSelectionChanged: (selected) =>
                    setState(() => _section = selected.single),
              ),
            ),
            const SizedBox(height: 16),
            switch (_section) {
              _Section.progress => _SessionsOf(
                patient: patient,
                builder: (sessions) => ProgressView(
                  sessions: sessions,
                  onOpen: (s) => _open(s, patient),
                ),
              ),
              _Section.sessions => _SessionsOf(
                patient: patient,
                // The same filters and paging as the patient's own history,
                // over the sessions already loaded (SCRUM-324).
                builder: (sessions) => SessionHistoryView(
                  exercises: exercisesIn(sessions),
                  emptyMessage:
                      '${patient.fullName} has not finished a session yet.',
                  onOpen: (session) => _open(session, patient),
                  results: (filter, list) =>
                      list(applyHistoryFilter(sessions, filter)),
                ),
              ),
              _Section.insights => _Insights(patientId: patient.id),
            },
          ],
        );
      },
    );
  }
}

class _Header extends StatelessWidget {
  const _Header({required this.patient});

  final PatientSummary patient;

  @override
  Widget build(BuildContext context) {
    final text = Theme.of(context).textTheme;
    return AppCard(
      child: Wrap(
        spacing: 16,
        runSpacing: 12,
        crossAxisAlignment: WrapCrossAlignment.center,
        children: [
          CircleAvatar(
            radius: 28,
            backgroundColor: AppColors.navy,
            child: Text(
              initialsOf(patient.fullName),
              style: const TextStyle(color: Colors.white, fontSize: 18),
            ),
          ),
          Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(
                patient.fullName,
                key: const Key('patient-name'),
                style: text.headlineSmall,
              ),
              Text(
                '${patient.contact}  ·  your patient since '
                '${formatDate(patient.assignedAt)}',
                style: text.bodySmall?.copyWith(color: AppColors.textMuted),
              ),
            ],
          ),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              FilledButton.icon(
                key: const Key('patient-message'),
                onPressed: () =>
                    context.go('/physio/chat?patient=${patient.id}'),
                icon: const Icon(Icons.chat_bubble_outline_rounded, size: 18),
                label: const Text('Message'),
              ),
              OutlinedButton(
                onPressed: () =>
                    context.go('/physio/plan-builder?patient=${patient.id}'),
                child: const Text('Plan'),
              ),
              OutlinedButton(
                onPressed: () => showDialog<void>(
                  context: context,
                  builder: (context) => ReferenceDialog(patient: patient),
                ),
                child: const Text('Reference'),
              ),
              OutlinedButton(
                onPressed: () => showDialog<void>(
                  context: context,
                  builder: (context) => ReportDialog(patient: patient),
                ),
                child: const Text('Report'),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

class _SessionsOf extends ConsumerWidget {
  const _SessionsOf({required this.patient, required this.builder});

  final PatientSummary patient;
  final Widget Function(List<SessionBrief> sessions) builder;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final sessions = ref.watch(physioPatientSessionsProvider(patient.id));
    return AsyncSection(
      value: sessions,
      onRetry: () => ref.invalidate(physioPatientSessionsProvider(patient.id)),
      builder: (sessions) => sessions.isEmpty
          ? AppCard(
              child: EmptyState(
                key: const Key('patient-no-sessions'),
                icon: Icons.history_rounded,
                message: '${patient.fullName} has not finished a session yet.',
              ),
            )
          : builder(sessions),
    );
  }
}

/// What the big-data stores say about this patient (docs/big-data.md).
class _Insights extends ConsumerWidget {
  const _Insights({required this.patientId});

  final String patientId;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final analytics = ref.watch(patientAnalyticsProvider(patientId));
    final breakdown = ref.watch(patientBreakdownProvider(patientId));
    final recommended = ref.watch(patientRecommendationsProvider(patientId));
    final archive = ref.watch(reportArchiveProvider(patientId));
    final text = Theme.of(context).textTheme;
    return Column(
      key: const Key('patient-insights'),
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        InsightCard(
          title: 'The last 30 days',
          store: 'PySpark · Redis',
          value: analytics,
          onRetry: () => ref.invalidate(patientAnalyticsProvider(patientId)),
          builder: (context) {
            final a = analytics.requireValue;
            final weakest = a['weakest_check'] as Json?;
            final trend = a['score_trend_per_week'] as num?;
            return Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Wrap(
                  spacing: 16,
                  runSpacing: 16,
                  children: [
                    Figure('Sessions', shown(a['sessions_30d'])),
                    Figure('Active days', shown(a['active_days_30d'])),
                    Figure(
                      'Adherence',
                      a['adherence_30d'] == null
                          ? '—'
                          : '${((a['adherence_30d'] as num) * 100).round()}%',
                    ),
                    Figure('Average score', shown(a['avg_score_30d'])),
                    Figure(
                      'Change on the 30 days before',
                      shown(a['score_change']),
                    ),
                    Figure(
                      'Trend per week',
                      trend == null
                          ? '—'
                          : '${trend >= 0 ? '+' : ''}${trend.toStringAsFixed(1)}',
                    ),
                  ],
                ),
                if (weakest != null) ...[
                  const SizedBox(height: 12),
                  Text(
                    'Most often corrected: ${readable(weakest['check_key'])} '
                    '(${weakest['repetitions']} repetitions)',
                    key: const Key('insight-weakest'),
                  ),
                ],
                const SizedBox(height: 8),
                Text(
                  'Worked out by the PySpark job'
                  '${a['as_of'] == null ? '' : ' on ${a['as_of']}'}.',
                  style: text.bodySmall?.copyWith(color: AppColors.textMuted),
                ),
              ],
            );
          },
        ),
        const SizedBox(height: 16),
        InsightCard(
          title: 'Mistakes in the last 90 days',
          store: 'MongoDB',
          value: breakdown,
          onRetry: () => ref.invalidate(patientBreakdownProvider(patientId)),
          builder: (context) {
            final mistakes = [
              for (final m in breakdown.requireValue['mistakes'] as List)
                m as Json,
            ];
            if (mistakes.isEmpty) {
              return const Text('No corrections in the last 90 days.');
            }
            return Column(
              children: [
                for (final m in mistakes.take(8))
                  ListTile(
                    dense: true,
                    contentPadding: EdgeInsets.zero,
                    title: Text(
                      '${readable(m['check'])} · ${readable(m['exercise'])}',
                    ),
                    trailing: Text('${m['repetitions']} × ${m['tier']}'),
                  ),
              ],
            );
          },
        ),
        const SizedBox(height: 16),
        InsightCard(
          title: 'Exercises to consider',
          store: 'Neo4j',
          value: recommended,
          onRetry: () =>
              ref.invalidate(patientRecommendationsProvider(patientId)),
          builder: (context) {
            final r = recommended.requireValue;
            final peers = [
              for (final e in r['from_similar_patients'] as List) e as Json,
            ];
            final checks = [
              for (final e in r['practise_your_checks'] as List) e as Json,
            ];
            if (peers.isEmpty && checks.isEmpty) {
              return const Text('No suggestions yet.');
            }
            return Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                for (final e in peers)
                  ListTile(
                    dense: true,
                    contentPadding: EdgeInsets.zero,
                    leading: const Icon(Icons.groups_outlined),
                    title: Text('${e['name']}'),
                    subtitle: Text(
                      '${e['peers']} patients with the same mistakes averaged '
                      '${e['peer_avg_score']} at it',
                    ),
                  ),
                for (final e in checks)
                  ListTile(
                    dense: true,
                    contentPadding: EdgeInsets.zero,
                    leading: const Icon(Icons.fitness_center_outlined),
                    title: Text('${e['name']}'),
                    subtitle: Text(
                      'Practises ${[for (final c in e['checks'] as List) readable(c)].join(', ')}',
                    ),
                  ),
                const SizedBox(height: 4),
                Text(
                  'Suggestions only: you decide what goes in the plan.',
                  style: text.bodySmall?.copyWith(color: AppColors.textMuted),
                ),
              ],
            );
          },
        ),
        const SizedBox(height: 16),
        InsightCard(
          title: 'Exported reports',
          store: 'MinIO',
          value: archive,
          onRetry: () => ref.invalidate(reportArchiveProvider(patientId)),
          builder: (context) {
            final reports = archive.requireValue;
            if (reports.isEmpty) {
              return const Text('No report has been exported yet.');
            }
            return Column(
              children: [
                for (final report in reports)
                  ListTile(
                    dense: true,
                    contentPadding: EdgeInsets.zero,
                    leading: const Icon(Icons.picture_as_pdf_outlined),
                    title: Text(
                      formatDateTime(
                        DateTime.parse('${report['archived_at']}'),
                      ),
                    ),
                    trailing: Text(
                      '${((report['size'] as num) / 1024).toStringAsFixed(0)} KB',
                    ),
                  ),
              ],
            );
          },
        ),
      ],
    );
  }
}
