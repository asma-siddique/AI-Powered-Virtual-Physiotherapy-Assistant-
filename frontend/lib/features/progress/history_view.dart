import 'package:flutter/material.dart';

import '../../core/widgets/common.dart';
import '../../core/widgets/ui_components.dart';
import '../exercises/exercise_models.dart';
import '../session/session_records.dart';
import 'session_widgets.dart';

/// The same filter applied to sessions already loaded, where the server is
/// not asked again (the physiotherapist's view of one patient).
List<SessionBrief> applyHistoryFilter(
  List<SessionBrief> sessions,
  HistoryFilter filter,
) => [
  for (final session in sessions)
    if ((filter.exerciseId == null ||
            session.exercise.id == filter.exerciseId) &&
        (filter.since == null || !session.startedAt.isBefore(filter.since!)) &&
        (filter.until == null || session.startedAt.isBefore(filter.until!)))
      session,
];

/// Each exercise once, in the order the sessions first mention it.
List<ExerciseBrief> exercisesIn(Iterable<SessionBrief> sessions) {
  final seen = <String>{};
  return [
    for (final session in sessions)
      if (seen.add(session.exercise.id)) session.exercise,
  ];
}

/// How far back a history looks.
enum HistoryPeriod {
  any('Any time', null),
  week('Last 7 days', 7),
  month('Last 30 days', 30),
  quarter('Last 3 months', 91),
  custom('Choose dates…', null);

  const HistoryPeriod(this.label, this.days);

  final String label;
  final int? days;
}

/// A list of sessions with filters by exercise and date, shown a page at a
/// time. Where the sessions come from is up to [results]: it is given the
/// filter and draws the list with the builder it is handed, so a new filter
/// never shows what an earlier one found.
class SessionHistoryView extends StatefulWidget {
  const SessionHistoryView({
    super.key,
    required this.exercises,
    required this.results,
    required this.onOpen,
    required this.emptyMessage,
  });

  /// The exercises to filter by.
  final List<ExerciseBrief> exercises;

  final Widget Function(
    HistoryFilter filter,
    Widget Function(List<SessionBrief> sessions) list,
  )
  results;

  final void Function(SessionBrief session) onOpen;

  /// When there are no sessions at all.
  final String emptyMessage;

  /// Sessions shown at first and added by each "Load more".
  static const pageSize = 10;

  @override
  State<SessionHistoryView> createState() => _SessionHistoryViewState();
}

class _SessionHistoryViewState extends State<SessionHistoryView> {
  String? _exerciseId;
  HistoryPeriod _period = HistoryPeriod.any;
  DateTimeRange? _custom;

  /// Fixed when the period is chosen, not on every build, so the filter
  /// stays the same until the patient changes it.
  HistoryFilter _filter = noHistoryFilter;
  int _shown = SessionHistoryView.pageSize;

  void _apply({
    required String? exerciseId,
    required HistoryPeriod period,
    DateTimeRange? custom,
  }) {
    final now = DateTime.now();
    DateTime? since;
    DateTime? until;
    if (period == HistoryPeriod.custom && custom != null) {
      since = DateTime(custom.start.year, custom.start.month, custom.start.day);
      until = DateTime(custom.end.year, custom.end.month, custom.end.day + 1);
    } else if (period.days case final days?) {
      since = now.subtract(Duration(days: days));
    }
    setState(() {
      _exerciseId = exerciseId;
      _period = period;
      _custom = period == HistoryPeriod.custom ? custom : null;
      _filter = (exerciseId: exerciseId, since: since, until: until);
      _shown = SessionHistoryView.pageSize;
    });
  }

  Future<void> _choosePeriod(HistoryPeriod? period) async {
    if (period == null) return;
    if (period != HistoryPeriod.custom) {
      _apply(exerciseId: _exerciseId, period: period);
      return;
    }
    final now = DateTime.now();
    final range = await showDateRangePicker(
      context: context,
      firstDate: DateTime(now.year - 5),
      lastDate: now,
      initialDateRange: _custom,
      helpText: 'Sessions between',
    );
    if (!mounted) return;
    if (range == null) {
      // Cancelled: the earlier choice stands.
      setState(() {});
      return;
    }
    _apply(exerciseId: _exerciseId, period: period, custom: range);
  }

  void _clear() => _apply(exerciseId: null, period: HistoryPeriod.any);

  String _periodLabel(HistoryPeriod period) {
    final custom = _custom;
    if (period == HistoryPeriod.custom && custom != null) {
      return '${formatDate(custom.start)} – ${formatDate(custom.end)}';
    }
    return period.label;
  }

  @override
  Widget build(BuildContext context) {
    final exercises = widget.exercises;
    // An exercise that is no longer listed cannot stay selected.
    final selected = exercises.any((e) => e.id == _exerciseId)
        ? _exerciseId
        : null;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Wrap(
          spacing: 12,
          runSpacing: 12,
          children: [
            ConstrainedBox(
              constraints: const BoxConstraints(minWidth: 200, maxWidth: 320),
              // Rebuilt whenever the choice changes from elsewhere (cleared).
              child: KeyedSubtree(
                key: ValueKey(('history-exercise', selected)),
                child: DropdownButtonFormField<String?>(
                  key: const Key('history-exercise'),
                  initialValue: selected,
                  isExpanded: true,
                  decoration: const InputDecoration(labelText: 'Exercise'),
                  items: [
                    const DropdownMenuItem<String?>(
                      value: null,
                      child: Text('All exercises'),
                    ),
                    for (final exercise in exercises)
                      DropdownMenuItem<String?>(
                        value: exercise.id,
                        child: Text(
                          exercise.name,
                          overflow: TextOverflow.ellipsis,
                        ),
                      ),
                  ],
                  onChanged: (id) =>
                      _apply(exerciseId: id, period: _period, custom: _custom),
                ),
              ),
            ),
            ConstrainedBox(
              constraints: const BoxConstraints(minWidth: 200, maxWidth: 320),
              // Rebuilt with the choice that stands after a cancelled date
              // picker or clearing.
              child: KeyedSubtree(
                key: ValueKey(('history-period', _period, _custom)),
                child: DropdownButtonFormField<HistoryPeriod>(
                  key: const Key('history-period'),
                  initialValue: _period,
                  isExpanded: true,
                  decoration: const InputDecoration(labelText: 'When'),
                  items: [
                    for (final period in HistoryPeriod.values)
                      DropdownMenuItem(
                        value: period,
                        child: Text(
                          _periodLabel(period),
                          key: Key('history-period-${period.name}'),
                          overflow: TextOverflow.ellipsis,
                        ),
                      ),
                  ],
                  onChanged: _choosePeriod,
                ),
              ),
            ),
            if (_filter != noHistoryFilter)
              TextButton.icon(
                key: const Key('history-clear'),
                onPressed: _clear,
                icon: const Icon(Icons.filter_alt_off_outlined, size: 18),
                label: const Text('Clear filters'),
              ),
          ],
        ),
        const SizedBox(height: 16),
        KeyedSubtree(
          // A new filter starts a new list, never the last one's results.
          key: ValueKey(_filter),
          child: widget.results(_filter, _list),
        ),
      ],
    );
  }

  Widget _list(List<SessionBrief> sessions) {
    if (sessions.isEmpty) {
      return _filter == noHistoryFilter
          ? AppCard(
              child: EmptyState(
                key: const Key('history-empty'),
                icon: Icons.history_rounded,
                message: widget.emptyMessage,
              ),
            )
          : AppCard(
              child: EmptyState(
                key: const Key('history-no-match'),
                icon: Icons.filter_alt_outlined,
                message: 'No sessions match these filters.',
                action: SecondaryButton(
                  label: 'Clear filters',
                  onPressed: _clear,
                ),
              ),
            );
    }
    final shown = sessions.take(_shown).toList();
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        for (final session in shown)
          Padding(
            padding: const EdgeInsets.only(bottom: 12),
            child: SessionCard(
              session: session,
              onOpen: () => widget.onOpen(session),
            ),
          ),
        Text(
          sessions.length == 1
              ? '1 session'
              : shown.length == sessions.length
              ? '${sessions.length} sessions'
              : 'Showing ${shown.length} of ${sessions.length} sessions',
          key: const Key('history-count'),
          textAlign: TextAlign.center,
        ),
        if (shown.length < sessions.length) ...[
          const SizedBox(height: 8),
          Center(
            child: SecondaryButton(
              key: const Key('history-load-more'),
              label: 'Load more',
              icon: Icons.expand_more_rounded,
              onPressed: () =>
                  setState(() => _shown += SessionHistoryView.pageSize),
            ),
          ),
        ],
      ],
    );
  }
}
