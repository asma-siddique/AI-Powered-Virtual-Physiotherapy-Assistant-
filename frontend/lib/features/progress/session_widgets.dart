import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../../core/animations.dart';
import '../../core/api/api_exception.dart';
import '../../core/theme/app_colors.dart';
import '../../core/widgets/common.dart';
import '../../core/widgets/hologram/holo_figure.dart';
import '../session/improvements.dart';
import '../session/repetitions.dart';
import '../session/session_records.dart';

/// A session's form score as a circular gauge, or a plain statement that it
/// has none. A missing score is never drawn as 0.
class ScoreBadge extends StatelessWidget {
  const ScoreBadge({
    super.key,
    required this.score,
    this.size = 56,
    this.onDark = false,
    this.animate = false,
  });

  final int? score;
  final double size;

  /// White number and track, for gradient backgrounds.
  final bool onDark;

  /// Count up and sweep the arc in when first shown.
  final bool animate;

  static Color colorFor(int score) => score >= 85
      ? AppColors.success
      : score >= 60
      ? AppColors.warning
      : AppColors.error;

  @override
  Widget build(BuildContext context) {
    final value = score;
    final color = value == null
        ? AppColors.textHint
        : onDark
        ? AppColors.primaryMint
        : colorFor(value);
    Widget gauge(int shown) => CustomPaint(
      painter: _GaugePainter(
        fraction: value == null ? 0 : shown / 100,
        color: color,
        track: onDark
            ? Colors.white.withValues(alpha: 0.16)
            : AppColors.divider,
        stroke: size * (onDark ? 0.075 : 0.085),
      ),
      child: Center(
        child: Text(
          value == null ? '–' : '$shown',
          style: TextStyle(
            fontSize: size * (onDark ? 0.34 : 0.34),
            fontWeight: FontWeight.w700,
            height: 1,
            color: onDark ? Colors.white : color,
            fontFeatures: const [FontFeature.tabularFigures()],
          ),
        ),
      ),
    );
    return Semantics(
      label: value == null ? 'Not scored' : 'Form score $value out of 100',
      excludeSemantics: true,
      child: SizedBox(
        width: size,
        height: size,
        child: animate && value != null
            ? CountUp(value: value, builder: (context, shown) => gauge(shown))
            : gauge(value ?? 0),
      ),
    );
  }
}

class _GaugePainter extends CustomPainter {
  _GaugePainter({
    required this.fraction,
    required this.color,
    required this.track,
    required this.stroke,
  });

  final double fraction;
  final Color color;
  final Color track;
  final double stroke;

  @override
  void paint(Canvas canvas, Size size) {
    final rect = (Offset.zero & size).deflate(stroke / 2 + 1);
    canvas.drawArc(
      rect,
      0,
      2 * math.pi,
      false,
      Paint()
        ..color = track
        ..style = PaintingStyle.stroke
        ..strokeWidth = stroke,
    );
    if (fraction <= 0) return;
    final sweep = 2 * math.pi * fraction.clamp(0.0, 1.0);
    canvas.drawArc(
      rect,
      -math.pi / 2,
      sweep,
      false,
      Paint()
        ..color = color.withValues(alpha: 0.35)
        ..style = PaintingStyle.stroke
        ..strokeWidth = stroke * 1.8
        ..strokeCap = StrokeCap.round
        ..maskFilter = MaskFilter.blur(BlurStyle.normal, stroke * 0.8),
    );
    canvas.drawArc(
      rect,
      -math.pi / 2,
      sweep,
      false,
      Paint()
        ..shader = SweepGradient(
          startAngle: -math.pi / 2,
          endAngle: -math.pi / 2 + 2 * math.pi,
          colors: [Color.lerp(color, Colors.white, 0.35)!, color],
          transform: const GradientRotation(-math.pi / 2),
        ).createShader(rect)
        ..style = PaintingStyle.stroke
        ..strokeWidth = stroke
        ..strokeCap = StrokeCap.round,
    );
  }

  @override
  bool shouldRepaint(_GaugePainter old) =>
      old.fraction != fraction || old.color != color;
}

/// How many repetitions fell in each tier, as pills. Tiers with none are
/// left out.
class TierBreakdown extends StatelessWidget {
  const TierBreakdown({super.key, required this.totals});

  final SessionTotals totals;

  @override
  Widget build(BuildContext context) {
    return Wrap(
      spacing: 8,
      runSpacing: 8,
      children: [
        if (totals.ok > 0) Pill.success('${totals.ok} good'),
        if (totals.info > 0)
          Pill(
            '${totals.info} to refine',
            foreground: AppColors.info,
            background: AppColors.infoTint,
          ),
        if (totals.amber > 0) Pill.warning('${totals.amber} to work on'),
        if (totals.red > 0)
          Pill(
            '${totals.red} paused for safety',
            foreground: AppColors.error,
            background: AppColors.errorTint,
          ),
      ],
    );
  }
}

String repetitionCount(int count) =>
    count == 1 ? '1 repetition' : '$count repetitions';

/// One session in a list.
class SessionCard extends StatelessWidget {
  const SessionCard({
    super.key,
    required this.session,
    required this.onOpen,
    this.heading,
    this.extra = const [],
  });

  final SessionBrief session;
  final VoidCallback onOpen;

  /// Shown above the exercise name: the patient, in a physiotherapist's list.
  final String? heading;

  /// Further pills, such as why the session was flagged.
  final List<Widget> extra;

  @override
  Widget build(BuildContext context) {
    final text = Theme.of(context).textTheme;
    final totals = session.totals;
    final accent = totals.red > 0 || session.flagReasons.contains('red')
        ? AppColors.severityRed
        : totals.amber > 0 || session.flagReasons.contains('low_score')
        ? AppColors.severityAmber
        : session.formScore != null
        ? AppColors.primaryMint
        : null;
    return AppCard(
      padding: EdgeInsets.zero,
      accent: accent,
      child: InkWell(
        key: Key('open-session-${session.id}'),
        borderRadius: BorderRadius.circular(16),
        onTap: onOpen,
        child: Padding(
          padding: const EdgeInsets.all(20),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              ScoreBadge(score: session.formScore),
              const SizedBox(width: 16),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    if (heading != null)
                      Text(
                        heading!,
                        style: text.bodySmall?.copyWith(
                          color: AppColors.textMuted,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    Text(session.exercise.name, style: text.titleMedium),
                    const SizedBox(height: 2),
                    Text(
                      '${formatDateTime(session.startedAt)}  ·  '
                      '${repetitionCount(session.totals.repetitions)}  ·  '
                      '${formatDuration(session.durationSeconds)}',
                      style: text.bodySmall?.copyWith(
                        color: AppColors.textMuted,
                      ),
                    ),
                    const SizedBox(height: 10),
                    Wrap(
                      spacing: 8,
                      runSpacing: 8,
                      crossAxisAlignment: WrapCrossAlignment.center,
                      children: [
                        ...extra,
                        if (session.isUnderWay)
                          const Pill.neutral('In progress'),
                        if (session.wasLeftOpen)
                          const Pill.neutral('Not finished'),
                        if (session.slowTrackingRepetitions > 0)
                          Pill.warning(
                            '${session.slowTrackingRepetitions} not scored: '
                            'tracking too slow',
                            key: Key('slow-tracking-${session.id}'),
                          ),
                        if (session.formScore == null && !session.isUnderWay)
                          const Pill.neutral('Not scored'),
                        if (!session.isUnderWay)
                          Pill.neutral(
                            painShort(session.painBefore, session.painAfter),
                            key: Key('pain-${session.id}'),
                            icon: Icons.healing_outlined,
                          ),
                        TierBreakdown(totals: session.totals),
                      ],
                    ),
                  ],
                ),
              ),
              Container(
                width: 32,
                height: 32,
                decoration: const BoxDecoration(
                  color: AppColors.primaryTint,
                  shape: BoxShape.circle,
                ),
                child: const Icon(
                  Icons.chevron_right_rounded,
                  color: AppColors.primary,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// Opens one session in full. [load] fetches it; [footer] adds actions for
/// whoever is looking, such as marking it reviewed. With [onMakeReference]
/// (the physiotherapist), repetitions whose angles were kept can be ticked
/// and two of them made the patient's reference for the exercise.
Future<void> showSessionDetail(
  BuildContext context, {
  required Future<SessionDetail> Function() load,
  String? patientName,
  Widget Function(BuildContext context, SessionDetail session)? footer,
  Future<void> Function(SessionDetail session, List<String> repetitionIds)?
  onMakeReference,
  LabelRepetition? onLabel,
}) => showDialog<void>(
  context: context,
  builder: (context) => _SessionDetailDialog(
    load: load,
    patientName: patientName,
    footer: footer,
    onMakeReference: onMakeReference,
    onLabel: onLabel,
  ),
);

/// Saves a physiotherapist's label of a repetition, or removes it (null).
typedef LabelRepetition =
    Future<void> Function(RepetitionDetail repetition, RepetitionLabel? label);

/// How many repetitions make a reference (backend app/personal.py).
const referenceRepetitions = 2;

/// How often the classifier, run beside the reference, agreed with it.
String _secondOpinion(SessionDetail session) {
  final both = [
    for (final r in session.repetitions)
      if (r.judgedCorrect != null && r.classifierCorrect != null) r,
  ];
  if (both.isEmpty) {
    return 'The model ${session.classifierVersion} judged no repetition '
        'beside it.';
  }
  final agreed = both.where((r) => r.judgedCorrect == r.classifierCorrect);
  return 'The model ${session.classifierVersion}, run beside it as a second '
      'opinion, agreed on ${agreed.length} of ${both.length} repetitions.';
}

class _SessionDetailDialog extends StatefulWidget {
  const _SessionDetailDialog({
    required this.load,
    this.patientName,
    this.footer,
    this.onMakeReference,
    this.onLabel,
  });

  final LabelRepetition? onLabel;
  final Future<SessionDetail> Function() load;
  final String? patientName;
  final Widget Function(BuildContext context, SessionDetail session)? footer;
  final Future<void> Function(SessionDetail session, List<String> ids)?
  onMakeReference;

  @override
  State<_SessionDetailDialog> createState() => _SessionDetailDialogState();
}

class _SessionDetailDialogState extends State<_SessionDetailDialog> {
  late Future<SessionDetail> _session = widget.load();

  /// Repetitions ticked to become the reference, by id.
  final _picked = <String>{};
  bool _saving = false;
  String? _referenceError;
  String? _referenceDone;

  String? _labelError;

  Future<void> _label(
    SessionDetail session,
    RepetitionDetail repetition,
  ) async {
    final result = await showDialog<_LabelResult>(
      context: context,
      builder: (context) =>
          _LabelDialog(session: session, repetition: repetition),
    );
    if (result == null || !mounted) return;
    try {
      await widget.onLabel!(repetition, result.label);
      if (!mounted) return;
      setState(() {
        _labelError = null;
        _session = widget.load();
      });
    } on ApiException catch (error) {
      if (mounted) setState(() => _labelError = error.message);
    }
  }

  bool _picking(SessionDetail session) =>
      widget.onMakeReference != null &&
      session.referenceSupported &&
      !session.isUnderWay &&
      session.repetitions.any((r) => r.canBeReference);

  Future<void> _makeReference(SessionDetail session) async {
    final sure = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Make these the reference?'),
        content: Text(
          'Choose only repetitions you saw done correctly. From the next '
          'session on, ${session.exercise.name} is judged by how close each '
          'repetition comes to these two. A reference already set for it is '
          'replaced and kept on record. The safety thresholds still apply.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            key: const Key('confirm-reference'),
            onPressed: () => Navigator.of(context).pop(true),
            child: const Text('Make reference'),
          ),
        ],
      ),
    );
    if (sure != true || !mounted) return;
    setState(() {
      _saving = true;
      _referenceError = null;
      _referenceDone = null;
    });
    try {
      final ids = [
        for (final r in session.repetitions)
          if (_picked.contains(r.id)) r.id,
      ];
      await widget.onMakeReference!(session, ids);
      if (!mounted) return;
      setState(() {
        _picked.clear();
        _referenceDone =
            'Reference saved. The next ${session.exercise.name} session is '
            'judged against it.';
        _session = widget.load();
      });
    } on ApiException catch (error) {
      if (mounted) setState(() => _referenceError = error.message);
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    return Dialog(
      key: const Key('session-detail'),
      insetPadding: const EdgeInsets.all(16),
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 640, maxHeight: 760),
        child: FutureBuilder<SessionDetail>(
          future: _session,
          builder: (context, snapshot) {
            if (snapshot.hasError) {
              final error = snapshot.error;
              return Padding(
                padding: const EdgeInsets.all(24),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    InlineBanner(
                      message: error is ApiException
                          ? error.message
                          : 'Something went wrong. Please try again.',
                    ),
                    const SizedBox(height: 12),
                    Row(
                      mainAxisAlignment: MainAxisAlignment.end,
                      children: [
                        TextButton(
                          onPressed: () => Navigator.of(context).pop(),
                          child: const Text('Close'),
                        ),
                        const SizedBox(width: 8),
                        FilledButton(
                          onPressed: () =>
                              setState(() => _session = widget.load()),
                          child: const Text('Try again'),
                        ),
                      ],
                    ),
                  ],
                ),
              );
            }
            final session = snapshot.data;
            if (session == null) {
              return const SizedBox(
                height: 200,
                child: Center(child: CircularProgressIndicator()),
              );
            }
            return _detail(context, session);
          },
        ),
      ),
    );
  }

  Widget _detail(BuildContext context, SessionDetail session) {
    final text = Theme.of(context).textTheme;
    final sets = <int, List<RepetitionDetail>>{};
    for (final repetition in session.repetitions) {
      sets.putIfAbsent(repetition.setNumber, () => []).add(repetition);
    }
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(24, 20, 12, 12),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              ScoreBadge(score: session.formScore, size: 64),
              const SizedBox(width: 16),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    if (widget.patientName != null)
                      Text(
                        widget.patientName!,
                        style: text.bodySmall?.copyWith(
                          color: AppColors.textMuted,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    Text(session.exercise.name, style: text.titleLarge),
                    const SizedBox(height: 2),
                    Text(
                      '${formatDateTime(session.startedAt)}  ·  '
                      '${formatDuration(session.durationSeconds)}',
                      style: text.bodySmall?.copyWith(
                        color: AppColors.textMuted,
                      ),
                    ),
                    Text(
                      'Prescribed: ${session.sets} sets × ${session.reps} reps',
                      style: text.bodySmall?.copyWith(
                        color: AppColors.textMuted,
                      ),
                    ),
                  ],
                ),
              ),
              IconButton(
                key: const Key('close-session-detail'),
                tooltip: 'Close',
                onPressed: () => Navigator.of(context).pop(),
                icon: const Icon(Icons.close_rounded),
              ),
            ],
          ),
        ),
        const Divider(height: 1),
        Flexible(
          child: SingleChildScrollView(
            padding: const EdgeInsets.all(24),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text(
                  session.formScore == null
                      ? session.isUnderWay
                            ? 'This session is still in progress, so it has no score yet.'
                            : 'There was nothing to score in this session.'
                      : 'Form score ${session.formScore} out of 100, from '
                            '${repetitionCount(session.totals.repetitions)}.',
                  key: const Key('detail-score'),
                  style: text.bodyLarge,
                ),
                const SizedBox(height: 12),
                TierBreakdown(totals: session.totals),
                if (session.repetitions.isNotEmpty) ...[
                  const SizedBox(height: 16),
                  WhatToImprove(
                    key: const Key('detail-improve'),
                    improvements: whatToImprove([
                      for (final repetition in session.repetitions)
                        repetition.feedback,
                    ]),
                    repetitions: session.repetitions.length,
                  ),
                ],
                // Always said, so no answer is never mistaken for no pain
                // (SCRUM-389).
                const SizedBox(height: 12),
                Text(
                  session.painBefore == null && session.painAfter == null
                      ? 'Pain (0 to 10): not answered.'
                      : 'Pain (0 to 10): ${_painText(session.painBefore)} '
                            'before, ${_painText(session.painAfter)} after.',
                  key: const Key('detail-pain'),
                  style: text.bodyMedium,
                ),
                if (session.patientNote != null) ...[
                  const SizedBox(height: 12),
                  _NoteBlock(
                    key: const Key('detail-patient-note'),
                    label: 'Note from the patient',
                    note: session.patientNote!,
                  ),
                ],
                if (session.clinicianNote != null) ...[
                  const SizedBox(height: 12),
                  _NoteBlock(
                    key: const Key('detail-clinician-note'),
                    label: 'Note from the physiotherapist',
                    note: session.clinicianNote!,
                  ),
                ],
                if (session.wasLeftOpen) ...[
                  const SizedBox(height: 12),
                  const InlineBanner(
                    tone: BannerTone.info,
                    message:
                        'This session was not ended in the app. It was closed '
                        'when the next one started.',
                  ),
                ],
                if (session.pauses.isNotEmpty) ...[
                  const SizedBox(height: 16),
                  Text('Pauses', style: text.titleMedium),
                  const SizedBox(height: 4),
                  for (final pause in session.pauses)
                    Padding(
                      padding: const EdgeInsets.symmetric(vertical: 4),
                      child: Row(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          const Icon(
                            Icons.visibility_off_outlined,
                            size: 18,
                            color: AppColors.textMuted,
                          ),
                          const SizedBox(width: 8),
                          Expanded(
                            child: Text(
                              pause.describe(session),
                              key: Key('detail-pause-${pause.id}'),
                              style: text.bodyMedium,
                            ),
                          ),
                        ],
                      ),
                    ),
                ],
                if (session.repetitions.isEmpty) ...[
                  const SizedBox(height: 16),
                  Text(
                    'No repetitions were recorded.',
                    style: text.bodyMedium?.copyWith(
                      color: AppColors.textMuted,
                    ),
                  ),
                ],
                for (final entry in sets.entries) ...[
                  const SizedBox(height: 20),
                  Text('Set ${entry.key}', style: text.titleMedium),
                  const SizedBox(height: 4),
                  for (final repetition in entry.value)
                    _RepetitionRow(
                      checks: session.checks,
                      onLabel: widget.onLabel == null || session.isUnderWay
                          ? null
                          : () => _label(session, repetition),
                      repetition: repetition,
                      exercise: HoloExercise.of(
                        session.exercise.slug,
                        session.exercise.name,
                      ),
                      picked: _picking(session) && repetition.canBeReference
                          ? _picked.contains(repetition.id)
                          : null,
                      onPicked: (on) => setState(() {
                        _referenceDone = null;
                        on
                            ? _picked.add(repetition.id)
                            : _picked.remove(repetition.id);
                      }),
                    ),
                ],
                if (session.scoringVersion != null) ...[
                  const SizedBox(height: 16),
                  Text(
                    session.judgedAgainstReference
                        ? "Judged against the patient's own reference "
                              '(${session.scoringVersion}).'
                        : 'Scored with ${session.scoringVersion}.',
                    key: const Key('detail-scored-with'),
                    style: text.bodySmall?.copyWith(color: AppColors.textMuted),
                  ),
                  if (session.judgedAgainstReference &&
                      session.classifierVersion != null)
                    Text(
                      _secondOpinion(session),
                      key: const Key('detail-second-opinion'),
                      style: text.bodySmall?.copyWith(
                        color: AppColors.textMuted,
                      ),
                    ),
                ],
                if (session.feedbackLatency case final latency?) ...[
                  const SizedBox(height: 4),
                  Text(
                    latency.sentence,
                    key: const Key('detail-feedback-time'),
                    style: text.bodySmall?.copyWith(color: AppColors.textMuted),
                  ),
                ],
                if (_labelError != null) ...[
                  const SizedBox(height: 8),
                  InlineBanner(
                    key: const Key('label-error'),
                    message: _labelError!,
                  ),
                ],
                if (session.checks.any((c) => !c.validated)) ...[
                  const SizedBox(height: 4),
                  Text(
                    'Review only (not yet validated, never shown to the '
                    'patient): '
                    '${session.checks.where((c) => !c.validated).map((c) => c.label).join(', ')}.',
                    key: const Key('detail-review-only'),
                    style: text.bodySmall?.copyWith(color: AppColors.textMuted),
                  ),
                ],
                if (_picking(session)) ...[
                  const SizedBox(height: 16),
                  _ReferencePicker(
                    picked: _picked.length,
                    saving: _saving,
                    error: _referenceError,
                    done: _referenceDone,
                    onMake: () => _makeReference(session),
                  ),
                ],
              ],
            ),
          ),
        ),
        if (widget.footer != null) ...[
          const Divider(height: 1),
          Padding(
            padding: const EdgeInsets.all(16),
            child: widget.footer!(context, session),
          ),
        ],
      ],
    );
  }
}

/// Ticking two repetitions and making them the reference.
class _ReferencePicker extends StatelessWidget {
  const _ReferencePicker({
    required this.picked,
    required this.saving,
    required this.onMake,
    this.error,
    this.done,
  });

  final int picked;
  final bool saving;
  final VoidCallback onMake;
  final String? error;
  final String? done;

  @override
  Widget build(BuildContext context) {
    return Container(
      key: const Key('reference-picker'),
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: AppColors.primaryTint,
        borderRadius: BorderRadius.circular(12),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(
            'Patient reference: tick $referenceRepetitions repetitions you saw '
            'done correctly. Only the first repetitions of a session can be '
            'chosen.',
            style: Theme.of(context).textTheme.bodyMedium,
          ),
          if (error != null) ...[
            const SizedBox(height: 8),
            InlineBanner(key: const Key('reference-error'), message: error!),
          ],
          if (done != null) ...[
            const SizedBox(height: 8),
            InlineBanner(
              key: const Key('reference-done'),
              tone: BannerTone.info,
              message: done!,
            ),
          ],
          const SizedBox(height: 8),
          Align(
            alignment: Alignment.centerRight,
            child: FilledButton(
              key: const Key('make-reference'),
              onPressed: picked == referenceRepetitions && !saving
                  ? onMake
                  : null,
              child: Text(
                picked == referenceRepetitions
                    ? 'Make these the reference'
                    : '$picked of $referenceRepetitions chosen',
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _RepetitionRow extends StatelessWidget {
  const _RepetitionRow({
    required this.repetition,
    this.checks = const [],
    this.exercise,
    this.picked,
    this.onPicked,
    this.onLabel,
  });

  final RepetitionDetail repetition;
  final List<SessionCheck> checks;

  /// Opens the physiotherapist's label of it; null when they cannot label.
  final VoidCallback? onLabel;
  final HoloExercise? exercise;

  /// Whether it is ticked for the reference; null when it cannot be ticked.
  final bool? picked;
  final ValueChanged<bool>? onPicked;

  @override
  Widget build(BuildContext context) {
    final text = Theme.of(context).textTheme;
    final (label, foreground, background) = switch (repetition.tier) {
      FeedbackTier.ok => ('Good', AppColors.success, AppColors.successTint),
      FeedbackTier.info => ('Refine', AppColors.info, AppColors.infoTint),
      FeedbackTier.amber => (
        'Work on',
        AppColors.warning,
        AppColors.warningTint,
      ),
      FeedbackTier.red => ('Paused', AppColors.error, AppColors.errorTint),
    };
    final worst = repetition.feedback.isEmpty
        ? null
        : repetition.feedback.first;
    final tone = switch (repetition.tier) {
      FeedbackTier.red => HoloTone.red,
      FeedbackTier.amber => HoloTone.amber,
      FeedbackTier.info => HoloTone.info,
      FeedbackTier.ok => HoloTone.correct,
    };
    return Container(
      key: Key('detail-rep-${repetition.setNumber}-${repetition.repNumber}'),
      padding: const EdgeInsets.symmetric(vertical: 10),
      decoration: const BoxDecoration(
        border: Border(bottom: BorderSide(color: AppColors.divider)),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (picked != null)
            Checkbox(
              key: Key(
                'pick-rep-${repetition.setNumber}-${repetition.repNumber}',
              ),
              value: picked,
              onChanged: (on) => onPicked?.call(on ?? false),
            ),
          SizedBox(
            width: 28,
            child: Text('${repetition.repNumber}', style: text.titleSmall),
          ),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Wrap(
                  spacing: 6,
                  runSpacing: 4,
                  children: [
                    Pill(label, foreground: foreground, background: background),
                    if (repetition.inReference) const Pill.neutral('Reference'),
                  ],
                ),
                if (repetition.referenceDistance != null) ...[
                  const SizedBox(height: 4),
                  Text(
                    '${repetition.referenceDistance!.toStringAsFixed(1)} from '
                    'the reference: '
                    '${repetition.judgedCorrect == true ? 'done correctly' : 'different from it'}',
                    key: Key(
                      'rep-distance-${repetition.setNumber}-${repetition.repNumber}',
                    ),
                    style: text.bodySmall?.copyWith(color: AppColors.textMuted),
                  ),
                ],
                if (repetition.referenceDistance != null &&
                    repetition.classifierCorrect != null)
                  Text(
                    'Model (second opinion): '
                    '${repetition.classifierCorrect! ? 'correct' : 'incorrect'}'
                    '${repetition.classifierCorrect == repetition.judgedCorrect ? ', agrees' : ', disagrees'}',
                    key: Key(
                      'rep-model-${repetition.setNumber}-${repetition.repNumber}',
                    ),
                    style: text.bodySmall?.copyWith(color: AppColors.textMuted),
                  ),
                if (repetition.feedback.isNotEmpty ||
                    repetition.unmeasured.isNotEmpty)
                  const SizedBox(height: 6),
                for (final item in repetition.feedback)
                  Text(
                    '${item.label}: ${item.message}',
                    style: text.bodyMedium,
                  ),
                if (repetition.unmeasured.isNotEmpty)
                  Text(
                    'Not in view: ${repetition.unmeasured.join(', ').replaceAll('_', ' ')}',
                    style: text.bodySmall?.copyWith(color: AppColors.textMuted),
                  ),
                if (repetition.label case final label?) ...[
                  const SizedBox(height: 4),
                  Text(
                    _labelText(label, checks),
                    key: Key(
                      'rep-label-${repetition.setNumber}-${repetition.repNumber}',
                    ),
                    style: text.bodySmall?.copyWith(
                      color: AppColors.primary,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ],
                if (onLabel != null)
                  Align(
                    alignment: Alignment.centerLeft,
                    child: TextButton.icon(
                      key: Key(
                        'label-rep-${repetition.setNumber}-${repetition.repNumber}',
                      ),
                      style: TextButton.styleFrom(
                        padding: EdgeInsets.zero,
                        visualDensity: VisualDensity.compact,
                      ),
                      onPressed: onLabel,
                      icon: const Icon(Icons.fact_check_outlined, size: 16),
                      label: Text(
                        repetition.label == null ? 'Label' : 'Change label',
                      ),
                    ),
                  ),
                if (repetition.review.isNotEmpty) ...[
                  const SizedBox(height: 4),
                  Text(
                    'Review only, not shown to the patient: '
                    '${repetition.review.map(_reviewText).join('; ')}',
                    key: Key(
                      'rep-review-${repetition.setNumber}-${repetition.repNumber}',
                    ),
                    style: text.bodySmall?.copyWith(
                      color: AppColors.textMuted,
                      fontStyle: FontStyle.italic,
                    ),
                  ),
                ],
              ],
            ),
          ),
          if (worst != null && exercise != null) ...[
            const SizedBox(width: 8),
            SizedBox(
              width: 64,
              height: 80,
              child: HoloStage(
                radius: 12,
                tint: foreground,
                child: HoloFigure(
                  exercise: exercise!,
                  fault: HoloFault.fromCheck(worst.check),
                  tone: tone,
                  pedestal: false,
                  guides: false,
                  animate: false,
                ),
              ),
            ),
          ],
        ],
      ),
    );
  }
}

/// "Your label: incorrect, AMBER (Knee alignment)".
String _labelText(RepetitionLabel label, List<SessionCheck> checks) {
  final names = {for (final c in checks) c.key: c.label};
  final wrong = label.wrongChecks.map((k) => names[k] ?? k).join(', ');
  return 'Physiotherapist label: '
      '${label.correct ? 'done correctly' : 'incorrect'}'
      '${label.tier == null ? '' : ', ${label.tier!.name.toUpperCase()}'}'
      '${wrong.isEmpty ? '' : ' ($wrong)'}'
      '${label.labelledBy.isEmpty ? '' : ' by ${label.labelledBy}'}';
}

/// What the label dialog came to: a label to save, or null to remove it.
class _LabelResult {
  const _LabelResult(this.label);

  final RepetitionLabel? label;
}

/// The physiotherapist's own judgment of one repetition they watched. It is
/// kept beside what the system said, to validate the app on its own
/// patients, and never changes the repetition's tier or score.
class _LabelDialog extends StatefulWidget {
  const _LabelDialog({required this.session, required this.repetition});

  final SessionDetail session;
  final RepetitionDetail repetition;

  @override
  State<_LabelDialog> createState() => _LabelDialogState();
}

class _LabelDialogState extends State<_LabelDialog> {
  late bool? _correct = widget.repetition.label?.correct;
  late FeedbackTier? _tier = widget.repetition.label?.tier;
  late final _wrong = <String>{...?widget.repetition.label?.wrongChecks};
  late final _note = TextEditingController(
    text: widget.repetition.label?.note ?? '',
  );

  @override
  void dispose() {
    _note.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final text = Theme.of(context).textTheme;
    final rep = widget.repetition;
    return AlertDialog(
      key: const Key('label-dialog'),
      title: Text('Set ${rep.setNumber}, repetition ${rep.repNumber}'),
      content: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              'Your own judgment of what you saw. It is kept beside what the '
              'app said, to check the app against physiotherapists, and '
              'changes nothing the patient was told.',
              style: text.bodySmall?.copyWith(color: AppColors.textMuted),
            ),
            const SizedBox(height: 12),
            Text('Done correctly?', style: text.titleSmall),
            const SizedBox(height: 4),
            Wrap(
              spacing: 8,
              children: [
                ChoiceChip(
                  key: const Key('label-correct'),
                  label: const Text('Correct'),
                  selected: _correct == true,
                  onSelected: (_) => setState(() {
                    _correct = true;
                    _wrong.clear();
                  }),
                ),
                ChoiceChip(
                  key: const Key('label-incorrect'),
                  label: const Text('Incorrect'),
                  selected: _correct == false,
                  onSelected: (_) => setState(() => _correct = false),
                ),
              ],
            ),
            const SizedBox(height: 12),
            Text('How serious would you call it?', style: text.titleSmall),
            const SizedBox(height: 4),
            Wrap(
              spacing: 8,
              runSpacing: 4,
              children: [
                for (final tier in FeedbackTier.values)
                  ChoiceChip(
                    key: Key('label-tier-${tier.name}'),
                    label: Text(
                      tier == FeedbackTier.ok
                          ? 'Fine'
                          : tier.name.toUpperCase(),
                    ),
                    selected: _tier == tier,
                    onSelected: (on) =>
                        setState(() => _tier = on ? tier : null),
                  ),
              ],
            ),
            if (_correct == false && widget.session.checks.isNotEmpty) ...[
              const SizedBox(height: 12),
              Text('What went wrong?', style: text.titleSmall),
              for (final check in widget.session.checks)
                CheckboxListTile(
                  key: Key('label-check-${check.key}'),
                  contentPadding: EdgeInsets.zero,
                  dense: true,
                  value: _wrong.contains(check.key),
                  title: Text(check.label),
                  onChanged: (on) => setState(
                    () => on == true
                        ? _wrong.add(check.key)
                        : _wrong.remove(check.key),
                  ),
                ),
            ],
            const SizedBox(height: 8),
            TextField(
              key: const Key('label-note'),
              controller: _note,
              maxLength: 300,
              decoration: const InputDecoration(labelText: 'Note (optional)'),
            ),
          ],
        ),
      ),
      actions: [
        if (rep.label != null)
          TextButton(
            key: const Key('remove-label'),
            onPressed: () =>
                Navigator.of(context).pop(const _LabelResult(null)),
            child: const Text('Remove label'),
          ),
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('Cancel'),
        ),
        FilledButton(
          key: const Key('save-label'),
          onPressed: _correct == null
              ? null
              : () => Navigator.of(context).pop(
                  _LabelResult(
                    RepetitionLabel(
                      correct: _correct!,
                      tier: _tier,
                      wrongChecks: _correct! ? const [] : _wrong.toList(),
                      note: _note.text.trim().isEmpty
                          ? null
                          : _note.text.trim(),
                    ),
                  ),
                ),
          child: const Text('Save label'),
        ),
      ],
    );
  }
}

/// "Trunk lean 25.0 degrees (would be RED)".
String _reviewText(ReviewObservation item) =>
    '${item.label} ${item.value.toStringAsFixed(1)} ${item.unit} '
    '(would be ${item.wouldBe.name.toUpperCase()})';

/// One scored session on the trend, and which way it was scored
/// (SessionBrief.scoredBy): scores produced differently are not joined.
typedef TrendPoint = ({DateTime at, int score, String scoredBy});

/// The trend's points from the last change of scorer on: the only ones that
/// can be compared with each other.
List<TrendPoint> comparableTail(List<TrendPoint> points) {
  if (points.isEmpty) return points;
  var start = points.length - 1;
  while (start > 0 && points[start - 1].scoredBy == points.last.scoredBy) {
    start--;
  }
  return points.sublist(start);
}

/// Form score across sessions. Only sessions that have a score are plotted,
/// at their own date: nothing is drawn for a day without one. Where the way
/// sessions are scored changes (another model, the patient's reference), the
/// line breaks and a dashed mark shows it: the two sides are not comparable.
class TrendChart extends StatelessWidget {
  const TrendChart({super.key, required this.points, this.height = 220});

  /// Oldest first.
  final List<TrendPoint> points;
  final double height;

  @override
  Widget build(BuildContext context) {
    final first = points.isEmpty ? null : points.first;
    final last = points.isEmpty ? null : points.last;
    return Semantics(
      label: points.isEmpty
          ? 'No scored sessions to plot.'
          : 'Form score trend: ${points.length} scored '
                '${points.length == 1 ? 'session' : 'sessions'}, from '
                '${first!.score} on ${formatDate(first.at)} to ${last!.score} '
                'on ${formatDate(last.at)}.',
      child: SizedBox(
        height: height,
        child: CustomPaint(
          painter: _TrendPainter(
            points,
            Theme.of(context).textTheme.bodySmall!,
          ),
          size: Size.infinite,
        ),
      ),
    );
  }
}

class _TrendPainter extends CustomPainter {
  _TrendPainter(this.points, this.labelStyle);

  final List<TrendPoint> points;
  final TextStyle labelStyle;

  @override
  void paint(Canvas canvas, Size size) {
    const left = 32.0, bottom = 22.0, top = 8.0, right = 12.0;
    final plot = Rect.fromLTRB(
      left,
      top,
      size.width - right,
      size.height - bottom,
    );
    final grid = Paint()
      ..color = AppColors.divider
      ..strokeWidth = 1;
    double y(num score) => plot.bottom - plot.height * score / 100;

    for (final mark in const [0, 25, 50, 75, 100]) {
      canvas.drawLine(
        Offset(plot.left, y(mark)),
        Offset(plot.right, y(mark)),
        grid,
      );
      final painter = TextPainter(
        text: TextSpan(
          text: '$mark',
          style: labelStyle.copyWith(color: AppColors.textMuted, fontSize: 11),
        ),
        textDirection: TextDirection.ltr,
      )..layout();
      painter.paint(
        canvas,
        Offset(plot.left - painter.width - 6, y(mark) - painter.height / 2),
      );
    }
    if (points.isEmpty) return;

    final start = points.first.at.millisecondsSinceEpoch;
    final span = points.last.at.millisecondsSinceEpoch - start;
    double x(DateTime at) => span == 0
        ? plot.center.dx
        : plot.left + plot.width * (at.millisecondsSinceEpoch - start) / span;

    // Below 60 is shaded red, 85 and above green: the bands a physio
    // reads a score against.
    canvas.drawRect(
      Rect.fromLTRB(plot.left, y(60), plot.right, plot.bottom),
      Paint()..color = AppColors.severityRed.withValues(alpha: 0.05),
    );
    canvas.drawRect(
      Rect.fromLTRB(plot.left, plot.top, plot.right, y(85)),
      Paint()..color = AppColors.severityGreen.withValues(alpha: 0.06),
    );

    final offsets = [
      for (final point in points) Offset(x(point.at), y(point.score)),
    ];
    // One line per run of sessions scored the same way.
    final runs = <List<Offset>>[];
    for (final (i, at) in offsets.indexed) {
      if (i == 0 || points[i].scoredBy != points[i - 1].scoredBy) {
        if (i > 0) {
          // A dashed mark where the scoring changed.
          final mx = (offsets[i - 1].dx + at.dx) / 2;
          final dash = Paint()
            ..color = AppColors.textMuted
            ..strokeWidth = 1.5;
          for (var dy = plot.top; dy < plot.bottom; dy += 8) {
            canvas.drawLine(
              Offset(mx, dy),
              Offset(mx, (dy + 4).clamp(plot.top, plot.bottom)),
              dash,
            );
          }
        }
        runs.add([]);
      }
      runs.last.add(at);
    }
    for (final run in runs) {
      final path = Path()..moveTo(run.first.dx, run.first.dy);
      for (var i = 1; i < run.length; i++) {
        final a = run[i - 1];
        final b = run[i];
        final mid = (a.dx + b.dx) / 2;
        path.cubicTo(mid, a.dy, mid, b.dy, b.dx, b.dy);
      }
      if (run.length > 1) {
        final fill = Path.from(path)
          ..lineTo(run.last.dx, plot.bottom)
          ..lineTo(run.first.dx, plot.bottom)
          ..close();
        canvas.drawPath(
          fill,
          Paint()
            ..shader = LinearGradient(
              begin: Alignment.topCenter,
              end: Alignment.bottomCenter,
              colors: [
                AppColors.primaryMint.withValues(alpha: 0.22),
                AppColors.primaryMint.withValues(alpha: 0),
              ],
            ).createShader(plot),
        );
      }
      canvas.drawPath(
        path,
        Paint()
          ..color = AppColors.primary
          ..strokeWidth = 3
          ..style = PaintingStyle.stroke
          ..strokeCap = StrokeCap.round
          ..strokeJoin = StrokeJoin.round,
      );
    }
    for (final (i, at) in offsets.indexed) {
      final last = i == offsets.length - 1;
      if (last) {
        canvas.drawCircle(
          at,
          11,
          Paint()..color = AppColors.primaryMint.withValues(alpha: 0.22),
        );
      }
      canvas.drawCircle(at, last ? 7 : 5, Paint()..color = AppColors.surface);
      canvas.drawCircle(
        at,
        last ? 7 : 5,
        Paint()
          ..color = AppColors.primary
          ..style = PaintingStyle.stroke
          ..strokeWidth = last ? 3 : 2.5,
      );
    }

    void dateLabel(DateTime at, {required bool alignRight}) {
      final painter = TextPainter(
        text: TextSpan(
          text: formatDate(at),
          style: labelStyle.copyWith(color: AppColors.textMuted, fontSize: 11),
        ),
        textDirection: TextDirection.ltr,
      )..layout();
      painter.paint(
        canvas,
        Offset(
          alignRight ? plot.right - painter.width : plot.left,
          plot.bottom + 6,
        ),
      );
    }

    dateLabel(points.first.at, alignRight: false);
    if (span != 0) dateLabel(points.last.at, alignRight: true);
  }

  @override
  bool shouldRepaint(_TrendPainter old) => old.points != points;
}

/// A pain rating in words: a missing answer is said, never shown as 0.
String _painText(int? score) => score == null ? 'not answered' : '$score';

/// The pain reported around a session, short enough for a list
/// (SCRUM-389). No answer is said as such, never shown as 0.
String painShort(int? before, int? after) => switch ((before, after)) {
  (null, null) => 'Pain not answered',
  (final b?, null) => 'Pain $b/10 before',
  (null, final a?) => 'Pain $a/10 after',
  (final b?, final a?) => 'Pain $b/10 before, $a/10 after',
};

class _NoteBlock extends StatelessWidget {
  const _NoteBlock({super.key, required this.label, required this.note});

  final String label;
  final String note;

  @override
  Widget build(BuildContext context) {
    final text = Theme.of(context).textTheme;
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: AppColors.surfaceAlt,
        borderRadius: BorderRadius.circular(10),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            label,
            style: text.bodySmall?.copyWith(
              color: AppColors.textMuted,
              fontWeight: FontWeight.w600,
            ),
          ),
          const SizedBox(height: 2),
          Text(note, style: text.bodyMedium),
        ],
      ),
    );
  }
}
