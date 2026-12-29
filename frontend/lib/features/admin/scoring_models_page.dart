import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/api/api_exception.dart';
import '../../core/files/file_picker.dart';
import '../../core/files/file_saver.dart';
import '../../core/theme/app_colors.dart';
import '../../core/widgets/common.dart';
import '../shell/page_widgets.dart';
import 'scoring_models_repository.dart';

/// "91.3%": a share from 0 to 1 as people read it.
String percent(double share) => '${(share * 100).toStringAsFixed(1)}%';

/// A held-out set's name as the server builds it
/// (`REHAB24-6:test:<split>:<build>`), in words.
String describeEvalSet(String evalSet) {
  final parts = evalSet.split(':');
  if ((parts.length != 4 && parts.length != 5) || parts[1] != 'test') {
    return evalSet;
  }
  final split = parts[2].length > 8 ? parts[2].substring(0, 8) : parts[2];
  final described = '${parts[0]} test subjects (split $split)';
  if (parts.length == 4) return described;
  // A reference model's set: filmed the app's way, judged against the first
  // correct repetitions of each recording.
  final count = parts[4].replaceFirst('reference-', '');
  return '$described, judged against $count reference repetitions';
}

/// The admin's view of what scores patients' sessions (US 4.1 and 4.3):
/// every model, how each did against held-out data, and every decision to
/// promote one or to go back. Nothing here changes by itself.
class ScoringModelsPage extends ConsumerStatefulWidget {
  const ScoringModelsPage({super.key});

  @override
  ConsumerState<ScoringModelsPage> createState() => _ScoringModelsPageState();
}

class _ScoringModelsPageState extends ConsumerState<ScoringModelsPage> {
  bool _busy = false;
  String? _error;
  String? _done;

  /// Runs one change, then shows the registry as the server now holds it.
  Future<void> _run(
    Future<ScoringRegistry> Function(ScoringModelsRepository) change,
    String done,
  ) async {
    setState(() {
      _busy = true;
      _error = null;
      _done = null;
    });
    try {
      await change(ref.read(scoringModelsRepositoryProvider));
      ref.invalidate(scoringRegistryProvider);
      if (mounted) setState(() => _done = done);
    } on ApiException catch (error) {
      if (mounted) setState(() => _error = error.message);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  /// The JSON object a file holds; null when it holds anything else.
  static Map<String, dynamic>? _decoded(String text) {
    try {
      final content = jsonDecode(text);
      return content is Map<String, dynamic> ? content : null;
    } on FormatException {
      return null;
    }
  }

  /// Lets the admin choose a JSON file and returns what it holds, or null
  /// (with the reason on screen) when there is nothing usable.
  Future<Map<String, dynamic>?> _pickJson(
    List<String> needs,
    String madeBy,
  ) async {
    setState(() {
      _error = null;
      _done = null;
    });
    try {
      final file = await ref.read(textFilePickerProvider)('.json');
      if (file == null) return null;
      final content = _decoded(file.text);
      if (content == null || needs.any((key) => !content.containsKey(key))) {
        setState(
          () => _error =
              '${file.name} is not a file made by $madeBy. Nothing was sent.',
        );
        return null;
      }
      return content;
    } on PickedFileTooLarge catch (error) {
      setState(() => _error = '${error.name} is too large to be a model.');
    } on FilePickingUnsupported {
      setState(
        () => _error = 'Choosing a file is only available in the browser.',
      );
    }
    return null;
  }

  Future<void> _register() async {
    final registration = await _pickJson(const [
      'record',
      'splits',
    ], 'python -m rehab.export or python -m rehab.personal');
    if (registration == null) return;
    // A classifier comes with its weights; a reference model's numbers are
    // in its record.
    final record = registration['record'];
    final reference =
        record is Map<String, dynamic> && record['kind'] == 'reference';
    if (!reference &&
        !(registration.containsKey('weights_b64') &&
            registration.containsKey('weights_sha256'))) {
      setState(
        () => _error =
            'This file has no weights, and its record does not say it is a '
            'reference model. Nothing was sent.',
      );
      return;
    }
    final version =
        (registration['record'] as Map<String, dynamic>?)?['model_version'];
    await _run(
      (repository) => repository.register(registration),
      '$version is registered as a candidate. It scores nothing until it is promoted.',
    );
  }

  Future<void> _addEvaluation() async {
    final evaluation = await _pickJson(const [
      'model_version',
      'eval_set',
      'metrics',
    ], 'python -m rehab.evaluate');
    if (evaluation == null) return;
    await _run(
      (repository) => repository.addEvaluation(evaluation),
      'The evaluation of ${evaluation['model_version']} is recorded.',
    );
  }

  Future<void> _promote(ScoringRegistry registry, ScoringModel model) async {
    final own = model.latest;
    final current = registry.incumbentFor(model);
    if (current == null) {
      setState(
        () => _error =
            'There is no production model of this kind to compare '
            '${model.version} with.',
      );
      return;
    }
    final theirs = own == null ? null : current.latestOn(own.evalSet);
    final reason = await showDialog<String>(
      context: context,
      builder: (context) => _DecisionDialog(
        title: 'Promote ${model.version}?',
        confirmLabel: 'Promote',
        body: [
          Text(
            model.isReference
                ? 'Patients with a reference will be judged against it by '
                      'this model instead of ${current.version}. Sessions '
                      'already under way keep the model they started with.'
                : 'New sessions will be scored by this model instead of '
                      '${current.version}. Sessions already under way keep '
                      'the model they started with.',
          ),
          const SizedBox(height: 12),
          if (own != null && theirs != null)
            _Comparison(
              model: model,
              own: own,
              current: current,
              theirs: theirs,
            )
          else
            InlineBanner(
              key: const Key('promotion-not-comparable'),
              tone: BannerTone.warning,
              icon: Icons.balance_rounded,
              message: own == null
                  ? 'This model has no evaluation against held-out data, so '
                        'it cannot be promoted.'
                  : '${current.version} has not been evaluated on the same '
                        'held-out set, so the two cannot be compared yet. Add '
                        'that evaluation first; until then this will be refused.',
            ),
        ],
      ),
    );
    if (reason == null) return;
    await _run(
      (repository) => repository.promote(model.version, reason),
      '${model.version} is now the production model.',
    );
  }

  /// Downloads the labelled repetitions and feedback times, without names.
  Future<void> _exportValidation() async {
    setState(() {
      _busy = true;
      _error = null;
      _done = null;
    });
    try {
      final json = await ref
          .read(scoringModelsRepositoryProvider)
          .exportValidation();
      final day = DateTime.now().toIso8601String().substring(0, 10);
      await ref.read(fileSaverProvider)(
        Uint8List.fromList(utf8.encode(json)),
        'physioai-validation-$day.json',
        'application/json',
      );
      if (!mounted) return;
      setState(
        () => _done =
            'Validation data exported, without names. Run '
            'python -m rehab.app_validation --export on it.',
      );
    } on ApiException catch (error) {
      if (mounted) setState(() => _error = error.message);
    } on FileSavingUnsupported {
      if (mounted) {
        setState(
          () => _error = 'Saving a file is only available in the browser.',
        );
      }
    } on FileSavingCancelled {
      // Closed without saving: nothing to say.
    } on FileSavingFailed {
      if (mounted) {
        setState(
          () =>
              _error = 'The file could not be saved there. Try another place.',
        );
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _rollback(ScoringRegistry registry, String target) async {
    final reference =
        registry.models
            .where((m) => m.version == target)
            .firstOrNull
            ?.isReference ??
        false;
    final replaced = reference
        ? registry.referenceProduction
        : registry.production;
    final reason = await showDialog<String>(
      context: context,
      builder: (context) => _DecisionDialog(
        title: 'Go back to $target?',
        confirmLabel: 'Roll back',
        body: [
          Text(
            '$target was the production model before and is put back at once. '
            '${reference ? 'Patients with a reference are judged' : 'New sessions are scored'} '
            'by it instead of $replaced; '
            'sessions already under way keep the model they started with. '
            'Nothing is deleted.',
          ),
        ],
      ),
    );
    if (reason == null) return;
    await _run(
      (repository) => repository.rollback(reason, toVersion: target),
      '$target is the production model again.',
    );
  }

  @override
  Widget build(BuildContext context) {
    final registry = ref.watch(scoringRegistryProvider);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        PageIntro(
          title: 'Scoring models',
          subtitle:
              "What scores patients' sessions, how each model did on people "
              'it was not trained on, and every decision to change it.',
          action: Wrap(
            spacing: 12,
            runSpacing: 8,
            children: [
              OutlinedButton.icon(
                key: const Key('add-evaluation'),
                onPressed: _busy ? null : _addEvaluation,
                icon: const Icon(Icons.fact_check_outlined, size: 18),
                label: const Text('Add an evaluation'),
              ),
              FilledButton.icon(
                key: const Key('register-model'),
                onPressed: _busy ? null : _register,
                icon: const Icon(Icons.upload_file_rounded, size: 18),
                label: const Text('Register a model'),
              ),
            ],
          ),
        ),
        if (_error != null) ...[
          InlineBanner(key: const Key('models-error'), message: _error!),
          const SizedBox(height: 16),
        ],
        if (_done != null) ...[
          InlineBanner(
            key: const Key('models-done'),
            message: _done!,
            tone: BannerTone.success,
          ),
          const SizedBox(height: 16),
        ],
        AsyncSection(
          value: registry,
          onRetry: () => ref.invalidate(scoringRegistryProvider),
          builder: (registry) => Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              _ProductionCard(
                registry: registry,
                onRollback: _busy || registry.rollbackTarget == null
                    ? null
                    : () => _rollback(registry, registry.rollbackTarget!),
              ),
              if (registry.currentReference case final reference?) ...[
                const SizedBox(height: 16),
                _ReferenceCard(
                  model: reference,
                  target: registry.referenceRollbackTarget,
                  onRollback: _busy || registry.referenceRollbackTarget == null
                      ? null
                      : () => _rollback(
                          registry,
                          registry.referenceRollbackTarget!,
                        ),
                ),
              ],
              if (registry.current.latest case final evaluation?
                  when evaluation.byExercise.isNotEmpty) ...[
                const SizedBox(height: 16),
                ExerciseReport(
                  evaluation: evaluation,
                  target: registry.current.targetAgreement ?? 0.85,
                ),
              ],
              const SizedBox(height: 16),
              _ValidationCard(onExport: _busy ? null : _exportValidation),
              const SizedBox(height: 24),
              AppCard(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      'All models',
                      style: Theme.of(context).textTheme.titleLarge,
                    ),
                    const SizedBox(height: 4),
                    Text(
                      'A model is promoted only by an admin, and only if it '
                      'agrees with the expert labels at least as often as the '
                      'current model on the same held-out people.',
                      style: Theme.of(context).textTheme.bodyMedium,
                    ),
                    for (final model in registry.models)
                      _ModelRow(
                        model: model,
                        onPromote: _busy || !model.isCandidate
                            ? null
                            : () => _promote(registry, model),
                        onPutBack: _busy || !model.isRetired
                            ? null
                            : () => _rollback(registry, model.version),
                      ),
                  ],
                ),
              ),
              const SizedBox(height: 24),
              AppCard(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      'Decisions',
                      style: Theme.of(context).textTheme.titleLarge,
                    ),
                    const SizedBox(height: 4),
                    Text(
                      'Every promotion and rollback, kept for good.',
                      style: Theme.of(context).textTheme.bodyMedium,
                    ),
                    const SizedBox(height: 8),
                    if (registry.history.isEmpty)
                      const Center(
                        child: EmptyState(
                          icon: Icons.gavel_rounded,
                          message:
                              'Nothing has been promoted yet. Sessions are '
                              'scored by the rule the app shipped with.',
                        ),
                      )
                    else
                      for (final decision in registry.history)
                        _DecisionRow(decision: decision),
                  ],
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }
}

/// How the production model did on each exercise of its latest held-out
/// evaluation, worst first, against the project's agreement target
/// (SCRUM-272). Shows where the model can be trusted and where it cannot.
class ExerciseReport extends StatelessWidget {
  const ExerciseReport({
    super.key,
    required this.evaluation,
    required this.target,
  });

  final ModelEvaluation evaluation;
  final double target;

  static String _percent(double value) =>
      '${(value * 100).toStringAsFixed(1)}%';

  /// "arm-abduction" as "Arm abduction".
  static String _name(String slug) {
    final words = slug.replaceAll('-', ' ');
    return words.isEmpty ? slug : words[0].toUpperCase() + words.substring(1);
  }

  @override
  Widget build(BuildContext context) {
    final text = Theme.of(context).textTheme;
    final below = evaluation.byExercise.where((e) => e.agreement < target);
    final verdict = below.isEmpty
        ? 'Every exercise meets it.'
        : '${below.length} of ${evaluation.byExercise.length} exercises are '
              'below it.';
    return AppCard(
      key: const Key('exercise-report'),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text('Accuracy by exercise', style: text.titleMedium),
          const SizedBox(height: 4),
          Text(
            'Agreement with the expert labels on ${evaluation.repetitions} '
            'held-out repetitions. Target: ${_percent(target)}. $verdict',
            key: const Key('exercise-report-verdict'),
            style: text.bodySmall?.copyWith(color: AppColors.textMuted),
          ),
          const SizedBox(height: 12),
          SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            child: DataTable(
              headingRowHeight: 36,
              dataRowMinHeight: 36,
              dataRowMaxHeight: 44,
              columns: const [
                DataColumn(label: Text('Exercise')),
                DataColumn(label: Text('Repetitions'), numeric: true),
                DataColumn(label: Text('Agreement'), numeric: true),
                DataColumn(label: Text('Balanced'), numeric: true),
                DataColumn(
                  label: Tooltip(
                    message: 'Correct repetitions the model called incorrect',
                    child: Text('False alarms'),
                  ),
                  numeric: true,
                ),
                DataColumn(
                  label: Tooltip(
                    message: 'Incorrect repetitions the model called correct',
                    child: Text('Missed'),
                  ),
                  numeric: true,
                ),
              ],
              rows: [
                for (final e in evaluation.byExercise)
                  DataRow(
                    key: ValueKey('exercise-row-${e.exercise}'),
                    cells: [
                      DataCell(
                        Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Icon(
                              e.agreement >= target
                                  ? Icons.check_circle_outline
                                  : Icons.warning_amber_rounded,
                              size: 16,
                              color: e.agreement >= target
                                  ? AppColors.success
                                  : AppColors.warning,
                            ),
                            const SizedBox(width: 6),
                            Text(_name(e.exercise)),
                          ],
                        ),
                      ),
                      DataCell(Text('${e.repetitions}')),
                      DataCell(Text(_percent(e.agreement))),
                      DataCell(
                        Text(
                          e.balancedAccuracy == null
                              ? '—'
                              : _percent(e.balancedAccuracy!),
                        ),
                      ),
                      DataCell(Text('${e.falseAlarms ?? '—'}')),
                      DataCell(Text('${e.missed ?? '—'}')),
                    ],
                  ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class _ProductionCard extends StatelessWidget {
  const _ProductionCard({required this.registry, required this.onRollback});

  final ScoringRegistry registry;
  final VoidCallback? onRollback;

  @override
  Widget build(BuildContext context) {
    final current = registry.current;
    final target = registry.rollbackTarget;
    return AppCard(
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Container(
            padding: const EdgeInsets.all(12),
            decoration: BoxDecoration(
              color: AppColors.successTint,
              borderRadius: BorderRadius.circular(12),
            ),
            child: const Icon(
              Icons.verified_outlined,
              color: AppColors.success,
            ),
          ),
          const SizedBox(width: 16),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Text(
                  'Scoring new sessions now',
                  style: TextStyle(fontSize: 13, color: AppColors.textMuted),
                ),
                Text(
                  current.version,
                  key: const Key('production-version'),
                  style: Theme.of(context).textTheme.titleLarge,
                ),
                const SizedBox(height: 4),
                Text(
                  current.kind == 'rule'
                      ? 'The rule the app shipped with: a score from each '
                            "repetition's severity tier. Not trained on data."
                      : 'A classifier trained on REHAB24-6. The severity '
                            'tiers and the safety pause still come from the '
                            'thresholds, never from the model.',
                  style: Theme.of(context).textTheme.bodyMedium,
                ),
              ],
            ),
          ),
          if (target != null) ...[
            const SizedBox(width: 16),
            OutlinedButton.icon(
              key: const Key('roll-back'),
              onPressed: onRollback,
              icon: const Icon(Icons.undo_rounded, size: 18),
              label: Text('Roll back to $target'),
            ),
          ],
        ],
      ),
    );
  }
}

/// How much of the app's own validation data there is, and its export:
/// what REHAB24-6 cannot measure (severity agreement, references across
/// sessions, feedback speed) comes from physiotherapists' labels.
class _ValidationCard extends ConsumerWidget {
  const _ValidationCard({required this.onExport});

  final VoidCallback? onExport;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final summary = ref.watch(validationSummaryProvider);
    final text = Theme.of(context).textTheme;
    return AppCard(
      key: const Key('validation-card'),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text('Validation on our own patients', style: text.titleLarge),
          const SizedBox(height: 4),
          Text(
            'REHAB24-6 cannot say how serious a mistake was, whether a '
            'reference made in one session judges the next one well, or how '
            'fast feedback appears on a real device. Physiotherapists label '
            'repetitions they watched (Label, in any session they open), and '
            'the app times its feedback. Export both, without names, for '
            'python -m rehab.app_validation.',
            style: text.bodyMedium,
          ),
          const SizedBox(height: 12),
          AsyncSection(
            value: summary,
            onRetry: () => ref.invalidate(validationSummaryProvider),
            builder: (s) => Text(
              '${s.labelledRepetitions} labelled '
              '${s.labelledRepetitions == 1 ? 'repetition' : 'repetitions'} '
              'of ${s.labelledPatients} '
              '${s.labelledPatients == 1 ? 'patient' : 'patients'}; '
              '${s.timedSessions} timed '
              '${s.timedSessions == 1 ? 'session' : 'sessions'}.'
              '${s.feedback == null ? '' : ' ${s.feedback!.sentence}'}',
              key: const Key('validation-counts'),
              style: text.bodyMedium,
            ),
          ),
          const SizedBox(height: 12),
          OutlinedButton.icon(
            key: const Key('export-validation'),
            onPressed: onExport,
            icon: const Icon(Icons.download_rounded, size: 18),
            label: const Text('Export validation data'),
          ),
        ],
      ),
    );
  }
}

/// The reference model in production: how a patient with a reference is
/// judged. It is promoted and rolled back on its own, like the scorer.
class _ReferenceCard extends StatelessWidget {
  const _ReferenceCard({
    required this.model,
    required this.target,
    required this.onRollback,
  });

  final ScoringModel model;
  final String? target;
  final VoidCallback? onRollback;

  @override
  Widget build(BuildContext context) {
    final evaluation = model.latest;
    return AppCard(
      key: const Key('reference-production'),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Container(
            padding: const EdgeInsets.all(12),
            decoration: BoxDecoration(
              color: AppColors.primaryTint,
              borderRadius: BorderRadius.circular(12),
            ),
            child: const Icon(
              Icons.person_search_outlined,
              color: AppColors.primary,
            ),
          ),
          const SizedBox(width: 16),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Text(
                  "Judging patients against their own reference",
                  style: TextStyle(fontSize: 13, color: AppColors.textMuted),
                ),
                Text(
                  model.version,
                  key: const Key('reference-production-version'),
                  style: Theme.of(context).textTheme.titleLarge,
                ),
                const SizedBox(height: 4),
                Text(
                  'A patient whose physiotherapist set a reference is judged '
                  'by how close each repetition comes to it'
                  '${evaluation == null ? '' : ': ${(evaluation.agreement * 100).toStringAsFixed(1)}% agreement with the expert labels on ${evaluation.repetitions} held-out repetitions'}. '
                  'The classifier still judges every repetition beside it, as '
                  'a second opinion. The severity tiers and the safety pause '
                  'come from the validated thresholds only.',
                  style: Theme.of(context).textTheme.bodyMedium,
                ),
              ],
            ),
          ),
          if (target != null) ...[
            const SizedBox(width: 16),
            OutlinedButton.icon(
              key: const Key('roll-back-reference'),
              onPressed: onRollback,
              icon: const Icon(Icons.undo_rounded, size: 18),
              label: Text('Roll back to $target'),
            ),
          ],
        ],
      ),
    );
  }
}

class _ModelRow extends StatelessWidget {
  const _ModelRow({
    required this.model,
    required this.onPromote,
    required this.onPutBack,
  });

  final ScoringModel model;
  final VoidCallback? onPromote;
  final VoidCallback? onPutBack;

  @override
  Widget build(BuildContext context) {
    final target = model.targetAgreement;
    final facts = [
      switch (model.kind) {
        'rule' => 'Rule',
        'reference' => "Reference model (judges against the patient's own)",
        _ => 'Trained classifier',
      },
      if (model.trainedOn != null) '${model.trainedOn} training repetitions',
      if (model.exercises.isNotEmpty) '${model.exercises.length} exercises',
      'registered ${formatDate(model.registeredAt)}'
          '${model.registeredBy == null ? '' : ' by ${model.registeredBy}'}',
    ];
    return Container(
      key: Key('model-${model.version}'),
      width: double.infinity,
      margin: const EdgeInsets.only(top: 16),
      padding: const EdgeInsets.only(top: 16),
      decoration: const BoxDecoration(
        border: Border(top: BorderSide(color: AppColors.divider)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Wrap(
            spacing: 12,
            runSpacing: 8,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              Text(
                model.version,
                style: const TextStyle(
                  fontSize: 16,
                  fontWeight: FontWeight.w600,
                ),
              ),
              switch (model.status) {
                'production' => const Pill.success(
                  'In production',
                  icon: Icons.verified_outlined,
                ),
                'candidate' => const Pill.warning('Candidate'),
                _ => const Pill.neutral('Was in production'),
              },
              if (model.isCandidate)
                FilledButton(
                  key: Key('promote-${model.version}'),
                  onPressed: onPromote,
                  child: const Text('Promote'),
                ),
              if (model.isRetired)
                TextButton.icon(
                  key: Key('put-back-${model.version}'),
                  onPressed: onPutBack,
                  icon: const Icon(Icons.undo_rounded, size: 18),
                  label: const Text('Put back'),
                ),
            ],
          ),
          const SizedBox(height: 4),
          Text(
            facts.join(' · '),
            style: const TextStyle(fontSize: 13, color: AppColors.textMuted),
          ),
          const SizedBox(height: 8),
          if (model.evaluations.isEmpty)
            const Text(
              'Not yet evaluated against held-out data.',
              style: TextStyle(fontSize: 14, color: AppColors.textMuted),
            )
          else
            for (final evaluation in model.evaluations)
              Padding(
                padding: const EdgeInsets.only(top: 4),
                child: Wrap(
                  spacing: 12,
                  runSpacing: 4,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    Text(
                      '${percent(evaluation.agreement)} agreement',
                      style: const TextStyle(
                        fontSize: 15,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                    if (target != null)
                      evaluation.agreement >= target
                          ? Pill.success('Meets the ${percent(target)} target')
                          : Pill.warning('Below the ${percent(target)} target'),
                    Text(
                      [
                        'over ${evaluation.repetitions} repetitions',
                        if (evaluation.balancedAccuracy != null)
                          'balanced ${percent(evaluation.balancedAccuracy!)}',
                        describeEvalSet(evaluation.evalSet),
                        formatDate(evaluation.createdAt),
                      ].join(' · '),
                      style: const TextStyle(
                        fontSize: 13,
                        color: AppColors.textMuted,
                      ),
                    ),
                  ],
                ),
              ),
        ],
      ),
    );
  }
}

/// Both models on the same held-out set: what a promotion rests on.
class _Comparison extends StatelessWidget {
  const _Comparison({
    required this.model,
    required this.own,
    required this.current,
    required this.theirs,
  });

  final ScoringModel model;
  final ModelEvaluation own;
  final ScoringModel current;
  final ModelEvaluation theirs;

  @override
  Widget build(BuildContext context) {
    final better = own.agreement >= theirs.agreement;
    final target = model.targetAgreement;
    return Column(
      key: const Key('promotion-comparison'),
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        InlineBanner(
          tone: better ? BannerTone.info : BannerTone.warning,
          icon: Icons.balance_rounded,
          message:
              'On ${describeEvalSet(own.evalSet)}: ${model.version} agrees '
              'with the expert labels ${percent(own.agreement)} of the time, '
              '${current.version} ${percent(theirs.agreement)}.'
              '${better ? '' : ' It does worse, so this will be refused.'}',
        ),
        if (target != null && own.agreement < target) ...[
          const SizedBox(height: 8),
          InlineBanner(
            tone: BannerTone.warning,
            message:
                'It is below the ${percent(target)} agreement the project '
                'aims for. Say in your reason why it should score sessions '
                'anyway.',
          ),
        ],
      ],
    );
  }
}

/// Asks for the reason a decision is recorded with. Pops with it, or with
/// null when the admin backs out.
class _DecisionDialog extends StatefulWidget {
  const _DecisionDialog({
    required this.title,
    required this.confirmLabel,
    required this.body,
  });

  final String title;
  final String confirmLabel;
  final List<Widget> body;

  @override
  State<_DecisionDialog> createState() => _DecisionDialogState();
}

class _DecisionDialogState extends State<_DecisionDialog> {
  final _reason = TextEditingController();

  @override
  void dispose() {
    _reason.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final reason = _reason.text.trim();
    return AlertDialog(
      title: Text(widget.title),
      content: SizedBox(
        width: 480,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              ...widget.body,
              const SizedBox(height: 16),
              TextField(
                key: const Key('decision-reason'),
                controller: _reason,
                maxLength: 300,
                minLines: 2,
                maxLines: 4,
                onChanged: (_) => setState(() {}),
                decoration: const InputDecoration(
                  labelText: 'Reason',
                  helperText: 'Recorded with your name and kept for good.',
                ),
              ),
            ],
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('Cancel'),
        ),
        FilledButton(
          key: const Key('confirm-decision'),
          onPressed: reason.length < 5
              ? null
              : () => Navigator.of(context).pop(reason),
          child: Text(widget.confirmLabel),
        ),
      ],
    );
  }
}

class _DecisionRow extends StatelessWidget {
  const _DecisionRow({required this.decision});

  final ModelDecision decision;

  @override
  Widget build(BuildContext context) {
    final evidence =
        decision.agreement == null || decision.incumbentAgreement == null
        ? null
        : '${percent(decision.agreement!)} against '
              '${percent(decision.incumbentAgreement!)} on the same held-out set';
    return Container(
      padding: const EdgeInsets.symmetric(vertical: 12),
      decoration: const BoxDecoration(
        border: Border(top: BorderSide(color: AppColors.divider)),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(
            decision.isRollback
                ? Icons.undo_rounded
                : Icons.arrow_upward_rounded,
            size: 18,
            color: decision.isRollback ? AppColors.warning : AppColors.success,
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  decision.isRollback
                      ? 'Rolled back to ${decision.modelVersion} from '
                            '${decision.previousVersion}'
                      : 'Promoted ${decision.modelVersion} over '
                            '${decision.previousVersion}',
                  style: const TextStyle(
                    fontSize: 15,
                    fontWeight: FontWeight.w500,
                  ),
                ),
                Text(
                  [
                    '"${decision.reason}"',
                    ?evidence,
                    if (decision.decidedBy != null) 'by ${decision.decidedBy}',
                  ].join(' · '),
                  style: const TextStyle(
                    fontSize: 13,
                    color: AppColors.textMuted,
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(width: 12),
          Text(
            formatDateTime(decision.createdAt),
            style: const TextStyle(fontSize: 13, color: AppColors.textMuted),
          ),
        ],
      ),
    );
  }
}
