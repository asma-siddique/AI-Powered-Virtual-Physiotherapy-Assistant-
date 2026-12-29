import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/api/api_exception.dart';
import '../../core/theme/app_colors.dart';
import '../../core/widgets/common.dart';
import '../shell/page_widgets.dart';
import 'appointment_widgets.dart';
import 'appointments_repository.dart';

/// "Appointments" for a patient: the visits they have, and finding a
/// physiotherapist to visit, their own first.
class PatientAppointmentsPage extends ConsumerWidget {
  const PatientAppointmentsPage({super.key});

  Future<void> _book(
    BuildContext context,
    WidgetRef ref,
    ClinicCardData clinic,
  ) async {
    final asked = await showDialog<bool>(
      context: context,
      builder: (context) => BookingDialog(clinic: clinic),
    );
    if (asked != true || !context.mounted) return;
    ref
      ..invalidate(patientAppointmentsProvider)
      ..invalidate(clinicSearchProvider);
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(
          'Request sent. ${clinic.physiotherapist.fullName} will answer it, '
          'and you will get a notification.',
        ),
      ),
    );
  }

  Future<void> _cancel(
    BuildContext context,
    WidgetRef ref,
    Appointment item,
  ) async {
    final done = await confirmWithNote(
      context,
      title: 'Cancel this appointment?',
      message:
          '${item.physiotherapist.fullName}, ${clinicWhen(item.clinicTime)}. '
          'They will be told.',
      noteLabel: 'Reason (optional)',
      confirmLabel: 'Cancel appointment',
      dismissLabel: 'Keep it',
      action: (note) =>
          ref.read(appointmentsRepositoryProvider).patientCancel(item.id, note),
    );
    if (done) {
      ref
        ..invalidate(patientAppointmentsProvider)
        ..invalidate(clinicSearchProvider);
    }
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final text = Theme.of(context).textTheme;
    final mine = ref.watch(patientAppointmentsProvider);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        const PageIntro(
          title: 'Appointments',
          subtitle: 'Meet a physiotherapist in person, at their clinic.',
        ),
        Text('Your appointments', style: text.titleLarge),
        const SizedBox(height: 12),
        AsyncSection(
          value: mine,
          onRetry: () => ref.invalidate(patientAppointmentsProvider),
          builder: (items) {
            // The server lists the latest first; what is ahead reads better
            // the soonest first.
            final open = items.where((a) => a.isOpen).toList().reversed;
            return Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                if (open.isEmpty)
                  const InlineBanner(
                    key: Key('no-appointments'),
                    tone: BannerTone.info,
                    icon: Icons.event_outlined,
                    message:
                        'You have no appointment coming up. Choose a '
                        'physiotherapist below to ask for one.',
                  ),
                for (final item in open)
                  Padding(
                    padding: const EdgeInsets.only(bottom: 12),
                    child: AppointmentCard(
                      item: item,
                      forPhysio: false,
                      actions: [
                        OutlinedButton(
                          key: Key('cancel-${item.id}'),
                          onPressed: () => _cancel(context, ref, item),
                          child: Text(
                            item.status == AppointmentStatus.pending
                                ? 'Cancel request'
                                : 'Cancel appointment',
                          ),
                        ),
                      ],
                    ),
                  ),
                EarlierAppointments(
                  items: [
                    for (final item in items)
                      if (!item.isOpen) item,
                  ],
                  forPhysio: false,
                ),
              ],
            );
          },
        ),
        const SizedBox(height: 28),
        Text('Find a physiotherapist', style: text.titleLarge),
        const SizedBox(height: 12),
        AsyncSection(
          value: ref.watch(localityProvider),
          onRetry: () => ref.invalidate(localityProvider),
          builder: (place) => Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              _LocalityForm(place: place),
              const SizedBox(height: 16),
              AsyncSection(
                value: ref.watch(clinicSearchProvider),
                onRetry: () => ref.invalidate(clinicSearchProvider),
                builder: (found) => _Results(
                  place: place,
                  found: found,
                  onBook: (clinic) => _book(context, ref, clinic),
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }
}

/// The patient says where they are. Their device's location is never asked
/// for.
class _LocalityForm extends ConsumerStatefulWidget {
  const _LocalityForm({required this.place});

  final Locality place;

  @override
  ConsumerState<_LocalityForm> createState() => _LocalityFormState();
}

class _LocalityFormState extends ConsumerState<_LocalityForm> {
  late String? _city = widget.place.city;
  late final _area = TextEditingController(text: widget.place.locality);
  bool _busy = false;
  String? _error;

  @override
  void dispose() {
    _area.dispose();
    super.dispose();
  }

  Future<void> _search() async {
    setState(() {
      _busy = true;
      _error = null;
    });
    final area = _area.text.trim();
    try {
      await ref
          .read(appointmentsRepositoryProvider)
          .saveLocality(_city!, area.isEmpty ? null : area);
      ref
        ..invalidate(localityProvider)
        ..invalidate(clinicSearchProvider);
    } on ApiException catch (error) {
      if (mounted) setState(() => _error = error.message);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) => AppCard(
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        ResponsiveRow(
          breakpoint: 560,
          gap: 16,
          children: [
            LabeledField(
              label: 'Your city',
              child: DropdownButtonFormField<String>(
                key: const Key('patient-city'),
                initialValue: _city,
                isExpanded: true,
                hint: const Text('Choose a city'),
                items: [
                  for (final city in widget.place.cities)
                    DropdownMenuItem(value: city, child: Text(city)),
                ],
                onChanged: (city) => setState(() => _city = city),
              ),
            ),
            LabeledField(
              label: 'Your area (optional)',
              child: TextField(
                key: const Key('patient-area'),
                controller: _area,
                maxLength: 80,
                decoration: const InputDecoration(
                  hintText: 'For example Gulberg',
                  counterText: '',
                ),
                onSubmitted: (_) => _city == null || _busy ? null : _search(),
              ),
            ),
          ],
        ),
        if (_error != null) ...[
          const SizedBox(height: 12),
          InlineBanner(message: _error!),
        ],
        const SizedBox(height: 16),
        Align(
          alignment: Alignment.centerRight,
          child: FilledButton.icon(
            key: const Key('find-clinics'),
            onPressed: _city == null || _busy ? null : _search,
            icon: const Icon(Icons.search_rounded, size: 18),
            label: const Text('Search'),
          ),
        ),
      ],
    ),
  );
}

class _Results extends StatelessWidget {
  const _Results({
    required this.place,
    required this.found,
    required this.onBook,
  });

  final Locality place;
  final ClinicSearch found;
  final ValueChanged<ClinicCardData> onBook;

  @override
  Widget build(BuildContext context) {
    final text = Theme.of(context).textTheme;
    final own = found.assignedClinic;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (own != null) ...[
          Text('Your physiotherapist', style: text.titleMedium),
          const SizedBox(height: 8),
          _ClinicCard(clinic: own, own: true, onBook: () => onBook(own)),
          const SizedBox(height: 20),
        ] else if (found.assigned != null) ...[
          InlineBanner(
            key: const Key('own-not-in-person'),
            tone: BannerTone.info,
            message:
                '${found.assigned!.fullName}, your physiotherapist, does not '
                'see patients in person at the moment. You can visit another '
                'one; ${found.assigned!.fullName} still looks after your plan.',
          ),
          const SizedBox(height: 20),
        ],
        if (place.city == null)
          const InlineBanner(
            key: Key('choose-city'),
            tone: BannerTone.info,
            icon: Icons.place_outlined,
            message: 'Choose your city to see who is near you.',
          )
        else ...[
          Text(
            '${own == null ? 'Physiotherapists' : 'Others'} in ${place.city}',
            style: text.titleMedium,
          ),
          const SizedBox(height: 8),
          if (found.others.isEmpty)
            AppCard(
              child: EmptyState(
                key: const Key('no-clinics'),
                icon: Icons.location_off_outlined,
                message:
                    'Nobody ${own == null ? '' : 'else '}in ${place.city} '
                    'takes in-person appointments yet.\n'
                    'Try a city near you.',
              ),
            ),
          for (final clinic in found.others)
            Padding(
              padding: const EdgeInsets.only(bottom: 12),
              child: _ClinicCard(clinic: clinic, onBook: () => onBook(clinic)),
            ),
        ],
      ],
    );
  }
}

class _ClinicCard extends StatelessWidget {
  const _ClinicCard({
    required this.clinic,
    required this.onBook,
    this.own = false,
  });

  final ClinicCardData clinic;
  final VoidCallback onBook;
  final bool own;

  @override
  Widget build(BuildContext context) {
    final text = Theme.of(context).textTheme;
    final free = clinic.nextFree;
    return AppCard(
      key: Key('clinic-${clinic.physiotherapist.id}'),
      padding: const EdgeInsets.all(20),
      accent: own ? AppColors.primaryMint : null,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Wrap(
            spacing: 10,
            runSpacing: 6,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              Text(clinic.physiotherapist.fullName, style: text.titleMedium),
              if (clinic.inLocality)
                const Pill.success('In your area', icon: Icons.near_me_rounded),
            ],
          ),
          if (clinic.specialization != null)
            Text(
              clinic.specialization!,
              style: text.bodyMedium?.copyWith(color: AppColors.textMuted),
            ),
          FactLine(
            Icons.place_outlined,
            '${clinic.clinicName}, ${clinic.address}, '
            '${clinic.locality}, ${clinic.city}',
          ),
          FactLine(Icons.schedule_rounded, describeHours(clinic.hours)),
          if (clinic.phone != null)
            FactLine(Icons.phone_outlined, clinic.phone!),
          FactLine(
            Icons.event_available_outlined,
            free == null
                ? 'No free time in the next four weeks'
                : 'Next free: ${clinicWhen(free)} '
                      '(${clinic.visitMinutes} minutes)',
          ),
          const SizedBox(height: 14),
          FilledButton(
            key: Key('book-${clinic.physiotherapist.id}'),
            onPressed: free == null ? null : onBook,
            child: const Text('Choose a time'),
          ),
        ],
      ),
    );
  }
}

/// Choosing a day and a time, and saying why. True once it was asked for.
class BookingDialog extends ConsumerStatefulWidget {
  const BookingDialog({super.key, required this.clinic});

  final ClinicCardData clinic;

  @override
  ConsumerState<BookingDialog> createState() => _BookingDialogState();
}

class _BookingDialogState extends ConsumerState<BookingDialog> {
  final _reason = TextEditingController();
  DateTime? _day;

  /// The first days only, until asked: four weeks of buttons would push the
  /// times off a phone's screen.
  static const _firstDays = 6;
  bool _allDays = false;
  Slot? _slot;
  bool _busy = false;
  String? _error;

  String get _physioId => widget.clinic.physiotherapist.id;

  @override
  void dispose() {
    _reason.dispose();
    super.dispose();
  }

  Future<void> _request() async {
    setState(() {
      _busy = true;
      _error = null;
    });
    final reason = _reason.text.trim();
    try {
      await ref
          .read(appointmentsRepositoryProvider)
          .request(_physioId, _slot!, reason.isEmpty ? null : reason);
      if (mounted) Navigator.of(context).pop(true);
    } on ApiException catch (error) {
      if (!mounted) return;
      setState(() {
        _error = error.message;
        _busy = false;
        // Someone else may have been faster: show what is still free.
        if (error.code == 'time_taken') _slot = null;
      });
      if (error.code == 'time_taken') ref.invalidate(slotsProvider(_physioId));
    }
  }

  @override
  Widget build(BuildContext context) {
    final text = Theme.of(context).textTheme;
    final name = widget.clinic.physiotherapist.fullName;
    return AlertDialog(
      key: const Key('booking-dialog'),
      title: Text('See $name in person'),
      content: SizedBox(
        width: 520,
        child: SingleChildScrollView(
          child: AsyncSection(
            value: ref.watch(slotsProvider(_physioId)),
            onRetry: () => ref.invalidate(slotsProvider(_physioId)),
            builder: (days) {
              if (days.isEmpty) {
                return const EmptyState(
                  icon: Icons.event_busy_outlined,
                  message: 'No free time in the next four weeks.',
                );
              }
              final day = days.firstWhere(
                (d) => d.day == _day,
                orElse: () => days.first,
              );
              return Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Text('1. Choose a day', style: text.titleSmall),
                  const SizedBox(height: 8),
                  Wrap(
                    spacing: 8,
                    runSpacing: 8,
                    children: [
                      for (final (index, option) in days.indexed)
                        if (_allDays || index < _firstDays)
                          ChoiceChip(
                            key: Key('day-$index'),
                            label: Text(shortDay(option.day)),
                            selected: option == day,
                            onSelected: (_) => setState(() {
                              _day = option.day;
                              _slot = null;
                            }),
                          ),
                      if (!_allDays && days.length > _firstDays)
                        TextButton(
                          key: const Key('more-days'),
                          onPressed: () => setState(() => _allDays = true),
                          child: const Text('More days'),
                        ),
                    ],
                  ),
                  const SizedBox(height: 16),
                  Text('2. Choose a time', style: text.titleSmall),
                  const SizedBox(height: 8),
                  Wrap(
                    spacing: 8,
                    runSpacing: 8,
                    children: [
                      for (final slot in day.slots)
                        ChoiceChip(
                          key: Key('time-${slot.time}'),
                          label: Text(slot.time),
                          selected: slot.startsAt == _slot?.startsAt,
                          onSelected: (_) => setState(() => _slot = slot),
                        ),
                    ],
                  ),
                  const SizedBox(height: 16),
                  LabeledField(
                    label: '3. Why do you want this visit? (optional)',
                    helper:
                        '$name will see your name and what you write here. '
                        'Your exercise sessions are shown only to the '
                        'physiotherapist who looks after your plan.',
                    child: TextField(
                      key: const Key('visit-reason'),
                      controller: _reason,
                      minLines: 2,
                      maxLines: 4,
                      maxLength: maxNoteLength,
                      decoration: const InputDecoration(
                        hintText: 'For example: my knee is swollen',
                      ),
                    ),
                  ),
                  if (_error != null) ...[
                    const SizedBox(height: 12),
                    InlineBanner(message: _error!),
                  ],
                ],
              );
            },
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: _busy ? null : () => Navigator.of(context).pop(false),
          child: const Text('Close'),
        ),
        FilledButton(
          key: const Key('request-visit'),
          onPressed: _slot == null || _busy ? null : _request,
          child: Text(
            _slot == null ? 'Ask for this time' : 'Ask for ${_slot!.time}',
          ),
        ),
      ],
    );
  }
}
