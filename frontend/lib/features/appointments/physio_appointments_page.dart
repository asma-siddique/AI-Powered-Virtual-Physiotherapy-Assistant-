import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../core/api/api_exception.dart';
import '../../core/theme/app_colors.dart';
import '../../core/widgets/common.dart';
import '../shell/page_widgets.dart';
import 'appointment_widgets.dart';
import 'appointments_repository.dart';

/// "Appointments" for a physiotherapist: requests to answer, visits ahead,
/// and whether, where and when they meet patients in person.
class PhysioAppointmentsPage extends ConsumerStatefulWidget {
  const PhysioAppointmentsPage({super.key, this.showSettings = false});

  /// Opens on the clinic settings instead of the list.
  final bool showSettings;

  @override
  ConsumerState<PhysioAppointmentsPage> createState() =>
      _PhysioAppointmentsPageState();
}

class _PhysioAppointmentsPageState
    extends ConsumerState<PhysioAppointmentsPage> {
  late bool _settings = widget.showSettings;

  @override
  Widget build(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      PageIntro(
        title: 'Appointments',
        subtitle: 'Patients who want to meet you in person.',
        action: SegmentedButton<bool>(
          key: const Key('appointments-view'),
          segments: const [
            ButtonSegment(value: false, label: Text('Appointments')),
            ButtonSegment(value: true, label: Text('Clinic settings')),
          ],
          selected: {_settings},
          showSelectedIcon: false,
          onSelectionChanged: (selected) =>
              setState(() => _settings = selected.single),
        ),
      ),
      if (_settings)
        AsyncSection(
          value: ref.watch(clinicProvider),
          onRetry: () => ref.invalidate(clinicProvider),
          builder: (clinic) => ClinicForm(clinic: clinic),
        )
      else
        _Appointments(onOpenSettings: () => setState(() => _settings = true)),
    ],
  );
}

class _Appointments extends ConsumerWidget {
  const _Appointments({required this.onOpenSettings});

  final VoidCallback onOpenSettings;

  Future<void> _answer(
    BuildContext context,
    WidgetRef ref,
    Appointment item, {
    required String title,
    required String label,
    required String dismiss,
    required String noteLabel,
    required Future<void> Function(AppointmentsRepository, String?) action,
  }) async {
    final done = await confirmWithNote(
      context,
      title: title,
      message: '${item.patient.fullName}, ${clinicWhen(item.clinicTime)}.',
      noteLabel: noteLabel,
      confirmLabel: label,
      dismissLabel: dismiss,
      action: (note) => action(ref.read(appointmentsRepositoryProvider), note),
    );
    if (done) ref.invalidate(physioAppointmentsProvider);
  }

  List<Widget> _actions(
    BuildContext context,
    WidgetRef ref,
    Appointment item,
  ) => [
    if (item.status == AppointmentStatus.pending) ...[
      FilledButton(
        key: Key('accept-${item.id}'),
        onPressed: () => _answer(
          context,
          ref,
          item,
          title: 'Accept this appointment?',
          label: 'Accept',
          dismiss: 'Not yet',
          noteLabel: 'Note to the patient (optional)',
          action: (repository, note) => repository.accept(item.id, note),
        ),
        child: const Text('Accept'),
      ),
      OutlinedButton(
        key: Key('reject-${item.id}'),
        onPressed: () => _answer(
          context,
          ref,
          item,
          title: 'Decline this request?',
          label: 'Decline',
          dismiss: 'Not yet',
          noteLabel: 'Note to the patient (optional)',
          action: (repository, note) => repository.reject(item.id, note),
        ),
        child: const Text('Decline'),
      ),
    ] else
      OutlinedButton(
        key: Key('cancel-${item.id}'),
        onPressed: () => _answer(
          context,
          ref,
          item,
          title: 'Cancel this appointment?',
          label: 'Cancel appointment',
          dismiss: 'Keep it',
          noteLabel: 'Reason for the patient (optional)',
          action: (repository, note) => repository.physioCancel(item.id, note),
        ),
        child: const Text('Cancel appointment'),
      ),
    // Someone else's patient has no page here: a visit does not open their
    // records.
    if (item.assigned)
      TextButton(
        key: Key('open-patient-${item.id}'),
        onPressed: () => context.go('/physio/patients/${item.patient.id}'),
        child: const Text('Open patient'),
      ),
  ];

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final text = Theme.of(context).textTheme;
    final offers = ref.watch(clinicProvider).valueOrNull?.offersInPerson;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (offers == false) ...[
          const InlineBanner(
            key: Key('not-in-person'),
            tone: BannerTone.info,
            message:
                'You are not available for physical appointments, so patients '
                'cannot ask to visit you.',
          ),
          const SizedBox(height: 8),
          Align(
            alignment: Alignment.centerLeft,
            child: TextButton(
              key: const Key('open-clinic-settings'),
              onPressed: onOpenSettings,
              child: const Text('Set up in-person appointments'),
            ),
          ),
          const SizedBox(height: 16),
        ],
        AsyncSection(
          value: ref.watch(physioAppointmentsProvider),
          onRetry: () => ref.invalidate(physioAppointmentsProvider),
          builder: (items) {
            final open = items.where((a) => a.isOpen).toList().reversed;
            Widget section(String title, String none, AppointmentStatus of) {
              final rows = open.where((a) => a.status == of).toList();
              return Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Text('$title (${rows.length})', style: text.titleLarge),
                  const SizedBox(height: 12),
                  if (rows.isEmpty)
                    Text(
                      none,
                      style: text.bodyMedium?.copyWith(
                        color: AppColors.textMuted,
                      ),
                    ),
                  for (final item in rows)
                    Padding(
                      padding: const EdgeInsets.only(bottom: 12),
                      child: AppointmentCard(
                        item: item,
                        forPhysio: true,
                        actions: _actions(context, ref, item),
                      ),
                    ),
                  const SizedBox(height: 24),
                ],
              );
            }

            return Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                section(
                  'Requests to answer',
                  'No requests are waiting.',
                  AppointmentStatus.pending,
                ),
                section(
                  'Confirmed visits',
                  'No visits are coming up.',
                  AppointmentStatus.accepted,
                ),
                EarlierAppointments(
                  items: [
                    for (final item in items)
                      if (!item.isOpen) item,
                  ],
                  forPhysio: true,
                ),
              ],
            );
          },
        ),
      ],
    );
  }
}

/// "Available for Physical Appointments", and the clinic's details.
class ClinicForm extends ConsumerStatefulWidget {
  const ClinicForm({super.key, required this.clinic});

  final Clinic clinic;

  @override
  ConsumerState<ClinicForm> createState() => _ClinicFormState();
}

class _ClinicFormState extends ConsumerState<ClinicForm> {
  late bool _offers = widget.clinic.offersInPerson;
  late final _specialization = _field(widget.clinic.specialization);
  late final _name = _field(widget.clinic.clinicName);
  late final _address = _field(widget.clinic.address);
  late final _area = _field(widget.clinic.locality);
  late final _phone = _field(widget.clinic.phone);
  late String? _city = widget.clinic.city;
  late int _minutes = widget.clinic.visitMinutes;
  late final List<HoursWindow> _hours = List.of(widget.clinic.hours);
  bool _busy = false;
  bool _saved = false;
  String? _error;

  static TextEditingController _field(String? value) =>
      TextEditingController(text: value);

  @override
  void dispose() {
    for (final field in [_specialization, _name, _address, _area, _phone]) {
      field.dispose();
    }
    super.dispose();
  }

  /// What is still missing before patients can visit, or null.
  String? get _missing {
    if (!_offers) return null;
    final missing = [
      if (_name.text.trim().isEmpty) 'the clinic\'s name',
      if (_address.text.trim().isEmpty) 'the address',
      if (_city == null) 'the city',
      if (_area.text.trim().isEmpty) 'the area',
      if (_hours.isEmpty) 'the hours you see patients',
    ];
    return missing.isEmpty ? null : 'Still needed: ${missing.join(', ')}.';
  }

  void _edit(VoidCallback change) => setState(() {
    change();
    _saved = false;
  });

  Future<void> _save() async {
    setState(() {
      _busy = true;
      _saved = false;
      _error = null;
    });
    String? text(TextEditingController field) =>
        field.text.trim().isEmpty ? null : field.text.trim();
    try {
      await ref
          .read(appointmentsRepositoryProvider)
          .saveClinic(
            Clinic(
              offersInPerson: _offers,
              specialization: text(_specialization),
              clinicName: text(_name),
              address: text(_address),
              city: _city,
              locality: text(_area),
              phone: text(_phone),
              visitMinutes: _minutes,
              hours: _hours,
              cities: widget.clinic.cities,
              visitLengths: widget.clinic.visitLengths,
            ),
          );
      ref.invalidate(clinicProvider);
      if (mounted) setState(() => _saved = true);
    } on ApiException catch (error) {
      if (mounted) setState(() => _error = error.message);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Widget _text(
    String key,
    String label,
    TextEditingController controller, {
    String? helper,
    String? hint,
    int maxLength = 120,
  }) => LabeledField(
    label: label,
    helper: helper,
    child: TextField(
      key: Key(key),
      controller: controller,
      maxLength: maxLength,
      decoration: InputDecoration(hintText: hint, counterText: ''),
      onChanged: (_) => _edit(() {}),
    ),
  );

  @override
  Widget build(BuildContext context) {
    final text = Theme.of(context).textTheme;
    final missing = _missing;
    return AppCard(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          SwitchListTile(
            key: const Key('offers-in-person'),
            contentPadding: EdgeInsets.zero,
            title: Text(
              'Available for Physical Appointments',
              style: text.titleMedium,
            ),
            subtitle: Text(
              _offers
                  ? 'Patients near you can find your clinic and ask for a '
                        'time. Nothing is booked until you accept.'
                  : 'You only see patients online. Your details are kept, but '
                        'nobody can find them.',
            ),
            value: _offers,
            onChanged: (value) => _edit(() => _offers = value),
          ),
          const Divider(height: 32),
          ResponsiveRow(
            breakpoint: 640,
            gap: 16,
            children: [
              _text(
                'clinic-name',
                'Clinic name',
                _name,
                hint: 'For example City Physio Clinic',
              ),
              _text(
                'clinic-specialization',
                'Your specialization (optional)',
                _specialization,
                hint: 'For example sports injuries',
              ),
            ],
          ),
          const SizedBox(height: 16),
          _text('clinic-address', 'Full address', _address, maxLength: 300),
          const SizedBox(height: 16),
          ResponsiveRow(
            breakpoint: 640,
            gap: 16,
            children: [
              LabeledField(
                label: 'City',
                child: DropdownButtonFormField<String>(
                  key: const Key('clinic-city'),
                  initialValue: _city,
                  isExpanded: true,
                  hint: const Text('Choose a city'),
                  items: [
                    for (final city in widget.clinic.cities)
                      DropdownMenuItem(value: city, child: Text(city)),
                  ],
                  onChanged: (city) => _edit(() => _city = city),
                ),
              ),
              _text(
                'clinic-area',
                'Area',
                _area,
                hint: 'For example Gulberg',
                maxLength: 80,
              ),
              _text(
                'clinic-phone',
                'Clinic phone (optional)',
                _phone,
                helper: 'Patients see this number.',
                maxLength: 20,
              ),
            ],
          ),
          const SizedBox(height: 24),
          Text('When you see patients', style: text.titleMedium),
          const SizedBox(height: 4),
          Text(
            'Patients are offered the free times in these hours. A time '
            'someone has asked for is not offered to anyone else.',
            style: text.bodySmall?.copyWith(color: AppColors.textMuted),
          ),
          const SizedBox(height: 8),
          for (var day = 0; day < 7; day++)
            _DayHours(
              day: day,
              windows: [
                for (final window in _hours)
                  if (window.weekday == day) window,
              ],
              onChanged: (windows) => _edit(() {
                _hours
                  ..removeWhere((w) => w.weekday == day)
                  ..addAll(windows);
              }),
            ),
          const SizedBox(height: 16),
          Wrap(
            spacing: 16,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              const Text('Length of a visit'),
              DropdownButton<int>(
                key: const Key('visit-minutes'),
                value: _minutes,
                items: [
                  for (final length in widget.clinic.visitLengths)
                    DropdownMenuItem(
                      value: length,
                      child: Text('$length minutes'),
                    ),
                ],
                onChanged: (value) => _edit(() => _minutes = value!),
              ),
            ],
          ),
          const SizedBox(height: 16),
          if (missing != null)
            InlineBanner(
              key: const Key('clinic-missing'),
              tone: BannerTone.info,
              message: missing,
            ),
          if (_error != null)
            InlineBanner(key: const Key('clinic-error'), message: _error!),
          if (_saved)
            InlineBanner(
              key: const Key('clinic-saved'),
              tone: BannerTone.success,
              message: _offers
                  ? 'Saved. Patients can now ask to visit you.'
                  : 'Saved. Appointments already made are not changed.',
            ),
          const SizedBox(height: 16),
          Align(
            alignment: Alignment.centerRight,
            child: FilledButton(
              key: const Key('save-clinic'),
              onPressed: _busy || missing != null ? null : _save,
              child: const Text('Save'),
            ),
          ),
        ],
      ),
    );
  }
}

/// One weekday's hours: none, one stretch, or several with a break between.
class _DayHours extends StatelessWidget {
  const _DayHours({
    required this.day,
    required this.windows,
    required this.onChanged,
  });

  final int day;
  final List<HoursWindow> windows;
  final ValueChanged<List<HoursWindow>> onChanged;

  // Every half hour from 06:00 to 23:00.
  static final _times = [
    for (var minutes = 6 * 60; minutes <= 23 * 60; minutes += 30)
      '${(minutes ~/ 60).toString().padLeft(2, '0')}:'
          '${(minutes % 60).toString().padLeft(2, '0')}',
  ];

  void _add() {
    // After the last stretch of the day when there is one.
    final after = windows.isEmpty ? null : _times.indexOf(windows.last.end);
    final start = after == null ? _times.indexOf('16:00') : after + 2;
    if (start >= _times.length - 1) return;
    onChanged([
      ...windows,
      HoursWindow(
        weekday: day,
        start: _times[start],
        end: _times[(start + 6).clamp(start + 1, _times.length - 1)],
      ),
    ]);
  }

  @override
  Widget build(BuildContext context) {
    Widget time(int index, {required bool start}) {
      final window = windows[index];
      final value = start ? window.start : window.end;
      return DropdownButton<String>(
        key: Key('hours-$day-$index-${start ? 'start' : 'end'}'),
        value: value,
        items: [
          for (final option in {..._times, value}.toList()..sort())
            DropdownMenuItem(value: option, child: Text(option)),
        ],
        onChanged: (chosen) => onChanged([
          for (final (i, other) in windows.indexed)
            i != index
                ? other
                : HoursWindow(
                    weekday: day,
                    start: start ? chosen! : other.start,
                    end: start ? other.end : chosen!,
                  ),
        ]),
      );
    }

    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 4),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SizedBox(
            width: 96,
            child: Padding(
              padding: const EdgeInsets.only(top: 12),
              child: Text(weekdayNames[day]),
            ),
          ),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                if (windows.isEmpty)
                  const Padding(
                    padding: EdgeInsets.only(top: 12),
                    child: Text(
                      'Closed',
                      style: TextStyle(color: AppColors.textMuted),
                    ),
                  ),
                for (final index in windows.indexed.map((e) => e.$1))
                  Wrap(
                    crossAxisAlignment: WrapCrossAlignment.center,
                    children: [
                      time(index, start: true),
                      const Padding(
                        padding: EdgeInsets.symmetric(horizontal: 8),
                        child: Text('to'),
                      ),
                      time(index, start: false),
                      IconButton(
                        key: Key('hours-$day-$index-remove'),
                        tooltip: 'Remove these hours',
                        onPressed: () => onChanged([
                          for (final (i, other) in windows.indexed)
                            if (i != index) other,
                        ]),
                        icon: const Icon(Icons.close_rounded, size: 18),
                      ),
                    ],
                  ),
              ],
            ),
          ),
          IconButton(
            key: Key('hours-$day-add'),
            tooltip: 'Add hours on ${weekdayNames[day]}',
            onPressed: _add,
            icon: const Icon(Icons.add_rounded, color: AppColors.primary),
          ),
        ],
      ),
    );
  }
}
