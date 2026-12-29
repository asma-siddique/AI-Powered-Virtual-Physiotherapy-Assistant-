import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/api/api_client.dart';
import '../auth/auth_models.dart';

/// The longest reason or note the server accepts
/// (backend app/appointment_schemas.py).
const maxNoteLength = 500;

const weekdayNames = [
  'Monday',
  'Tuesday',
  'Wednesday',
  'Thursday',
  'Friday',
  'Saturday',
  'Sunday',
];

const _months = [
  'Jan',
  'Feb',
  'Mar',
  'Apr',
  'May',
  'Jun',
  'Jul',
  'Aug',
  'Sep',
  'Oct',
  'Nov',
  'Dec',
];

/// "Mon 4 Jan", from a date on the clinic's clock.
String shortDay(DateTime day) =>
    '${weekdayNames[day.weekday - 1].substring(0, 3)} '
    '${day.day} ${_months[day.month - 1]}';

/// "Mon 4 Jan, 16:00": a time on the clinic's clock, as it is, whatever the
/// clock of this device says.
String clinicWhen(DateTime clinicTime) {
  String two(int n) => n.toString().padLeft(2, '0');
  return '${shortDay(clinicTime)}, '
      '${two(clinicTime.hour)}:${two(clinicTime.minute)}';
}

/// A stretch of one weekday when a clinic sees patients.
class HoursWindow {
  const HoursWindow({
    required this.weekday,
    required this.start,
    required this.end,
  });

  factory HoursWindow.fromJson(Map<String, dynamic> json) => HoursWindow(
    weekday: json['weekday'] as int,
    start: json['start'] as String,
    end: json['end'] as String,
  );

  /// Monday 0 to Sunday 6.
  final int weekday;

  /// "16:00", on the clinic's clock.
  final String start;
  final String end;

  Map<String, dynamic> toJson() => {
    'weekday': weekday,
    'start': start,
    'end': end,
  };
}

/// "Mon, Tue 16:00–19:00 · Sat 10:00–13:00".
String describeHours(List<HoursWindow> hours) {
  final days = <String, List<String>>{};
  for (final window in hours) {
    (days['${window.start}–${window.end}'] ??= []).add(
      weekdayNames[window.weekday].substring(0, 3),
    );
  }
  return [
    for (final entry in days.entries) '${entry.value.join(', ')} ${entry.key}',
  ].join(' · ');
}

/// A physiotherapist's own clinic settings.
class Clinic {
  const Clinic({
    required this.offersInPerson,
    required this.visitMinutes,
    required this.hours,
    required this.cities,
    required this.visitLengths,
    this.specialization,
    this.clinicName,
    this.address,
    this.city,
    this.locality,
    this.phone,
  });

  factory Clinic.fromJson(Map<String, dynamic> json) => Clinic(
    offersInPerson: json['offers_in_person'] as bool,
    specialization: json['specialization'] as String?,
    clinicName: json['clinic_name'] as String?,
    address: json['address'] as String?,
    city: json['city'] as String?,
    locality: json['locality'] as String?,
    phone: json['phone'] as String?,
    visitMinutes: json['visit_minutes'] as int,
    hours: _hours(json['hours']),
    cities: (json['cities'] as List<dynamic>).cast<String>(),
    visitLengths: (json['visit_lengths'] as List<dynamic>).cast<int>(),
  );

  final bool offersInPerson;
  final String? specialization;
  final String? clinicName;
  final String? address;
  final String? city;
  final String? locality;
  final String? phone;
  final int visitMinutes;
  final List<HoursWindow> hours;

  /// What the form offers to choose from.
  final List<String> cities;
  final List<int> visitLengths;

  Map<String, dynamic> toJson() => {
    'offers_in_person': offersInPerson,
    'specialization': specialization,
    'clinic_name': clinicName,
    'address': address,
    'city': city,
    'locality': locality,
    'phone': phone,
    'visit_minutes': visitMinutes,
    'hours': [for (final window in hours) window.toJson()],
  };
}

List<HoursWindow> _hours(Object? json) => [
  for (final item in json! as List<dynamic>)
    HoursWindow.fromJson(item as Map<String, dynamic>),
];

/// Where a patient looks for a physiotherapist.
class Locality {
  const Locality({required this.cities, this.city, this.locality});

  factory Locality.fromJson(Map<String, dynamic> json) => Locality(
    city: json['city'] as String?,
    locality: json['locality'] as String?,
    cities: (json['cities'] as List<dynamic>).cast<String>(),
  );

  /// None until the patient has said it.
  final String? city;
  final String? locality;
  final List<String> cities;
}

/// A physiotherapist a patient can visit.
class ClinicCardData {
  const ClinicCardData({
    required this.physiotherapist,
    required this.clinicName,
    required this.address,
    required this.city,
    required this.locality,
    required this.visitMinutes,
    required this.hours,
    this.specialization,
    this.phone,
    this.inLocality = false,
    this.nextFree,
  });

  factory ClinicCardData.fromJson(Map<String, dynamic> json) => ClinicCardData(
    physiotherapist: PersonRef.fromJson(
      json['physiotherapist'] as Map<String, dynamic>,
    ),
    specialization: json['specialization'] as String?,
    clinicName: json['clinic_name'] as String,
    address: json['address'] as String,
    city: json['city'] as String,
    locality: json['locality'] as String,
    phone: json['phone'] as String?,
    visitMinutes: json['visit_minutes'] as int,
    hours: _hours(json['hours']),
    inLocality: json['in_locality'] as bool,
    nextFree: json['next_free'] == null
        ? null
        : DateTime.parse(json['next_free'] as String),
  );

  final PersonRef physiotherapist;
  final String? specialization;
  final String clinicName;
  final String address;
  final String city;
  final String locality;
  final String? phone;
  final int visitMinutes;
  final List<HoursWindow> hours;

  /// In the patient's own area, not only in their city.
  final bool inLocality;

  /// On the clinic's clock; none when it is fully booked.
  final DateTime? nextFree;
}

class ClinicSearch {
  const ClinicSearch({
    required this.others,
    this.assigned,
    this.assignedClinic,
  });

  factory ClinicSearch.fromJson(Map<String, dynamic> json) => ClinicSearch(
    assigned: json['assigned'] == null
        ? null
        : PersonRef.fromJson(json['assigned'] as Map<String, dynamic>),
    assignedClinic: json['assigned_clinic'] == null
        ? null
        : ClinicCardData.fromJson(
            json['assigned_clinic'] as Map<String, dynamic>,
          ),
    others: [
      for (final item in json['others'] as List<dynamic>)
        ClinicCardData.fromJson(item as Map<String, dynamic>),
    ],
  );

  /// The patient's own physiotherapist, and their clinic if they see
  /// patients in person.
  final PersonRef? assigned;
  final ClinicCardData? assignedClinic;

  /// Everyone else in the city, the patient's area first.
  final List<ClinicCardData> others;
}

class Slot {
  const Slot({required this.startsAt, required this.time});

  /// Sent back to the server as it came.
  final String startsAt;

  /// "16:00", on the clinic's clock.
  final String time;
}

class SlotDay {
  const SlotDay({required this.day, required this.slots});

  factory SlotDay.fromJson(Map<String, dynamic> json) => SlotDay(
    day: DateTime.parse(json['day'] as String),
    slots: [
      for (final slot in (json['slots'] as List<dynamic>).cast<Map>())
        Slot(
          startsAt: slot['starts_at'] as String,
          time: slot['time'] as String,
        ),
    ],
  );

  final DateTime day;
  final List<Slot> slots;
}

enum AppointmentStatus {
  pending,
  accepted,
  rejected,
  cancelled;

  static AppointmentStatus parse(String value) => values.byName(value);
}

class Appointment {
  const Appointment({
    required this.id,
    required this.patient,
    required this.physiotherapist,
    required this.status,
    required this.clinicTime,
    required this.clinicName,
    required this.address,
    required this.city,
    required this.locality,
    required this.isOpen,
    this.unanswered = false,
    this.assigned = false,
    this.phone,
    this.reason,
    this.answerNote,
    this.cancelledBy,
    this.cancelNote,
  });

  factory Appointment.fromJson(Map<String, dynamic> json) => Appointment(
    id: json['id'] as String,
    patient: PersonRef.fromJson(json['patient'] as Map<String, dynamic>),
    physiotherapist: PersonRef.fromJson(
      json['physiotherapist'] as Map<String, dynamic>,
    ),
    status: AppointmentStatus.parse(json['status'] as String),
    clinicTime: DateTime.parse(json['clinic_time'] as String),
    clinicName: json['clinic_name'] as String,
    address: json['address'] as String,
    city: json['city'] as String,
    locality: json['locality'] as String,
    phone: json['phone'] as String?,
    reason: json['reason'] as String?,
    answerNote: json['answer_note'] as String?,
    cancelledBy: json['cancelled_by'] as String?,
    cancelNote: json['cancel_note'] as String?,
    isOpen: json['is_open'] as bool,
    unanswered: json['unanswered'] as bool,
    assigned: json['assigned'] as bool,
  );

  final String id;
  final PersonRef patient;
  final PersonRef physiotherapist;
  final AppointmentStatus status;

  /// The start, on the clinic's clock.
  final DateTime clinicTime;
  final String clinicName;
  final String address;
  final String city;
  final String locality;
  final String? phone;

  /// Why the patient wants the visit.
  final String? reason;
  final String? answerNote;

  /// patient | physiotherapist | system.
  final String? cancelledBy;
  final String? cancelNote;

  /// Still ahead and still on.
  final bool isOpen;

  /// Its time came before the physiotherapist answered.
  final bool unanswered;

  /// Whether the patient is one of this physiotherapist's own.
  final bool assigned;
}

final appointmentsRepositoryProvider = Provider<AppointmentsRepository>(
  (ref) => AppointmentsRepository(ref.watch(apiClientProvider)),
);

final localityProvider = FutureProvider.autoDispose<Locality>(
  (ref) => ref.watch(appointmentsRepositoryProvider).locality(),
);

final clinicSearchProvider = FutureProvider.autoDispose<ClinicSearch>(
  (ref) => ref.watch(appointmentsRepositoryProvider).search(),
);

/// The free times of one physiotherapist's clinic.
final slotsProvider = FutureProvider.autoDispose.family<List<SlotDay>, String>(
  (ref, physioId) => ref.watch(appointmentsRepositoryProvider).slots(physioId),
);

final patientAppointmentsProvider =
    FutureProvider.autoDispose<List<Appointment>>(
      (ref) => ref.watch(appointmentsRepositoryProvider).patientList(),
    );

final physioAppointmentsProvider =
    FutureProvider.autoDispose<List<Appointment>>(
      (ref) => ref.watch(appointmentsRepositoryProvider).physioList(),
    );

final clinicProvider = FutureProvider.autoDispose<Clinic>(
  (ref) => ref.watch(appointmentsRepositoryProvider).clinic(),
);

/// Meeting a physiotherapist in person (backend app/routers/appointments.py).
class AppointmentsRepository {
  AppointmentsRepository(this._api);

  final ApiClient _api;

  Future<Locality> locality() async => Locality.fromJson(
    await _api.get('/patient/locality') as Map<String, dynamic>,
  );

  Future<Locality> saveLocality(String city, String? locality) async =>
      Locality.fromJson(
        await _api.put(
              '/patient/locality',
              body: {'city': city, 'locality': locality},
            )
            as Map<String, dynamic>,
      );

  Future<ClinicSearch> search() async => ClinicSearch.fromJson(
    await _api.get('/patient/clinics') as Map<String, dynamic>,
  );

  Future<List<SlotDay>> slots(String physioId) async => [
    for (final item
        in await _api.get('/patient/clinics/$physioId/slots') as List<dynamic>)
      SlotDay.fromJson(item as Map<String, dynamic>),
  ];

  Future<List<Appointment>> patientList() => _list('/patient/appointments');

  Future<List<Appointment>> physioList() => _list('/physio/appointments');

  Future<Appointment> request(
    String physioId,
    Slot slot,
    String? reason,
  ) async => Appointment.fromJson(
    await _api.post(
          '/patient/appointments',
          body: {
            'physiotherapist_id': physioId,
            'starts_at': slot.startsAt,
            'reason': reason,
          },
        )
        as Map<String, dynamic>,
  );

  Future<Appointment> patientCancel(String id, String? note) =>
      _act('/patient/appointments/$id/cancel', note);

  Future<Appointment> accept(String id, String? note) =>
      _act('/physio/appointments/$id/accept', note);

  Future<Appointment> reject(String id, String? note) =>
      _act('/physio/appointments/$id/reject', note);

  Future<Appointment> physioCancel(String id, String? note) =>
      _act('/physio/appointments/$id/cancel', note);

  Future<Clinic> clinic() async =>
      Clinic.fromJson(await _api.get('/physio/clinic') as Map<String, dynamic>);

  Future<Clinic> saveClinic(Clinic clinic) async => Clinic.fromJson(
    await _api.put('/physio/clinic', body: clinic.toJson())
        as Map<String, dynamic>,
  );

  Future<List<Appointment>> _list(String path) async => [
    for (final item in await _api.get(path) as List<dynamic>)
      Appointment.fromJson(item as Map<String, dynamic>),
  ];

  Future<Appointment> _act(String path, String? note) async =>
      Appointment.fromJson(
        await _api.post(path, body: {'note': note}) as Map<String, dynamic>,
      );
}
