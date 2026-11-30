import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/api/api_exception.dart';
import '../../core/theme/app_colors.dart';
import '../../core/widgets/common.dart';
import '../patient/patient_repository.dart';
import '../shell/page_widgets.dart';
import 'feedback_repository.dart';

/// The longest feedback or answer the server accepts.
const _maxLength = 2000;

/// "Feedback" for a patient: send some, and read the answers.
class PatientFeedbackPage extends ConsumerWidget {
  const PatientFeedbackPage({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final mine = ref.watch(myFeedbackProvider);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        const PageIntro(
          title: 'Feedback',
          subtitle:
              'Tell us what works and what does not. Your physiotherapist '
              'and the PhysioAI team read every message.',
        ),
        const _FeedbackForm(),
        const SizedBox(height: 24),
        Text(
          'What you have sent',
          style: Theme.of(context).textTheme.titleLarge,
        ),
        const SizedBox(height: 12),
        AsyncSection(
          value: mine,
          onRetry: () => ref.invalidate(myFeedbackProvider),
          builder: (items) => items.isEmpty
              ? const AppCard(
                  child: EmptyState(
                    icon: Icons.rate_review_outlined,
                    message:
                        'Nothing yet. Your feedback and any answers '
                        'will appear here.',
                  ),
                )
              : Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    for (final item in items)
                      Padding(
                        padding: const EdgeInsets.only(bottom: 12),
                        child: FeedbackCard(item: item),
                      ),
                  ],
                ),
        ),
      ],
    );
  }
}

class _FeedbackForm extends ConsumerStatefulWidget {
  const _FeedbackForm();

  @override
  ConsumerState<_FeedbackForm> createState() => _FeedbackFormState();
}

class _FeedbackFormState extends ConsumerState<_FeedbackForm> {
  final _message = TextEditingController();
  FeedbackCategory _category = FeedbackCategory.app;
  int? _rating;
  String? _sessionId;
  bool _sending = false;
  String? _error;
  bool _sent = false;

  @override
  void dispose() {
    _message.dispose();
    super.dispose();
  }

  bool get _ready =>
      _message.text.trim().isNotEmpty &&
      (_category != FeedbackCategory.session || _sessionId != null);

  Future<void> _submit() async {
    setState(() {
      _sending = true;
      _error = null;
      _sent = false;
    });
    try {
      await ref
          .read(feedbackRepositoryProvider)
          .submit(
            category: _category,
            message: _message.text.trim(),
            rating: _rating,
            sessionId: _category == FeedbackCategory.session
                ? _sessionId
                : null,
          );
      _message.clear();
      ref.invalidate(myFeedbackProvider);
      setState(() {
        _rating = null;
        _sessionId = null;
        _sent = true;
      });
    } on ApiException catch (error) {
      setState(() => _error = error.message);
    } finally {
      if (mounted) setState(() => _sending = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final text = Theme.of(context).textTheme;
    return AppCard(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text('Send feedback', style: text.titleLarge),
          const SizedBox(height: 16),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              for (final category in FeedbackCategory.values)
                ChoiceChip(
                  key: Key('feedback-category-${category.apiValue}'),
                  label: Text(category.label),
                  selected: category == _category,
                  onSelected: (_) => setState(() => _category = category),
                ),
            ],
          ),
          if (_category == FeedbackCategory.session) ...[
            const SizedBox(height: 16),
            _SessionPicker(
              value: _sessionId,
              onChanged: (id) => setState(() => _sessionId = id),
            ),
          ],
          const SizedBox(height: 16),
          Row(
            children: [
              Text('How was it?', style: text.bodyMedium),
              const SizedBox(width: 8),
              for (var star = 1; star <= 5; star++)
                IconButton(
                  key: Key('feedback-star-$star'),
                  tooltip: '$star of 5',
                  visualDensity: VisualDensity.compact,
                  // Tapping the chosen rating again takes it back.
                  onPressed: () =>
                      setState(() => _rating = _rating == star ? null : star),
                  icon: Icon(
                    (_rating ?? 0) >= star
                        ? Icons.star_rounded
                        : Icons.star_outline_rounded,
                    color: AppColors.severityAmber,
                  ),
                ),
              Text(
                _rating == null ? 'Optional' : '$_rating of 5',
                style: text.bodySmall?.copyWith(color: AppColors.textMuted),
              ),
            ],
          ),
          const SizedBox(height: 8),
          TextField(
            key: const Key('feedback-message'),
            controller: _message,
            minLines: 3,
            maxLines: 6,
            maxLength: _maxLength,
            onChanged: (_) => setState(() {}),
            decoration: const InputDecoration(
              hintText: 'What would you like to tell us?',
            ),
          ),
          if (_error != null) ...[
            const SizedBox(height: 8),
            InlineBanner(message: _error!),
          ],
          if (_sent) ...[
            const SizedBox(height: 8),
            const InlineBanner(
              key: Key('feedback-sent'),
              tone: BannerTone.success,
              message: 'Thank you. Your feedback has been sent.',
            ),
          ],
          const SizedBox(height: 12),
          Align(
            alignment: Alignment.centerRight,
            child: FilledButton.icon(
              key: const Key('feedback-submit'),
              onPressed: _ready && !_sending ? _submit : null,
              icon: const Icon(Icons.send_rounded, size: 18),
              label: const Text('Send feedback'),
            ),
          ),
        ],
      ),
    );
  }
}

class _SessionPicker extends ConsumerWidget {
  const _SessionPicker({required this.value, required this.onChanged});

  final String? value;
  final ValueChanged<String?> onChanged;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final sessions = ref.watch(patientSessionsProvider);
    return sessions.when(
      loading: () => const LinearProgressIndicator(),
      error: (_, _) => const InlineBanner(
        message: 'Your sessions could not be loaded. Try again later.',
      ),
      data: (sessions) => sessions.isEmpty
          ? const InlineBanner(
              tone: BannerTone.info,
              message: 'You have not finished a session yet.',
            )
          : DropdownButtonFormField<String>(
              key: const Key('feedback-session'),
              initialValue: value,
              decoration: const InputDecoration(labelText: 'Which session?'),
              items: [
                for (final session in sessions.take(30))
                  DropdownMenuItem(
                    value: session.id,
                    child: Text(
                      '${session.exercise.name}, '
                      '${formatDateTime(session.startedAt)}',
                    ),
                  ),
              ],
              onChanged: onChanged,
            ),
    );
  }
}

/// One piece of feedback and its answer. [onRespond] (staff) adds a button.
class FeedbackCard extends StatelessWidget {
  const FeedbackCard({
    super.key,
    required this.item,
    this.showPatient = false,
    this.onRespond,
  });

  final FeedbackItem item;
  final bool showPatient;
  final VoidCallback? onRespond;

  @override
  Widget build(BuildContext context) {
    final text = Theme.of(context).textTheme;
    return AppCard(
      key: Key('feedback-${item.id}'),
      accent: item.isOpen ? AppColors.severityAmber : AppColors.primaryMint,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Wrap(
            spacing: 8,
            runSpacing: 8,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              if (showPatient)
                Text(item.patient.fullName, style: text.titleMedium),
              Pill.neutral(item.category.label),
              item.isOpen
                  ? const Pill.warning('Open')
                  : const Pill.success('Resolved'),
              if (item.rating != null)
                Pill(
                  '${item.rating} of 5',
                  icon: Icons.star_rounded,
                  foreground: AppColors.severityAmber,
                  background: AppColors.severityAmberBg,
                ),
              Text(
                formatDateTime(item.createdAt),
                style: text.bodySmall?.copyWith(color: AppColors.textMuted),
              ),
            ],
          ),
          if (item.sessionExercise != null) ...[
            const SizedBox(height: 6),
            Text(
              'About the ${item.sessionExercise} session of '
              '${formatDateTime(item.sessionStartedAt!)}',
              style: text.bodySmall?.copyWith(color: AppColors.textMuted),
            ),
          ],
          const SizedBox(height: 10),
          Text(item.message, style: text.bodyLarge),
          if (item.response != null) ...[
            const SizedBox(height: 12),
            Container(
              key: Key('feedback-response-${item.id}'),
              width: double.infinity,
              padding: const EdgeInsets.all(12),
              decoration: BoxDecoration(
                color: AppColors.primaryTint,
                borderRadius: BorderRadius.circular(12),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    'Answer from ${item.respondedBy?.fullName ?? 'the team'}',
                    style: text.bodySmall?.copyWith(
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                  const SizedBox(height: 4),
                  Text(item.response!),
                ],
              ),
            ),
          ],
          if (onRespond != null) ...[
            const SizedBox(height: 12),
            Align(
              alignment: Alignment.centerRight,
              child: OutlinedButton.icon(
                key: Key('respond-${item.id}'),
                onPressed: onRespond,
                icon: const Icon(Icons.reply_rounded, size: 18),
                label: Text(item.response == null ? 'Answer' : 'Edit answer'),
              ),
            ),
          ],
        ],
      ),
    );
  }
}

/// "Patient Feedback" for staff: a physiotherapist's own patients, or
/// (with [admin]) every patient.
class StaffFeedbackPage extends ConsumerStatefulWidget {
  const StaffFeedbackPage({super.key, required this.admin});

  final bool admin;

  @override
  ConsumerState<StaffFeedbackPage> createState() => _StaffFeedbackPageState();
}

class _StaffFeedbackPageState extends ConsumerState<StaffFeedbackPage> {
  String _state = 'open';

  ({bool admin, String state}) get _query =>
      (admin: widget.admin, state: _state);

  void _refresh() {
    for (final state in const ['open', 'resolved', 'all']) {
      ref.invalidate(
        staffFeedbackProvider((admin: widget.admin, state: state)),
      );
    }
  }

  Future<void> _respond(FeedbackItem item) async {
    final answered = await showDialog<bool>(
      context: context,
      builder: (context) => _RespondDialog(item: item, admin: widget.admin),
    );
    if (answered == true) _refresh();
  }

  @override
  Widget build(BuildContext context) {
    final items = ref.watch(staffFeedbackProvider(_query));
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        PageIntro(
          title: 'Patient Feedback',
          subtitle: widget.admin
              ? 'What every patient has told us, and the answers they got.'
              : 'What your patients have told you. Answer to let them know '
                    'it was heard.',
          action: SegmentedButton<String>(
            key: const Key('feedback-state'),
            segments: const [
              ButtonSegment(value: 'open', label: Text('Open')),
              ButtonSegment(value: 'resolved', label: Text('Resolved')),
              ButtonSegment(value: 'all', label: Text('All')),
            ],
            selected: {_state},
            showSelectedIcon: false,
            onSelectionChanged: (selected) =>
                setState(() => _state = selected.single),
          ),
        ),
        AsyncSection(
          value: items,
          onRetry: _refresh,
          builder: (items) => items.isEmpty
              ? AppCard(
                  child: EmptyState(
                    key: const Key('feedback-none'),
                    icon: Icons.rate_review_outlined,
                    message: _state == 'open'
                        ? 'No open feedback. All caught up.'
                        : 'No feedback here yet.',
                  ),
                )
              : Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    for (final item in items)
                      Padding(
                        padding: const EdgeInsets.only(bottom: 12),
                        child: FeedbackCard(
                          item: item,
                          showPatient: true,
                          onRespond: () => _respond(item),
                        ),
                      ),
                  ],
                ),
        ),
      ],
    );
  }
}

class _RespondDialog extends ConsumerStatefulWidget {
  const _RespondDialog({required this.item, required this.admin});

  final FeedbackItem item;
  final bool admin;

  @override
  ConsumerState<_RespondDialog> createState() => _RespondDialogState();
}

class _RespondDialogState extends ConsumerState<_RespondDialog> {
  late final _response = TextEditingController(text: widget.item.response);
  bool _resolve = true;
  bool _sending = false;
  String? _error;

  @override
  void dispose() {
    _response.dispose();
    super.dispose();
  }

  Future<void> _send() async {
    setState(() {
      _sending = true;
      _error = null;
    });
    try {
      await ref
          .read(feedbackRepositoryProvider)
          .respond(
            admin: widget.admin,
            id: widget.item.id,
            response: _response.text.trim(),
            resolve: _resolve,
          );
      if (mounted) Navigator.of(context).pop(true);
    } on ApiException catch (error) {
      setState(() {
        _error = error.message;
        _sending = false;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      key: const Key('respond-dialog'),
      title: Text('Answer ${widget.item.patient.fullName}'),
      content: SizedBox(
        width: 480,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(
              widget.item.message,
              style: const TextStyle(color: AppColors.textMuted),
            ),
            const SizedBox(height: 16),
            TextField(
              key: const Key('respond-text'),
              controller: _response,
              minLines: 3,
              maxLines: 6,
              maxLength: _maxLength,
              onChanged: (_) => setState(() {}),
              decoration: const InputDecoration(hintText: 'Your answer'),
            ),
            CheckboxListTile(
              key: const Key('respond-resolve'),
              contentPadding: EdgeInsets.zero,
              value: _resolve,
              onChanged: (value) => setState(() => _resolve = value ?? true),
              title: const Text('Mark as resolved'),
              controlAffinity: ListTileControlAffinity.leading,
            ),
            if (_error != null) InlineBanner(message: _error!),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: _sending ? null : () => Navigator.of(context).pop(false),
          child: const Text('Cancel'),
        ),
        FilledButton(
          key: const Key('respond-send'),
          onPressed: _sending || _response.text.trim().isEmpty ? null : _send,
          child: const Text('Send answer'),
        ),
      ],
    );
  }
}
