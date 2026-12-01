import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../../core/animations.dart';
import '../../core/api/api_exception.dart';
import '../../core/theme/app_colors.dart';
import '../../core/widgets/common.dart';
import '../../core/widgets/hologram/holo_figure.dart';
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
}) => showDialog<void>(
  context: context,
  builder: (context) => _SessionDetailDialog(
    load: load,
    patientName: patientName,
    footer: footer,
    onMakeReference: onMakeReference,
  ),
);

/// How many repetitions make a reference (backend app/personal.py).
const referenceRepetitions = 2;

class _SessionDetailDialog extends StatefulWidget {
  const _SessionDetailDialog({
    required this.load,
    this.patientName,
    this.footer,
    this.onMakeReference,
  });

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
                if (session.painBefore != null ||
                    session.painAfter != null) ...[
                  const SizedBox(height: 12),
                  Text(
                    'Pain (0 to 10): ${_painText(session.painBefore)} before, '
                    '${_painText(session.painAfter)} after.',
                    key: const Key('detail-pain'),
                    style: text.bodyMedium,
                  ),
                ],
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
    this.exercise,
    this.picked,
    this.onPicked,
  });

  final RepetitionDetail repetition;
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

/// One scored session on the trend.
typedef TrendPoint = ({DateTime at, int score});

/// Form score across sessions. Only sessions that have a score are plotted,
/// at their own date: nothing is drawn for a day without one.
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
    final path = Path()..moveTo(offsets.first.dx, offsets.first.dy);
    for (var i = 1; i < offsets.length; i++) {
      final a = offsets[i - 1];
      final b = offsets[i];
      final mid = (a.dx + b.dx) / 2;
      path.cubicTo(mid, a.dy, mid, b.dy, b.dx, b.dy);
    }
    if (offsets.length > 1) {
      final fill = Path.from(path)
        ..lineTo(offsets.last.dx, plot.bottom)
        ..lineTo(offsets.first.dx, plot.bottom)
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
