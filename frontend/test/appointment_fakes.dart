// An in-memory stand-in for the appointments API, used by pumpApp
// (auth_flow_test.dart) for every test.
import 'package:physioai/core/api/api_exception.dart';
import 'package:physioai/features/appointments/appointments_repository.dart';
import 'package:physioai/features/auth/auth_models.dart';

import 'staff_fakes.dart';

const omarRef = PersonRef(id: 'physio-omar', fullName: 'Dr. Omar Farooq');
const cities = ['Karachi', 'Lahore'];

ClinicCardData clinicCard(
  PersonRef physio, {
  String locality = 'Gulberg',
  bool inLocality = false,
  DateTime? nextFree,
  bool full = false,
}) => ClinicCardData(
  physiotherapist: physio,
  specialization: 'Sports injuries',
  clinicName: 'Green Clinic',
  address: '12 Main Boulevard',
  city: 'Lahore',
  locality: locality,
  phone: '042 1234567',
  visitMinutes: 30,
  hours: const [
    HoursWindow(weekday: 0, start: '16:00', end: '18:00'),
    HoursWindow(weekday: 2, start: '16:00', end: '18:00'),
  ],
  inLocality: inLocality,
  nextFree: full ? null : nextFree ?? DateTime(2027, 1, 4, 16),
);

Appointment appointment(
  String id, {
  AppointmentStatus status = AppointmentStatus.pending,
  PersonRef patient = const PersonRef(id: 'patient-jane', fullName: 'Jane C.'),
  PersonRef physio = sarahRef,
  DateTime? at,
  bool isOpen = true,
  bool unanswered = false,
  bool assigned = true,
  String? reason,
  String? answerNote,
  String? cancelledBy,
}) => Appointment(
  id: id,
  patient: patient,
  physiotherapist: physio,
  status: status,
  clinicTime: at ?? DateTime(2027, 1, 4, 16),
  clinicName: 'Green Clinic',
  address: '12 Main Boulevard',
  city: 'Lahore',
  locality: 'Gulberg',
  phone: '042 1234567',
  isOpen: isOpen,
  unanswered: unanswered,
  assigned: assigned,
  reason: reason,
  answerNote: answerNote,
  cancelledBy: cancelledBy,
);

class FakeAppointmentsRepository implements AppointmentsRepository {
  String? city;
  String? area;
  PersonRef? assigned = sarahRef;
  ClinicCardData? assignedClinic;

  /// Everyone in Lahore; no other city has anyone.
  final others = <ClinicCardData>[];
  List<SlotDay> days = [
    SlotDay(
      day: DateTime(2027, 1, 4),
      slots: const [
        Slot(startsAt: '2027-01-04T11:00:00Z', time: '16:00'),
        Slot(startsAt: '2027-01-04T11:30:00Z', time: '16:30'),
      ],
    ),
    SlotDay(
      day: DateTime(2027, 1, 6),
      slots: const [Slot(startsAt: '2027-01-06T12:00:00Z', time: '17:00')],
    ),
  ];

  /// Latest first, as the server sends them.
  final items = <Appointment>[];
  final requests = <({String physio, String startsAt, String? reason})>[];
  final acted = <({String what, String id, String? note})>[];
  ApiException? failure;

  Clinic stored = const Clinic(
    offersInPerson: false,
    visitMinutes: 30,
    hours: [],
    cities: cities,
    visitLengths: [20, 30, 45, 60],
  );
  final saved = <Clinic>[];

  void _refuse() {
    if (failure case final refusal?) throw refusal;
  }

  @override
  Future<Locality> locality() async =>
      Locality(cities: cities, city: city, locality: area);

  @override
  Future<Locality> saveLocality(String city, String? locality) async {
    this.city = city;
    area = locality;
    return this.locality();
  }

  @override
  Future<ClinicSearch> search() async => ClinicSearch(
    assigned: assigned,
    assignedClinic: assignedClinic,
    others: city == 'Lahore' ? List.of(others) : const [],
  );

  @override
  Future<List<SlotDay>> slots(String physioId) async => days;

  @override
  Future<List<Appointment>> patientList() async => List.of(items);

  @override
  Future<List<Appointment>> physioList() async => List.of(items);

  @override
  Future<Appointment> request(
    String physioId,
    Slot slot,
    String? reason,
  ) async {
    _refuse();
    requests.add((physio: physioId, startsAt: slot.startsAt, reason: reason));
    final made = appointment('new', reason: reason);
    items.insert(0, made);
    return made;
  }

  Future<Appointment> _act(
    String what,
    String id,
    String? note,
    AppointmentStatus status,
  ) async {
    _refuse();
    acted.add((what: what, id: id, note: note));
    final index = items.indexWhere((a) => a.id == id);
    final changed = appointment(
      id,
      status: status,
      patient: items[index].patient,
      isOpen: status == AppointmentStatus.accepted,
      answerNote: note,
    );
    items[index] = changed;
    return changed;
  }

  @override
  Future<Appointment> patientCancel(String id, String? note) =>
      _act('patient-cancel', id, note, AppointmentStatus.cancelled);

  @override
  Future<Appointment> accept(String id, String? note) =>
      _act('accept', id, note, AppointmentStatus.accepted);

  @override
  Future<Appointment> reject(String id, String? note) =>
      _act('reject', id, note, AppointmentStatus.rejected);

  @override
  Future<Appointment> physioCancel(String id, String? note) =>
      _act('physio-cancel', id, note, AppointmentStatus.cancelled);

  @override
  Future<Clinic> clinic() async => stored;

  @override
  Future<Clinic> saveClinic(Clinic clinic) async {
    _refuse();
    saved.add(clinic);
    return stored = clinic;
  }
}
