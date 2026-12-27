import 'package:flutter/material.dart';

import '../../core/api/api_exception.dart';
import '../../core/theme/app_colors.dart';
import '../../core/widgets/common.dart';
import 'appointments_repository.dart';

/// An icon and a line of text, for the facts on a card.
class FactLine extends StatelessWidget {
  const FactLine(this.icon, this.text, {super.key});

  final IconData icon;
  final String text;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.only(top: 6),
    child: Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Icon(icon, size: 18, color: AppColors.textMuted),
        const SizedBox(width: 8),
        Expanded(child: Text(text)),
      ],
    ),
  );
}

/// One appointment, as either side sees it.
class AppointmentCard extends StatelessWidget {
  const AppointmentCard({
    super.key,
    required this.item,
    required this.forPhysio,
    this.actions = const [],
  });

  final Appointment item;

  /// The physiotherapist sees who is coming; the patient sees where to go.
  final bool forPhysio;
  final List<Widget> actions;

  Pill get _status => switch (item.status) {
    AppointmentStatus.pending when item.unanswered => const Pill.neutral(
      'Not answered in time',
    ),
    AppointmentStatus.pending => Pill.warning(
      forPhysio ? 'Needs your answer' : 'Waiting for an answer',
      icon: Icons.hourglass_empty_rounded,
    ),
    AppointmentStatus.accepted => const Pill.success(
      'Confirmed',
      icon: Icons.check_rounded,
    ),
    AppointmentStatus.rejected => const Pill.neutral('Declined'),
    AppointmentStatus.cancelled => const Pill.neutral('Cancelled'),
  };

  String? get _cancelled => switch (item.cancelledBy) {
    'patient' => forPhysio ? 'Cancelled by the patient.' : 'You cancelled it.',
    'physiotherapist' =>
      forPhysio ? 'You cancelled it.' : 'Cancelled by the physiotherapist.',
    'system' => 'Cancelled because the account was closed.',
    _ => null,
  };

  @override
  Widget build(BuildContext context) {
    final text = Theme.of(context).textTheme;
    final notes = [
      if (item.reason != null) ('Reason for the visit', item.reason!),
      if (item.answerNote != null)
        (
          forPhysio ? 'Your note' : 'Note from the physiotherapist',
          item.answerNote!,
        ),
      if (item.cancelNote != null) ('Why it was cancelled', item.cancelNote!),
    ];
    return AppCard(
      key: Key('appointment-${item.id}'),
      padding: const EdgeInsets.all(20),
      accent: !item.isOpen
          ? AppColors.border
          : item.status == AppointmentStatus.pending
          ? AppColors.severityAmber
          : AppColors.severityGreen,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Wrap(
            spacing: 10,
            runSpacing: 8,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              Text(clinicWhen(item.clinicTime), style: text.titleMedium),
              _status,
              if (forPhysio && !item.assigned)
                const Pill.neutral('Not one of your patients'),
            ],
          ),
          FactLine(
            Icons.person_outline_rounded,
            forPhysio ? item.patient.fullName : item.physiotherapist.fullName,
          ),
          FactLine(
            Icons.place_outlined,
            '${item.clinicName}, ${item.address}, '
            '${item.locality}, ${item.city}',
          ),
          if (!forPhysio && item.phone != null)
            FactLine(Icons.phone_outlined, item.phone!),
          if (_cancelled case final cancelled?)
            FactLine(Icons.event_busy_outlined, cancelled),
          for (final (label, note) in notes) ...[
            const SizedBox(height: 10),
            Text(
              label,
              style: text.bodySmall?.copyWith(color: AppColors.textMuted),
            ),
            Text(note),
          ],
          if (actions.isNotEmpty) ...[
            const SizedBox(height: 14),
            Wrap(spacing: 8, runSpacing: 8, children: actions),
          ],
        ],
      ),
    );
  }
}

/// The appointments that are over or off, folded away.
class EarlierAppointments extends StatelessWidget {
  const EarlierAppointments({
    super.key,
    required this.items,
    required this.forPhysio,
  });

  final List<Appointment> items;
  final bool forPhysio;

  @override
  Widget build(BuildContext context) {
    if (items.isEmpty) return const SizedBox.shrink();
    return Theme(
      data: Theme.of(context).copyWith(dividerColor: Colors.transparent),
      child: ExpansionTile(
        key: const Key('earlier-appointments'),
        tilePadding: EdgeInsets.zero,
        title: Text('Earlier appointments (${items.length})'),
        children: [
          for (final item in items)
            Padding(
              padding: const EdgeInsets.only(bottom: 12),
              child: SizedBox(
                width: double.infinity,
                child: AppointmentCard(item: item, forPhysio: forPhysio),
              ),
            ),
        ],
      ),
    );
  }
}

/// Asks for an optional note, then runs [action]. A refusal stays in the
/// dialog, where it can be read. True once it went through.
Future<bool> confirmWithNote(
  BuildContext context, {
  required String title,
  required String message,
  required String noteLabel,
  required String confirmLabel,
  required String dismissLabel,
  required Future<void> Function(String? note) action,
}) async =>
    await showDialog<bool>(
      context: context,
      builder: (context) => _NoteDialog(
        title: title,
        message: message,
        noteLabel: noteLabel,
        confirmLabel: confirmLabel,
        dismissLabel: dismissLabel,
        action: action,
      ),
    ) ??
    false;

class _NoteDialog extends StatefulWidget {
  const _NoteDialog({
    required this.title,
    required this.message,
    required this.noteLabel,
    required this.confirmLabel,
    required this.dismissLabel,
    required this.action,
  });

  final String title;
  final String message;
  final String noteLabel;
  final String confirmLabel;
  final String dismissLabel;
  final Future<void> Function(String? note) action;

  @override
  State<_NoteDialog> createState() => _NoteDialogState();
}

class _NoteDialogState extends State<_NoteDialog> {
  final _note = TextEditingController();
  bool _busy = false;
  String? _error;

  @override
  void dispose() {
    _note.dispose();
    super.dispose();
  }

  Future<void> _confirm() async {
    setState(() {
      _busy = true;
      _error = null;
    });
    final note = _note.text.trim();
    try {
      await widget.action(note.isEmpty ? null : note);
      if (mounted) Navigator.of(context).pop(true);
    } on ApiException catch (error) {
      if (!mounted) return;
      setState(() {
        _error = error.message;
        _busy = false;
      });
    }
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
    title: Text(widget.title),
    content: SizedBox(
      width: 440,
      child: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(widget.message),
            const SizedBox(height: 16),
            LabeledField(
              label: widget.noteLabel,
              child: TextField(
                key: const Key('note-text'),
                controller: _note,
                minLines: 2,
                maxLines: 4,
                maxLength: maxNoteLength,
              ),
            ),
            if (_error != null) InlineBanner(message: _error!),
          ],
        ),
      ),
    ),
    actions: [
      TextButton(
        onPressed: _busy ? null : () => Navigator.of(context).pop(false),
        child: Text(widget.dismissLabel),
      ),
      FilledButton(
        key: const Key('note-confirm'),
        onPressed: _busy ? null : _confirm,
        child: Text(widget.confirmLabel),
      ),
    ],
  );
}
