// Meeting a physiotherapist in person: finding one nearby, asking for a
// time, answering, and the clinic's settings.
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:physioai/core/api/api_exception.dart';
import 'package:physioai/features/appointments/appointments_repository.dart';
import 'package:physioai/features/auth/auth_models.dart';

import 'appointment_fakes.dart';
import 'auth_flow_test.dart' hide main;
import 'staff_fakes.dart';

const _phone = Size(390, 844);
const _desktop = Size(1400, 1100);

Future<void> _open(
  WidgetTester tester,
  UserRole role,
  FakeAppointmentsRepository store, {
  Size size = _desktop,
}) async {
  await pumpApp(
    tester,
    auth: FakeAuthRepository(
      saved: user(
        role,
        role == UserRole.patient ? 'Jane Cooper' : 'Dr. Sarah Malik',
        physiotherapist: role == UserRole.patient ? 'Dr. Sarah Malik' : null,
      ),
    ),
    appointments: store,
    size: size,
  );
  if (size == _phone) {
    await tester.tap(find.byTooltip('Open navigation menu'));
    await tester.pumpAndSettle();
  }
  await tester.tap(find.text('Appointments').first);
  await tester.pumpAndSettle();
}

bool _enabled(WidgetTester tester, String key) =>
    tester.widget<ButtonStyleButton>(find.byKey(Key(key))).onPressed != null;

void main() {
  group('a patient', () {
    testWidgets('sees their own physiotherapist first, then the others', (
      tester,
    ) async {
      final store = FakeAppointmentsRepository()
        ..city = 'Lahore'
        ..assignedClinic = clinicCard(sarahRef)
        ..others.add(clinicCard(omarRef, inLocality: true));
      await _open(tester, UserRole.patient, store);

      final own = tester.getTopLeft(find.byKey(Key('clinic-${sarahRef.id}')));
      final other = tester.getTopLeft(find.byKey(Key('clinic-${omarRef.id}')));
      expect(own.dy, lessThan(other.dy));
      expect(find.text('Others in Lahore'), findsOneWidget);
      expect(find.text('In your area'), findsOneWidget);
      expect(find.text('Mon, Wed 16:00–18:00'), findsNWidgets(2));
      expect(find.byKey(const Key('own-not-in-person')), findsNothing);
    });

    testWidgets('is offered others when their own does not meet in person', (
      tester,
    ) async {
      final store = FakeAppointmentsRepository()
        ..others.add(clinicCard(omarRef));
      await _open(tester, UserRole.patient, store);

      expect(find.byKey(const Key('own-not-in-person')), findsOneWidget);
      // Nobody is shown before the patient has said where they are.
      expect(find.byKey(const Key('choose-city')), findsOneWidget);
      expect(_enabled(tester, 'find-clinics'), isFalse);

      await tapKey(tester, 'patient-city');
      await tester.tap(find.text('Lahore').last);
      await tester.pumpAndSettle();
      await fill(tester, 'patient-area', ' Gulberg ');
      await tapKey(tester, 'find-clinics');

      expect((store.city, store.area), ('Lahore', 'Gulberg'));
      expect(find.byKey(Key('clinic-${omarRef.id}')), findsOneWidget);
    });

    testWidgets('is told when nobody in the city takes visits', (tester) async {
      final store = FakeAppointmentsRepository()..city = 'Karachi';
      await _open(tester, UserRole.patient, store);
      expect(find.byKey(const Key('no-clinics')), findsOneWidget);
    });

    testWidgets('asks for a time and sees the request waiting', (tester) async {
      final store = FakeAppointmentsRepository()
        ..assignedClinic = clinicCard(sarahRef);
      await _open(tester, UserRole.patient, store);
      expect(find.byKey(const Key('no-appointments')), findsOneWidget);

      await tapKey(tester, 'book-${sarahRef.id}');
      expect(_enabled(tester, 'request-visit'), isFalse);
      // Choosing another day takes back the time chosen on the first.
      await tapKey(tester, 'time-16:30');
      await tapKey(tester, 'day-1');
      expect(_enabled(tester, 'request-visit'), isFalse);
      await tapKey(tester, 'time-17:00');
      await fill(tester, 'visit-reason', 'My knee is swollen');
      expect(find.textContaining('will see your name'), findsOneWidget);
      await tapKey(tester, 'request-visit');

      expect(store.requests.single, (
        physio: sarahRef.id,
        startsAt: '2027-01-06T12:00:00Z',
        reason: 'My knee is swollen',
      ));
      expect(find.byKey(const Key('booking-dialog')), findsNothing);
      expect(find.text('Waiting for an answer'), findsOneWidget);
    });

    testWidgets('reads why a time was refused and can choose another', (
      tester,
    ) async {
      final store = FakeAppointmentsRepository()
        ..assignedClinic = clinicCard(sarahRef)
        ..failure = const ApiException(
          code: 'time_taken',
          message: 'That time is no longer free. Choose another one.',
          statusCode: 409,
        );
      await _open(tester, UserRole.patient, store);
      await tapKey(tester, 'book-${sarahRef.id}');
      await tapKey(tester, 'time-16:00');
      await tapKey(tester, 'request-visit');

      expect(find.textContaining('no longer free'), findsOneWidget);
      expect(_enabled(tester, 'request-visit'), isFalse);
      expect(find.byKey(const Key('booking-dialog')), findsOneWidget);
    });

    testWidgets('sees the first days, and the rest when asked', (tester) async {
      final store = FakeAppointmentsRepository()
        ..assignedClinic = clinicCard(sarahRef)
        ..days = [
          for (var day = 4; day < 14; day++)
            SlotDay(
              day: DateTime(2027, 1, day),
              slots: [Slot(startsAt: '2027-01-$day', time: '16:00')],
            ),
        ];
      await _open(tester, UserRole.patient, store);
      await tapKey(tester, 'book-${sarahRef.id}');
      expect(find.byKey(const Key('day-5')), findsOneWidget);
      expect(find.byKey(const Key('day-6')), findsNothing);
      await tapKey(tester, 'more-days');
      expect(find.byKey(const Key('more-days')), findsNothing);
      await tapKey(tester, 'day-9');
      await tapKey(tester, 'time-16:00');
      await tapKey(tester, 'request-visit');
      expect(store.requests.single.startsAt, '2027-01-13');
    });

    testWidgets('cannot book a clinic with no free time', (tester) async {
      final store = FakeAppointmentsRepository()
        ..assignedClinic = clinicCard(sarahRef, full: true);
      await _open(tester, UserRole.patient, store);
      expect(_enabled(tester, 'book-${sarahRef.id}'), isFalse);
    });

    testWidgets('cancels, and finds what is over under earlier', (
      tester,
    ) async {
      final store = FakeAppointmentsRepository()
        ..items.addAll([
          appointment('a1', status: AppointmentStatus.accepted),
          appointment('old', isOpen: false, unanswered: true),
        ]);
      await _open(tester, UserRole.patient, store);
      expect(find.text('Mon 4 Jan, 16:00'), findsOneWidget);
      expect(find.text('Confirmed'), findsOneWidget);

      await tapKey(tester, 'cancel-a1');
      await tapKey(tester, 'note-confirm');
      expect(store.acted.single, (
        what: 'patient-cancel',
        id: 'a1',
        note: null,
      ));
      await tapKey(tester, 'earlier-appointments');
      expect(find.text('Earlier appointments (2)'), findsOneWidget);
      expect(find.text('Not answered in time'), findsOneWidget);
    });
  });

  group('a physiotherapist', () {
    testWidgets('is told visits are off, and switches them on', (tester) async {
      final store = FakeAppointmentsRepository();
      await _open(tester, UserRole.physiotherapist, store);
      expect(find.byKey(const Key('not-in-person')), findsOneWidget);
      await tapKey(tester, 'open-clinic-settings');

      expect(find.text('Available for Physical Appointments'), findsOneWidget);
      await tapKey(tester, 'offers-in-person');
      // On, but nobody could find the clinic yet.
      expect(find.byKey(const Key('clinic-missing')), findsOneWidget);
      expect(_enabled(tester, 'save-clinic'), isFalse);

      await fill(tester, 'clinic-name', 'Green Clinic');
      await fill(tester, 'clinic-address', '12 Main Boulevard');
      await fill(tester, 'clinic-area', 'Gulberg');
      await tapKey(tester, 'clinic-city');
      await tester.tap(find.text('Lahore').last);
      await tester.pumpAndSettle();
      expect(find.textContaining('hours you see patients'), findsOneWidget);
      await tapKey(tester, 'hours-0-add');
      await tapKey(tester, 'hours-0-add');
      await tapKey(tester, 'save-clinic');

      final saved = store.saved.single;
      expect(saved.offersInPerson, isTrue);
      expect((saved.city, saved.locality), ('Lahore', 'Gulberg'));
      expect(saved.phone, isNull);
      expect(
        [for (final w in saved.hours) (w.weekday, w.start, w.end)],
        [(0, '16:00', '19:00'), (0, '20:00', '23:00')],
      );
      expect(find.byKey(const Key('clinic-saved')), findsOneWidget);
    });

    testWidgets('accepts with a note', (tester) async {
      final store = FakeAppointmentsRepository()
        ..items.add(appointment('a1', reason: 'My knee is swollen'));
      await _open(tester, UserRole.physiotherapist, store);
      expect(find.text('Requests to answer (1)'), findsOneWidget);
      expect(find.text('My knee is swollen'), findsOneWidget);

      await tapKey(tester, 'accept-a1');
      await fill(tester, 'note-text', 'Bring your X-ray');
      await tapKey(tester, 'note-confirm');
      expect(store.acted.single, (
        what: 'accept',
        id: 'a1',
        note: 'Bring your X-ray',
      ));
      expect(find.text('Requests to answer (0)'), findsOneWidget);
      expect(find.text('Confirmed visits (1)'), findsOneWidget);
    });

    testWidgets('declines, and a refusal stays readable', (tester) async {
      final store = FakeAppointmentsRepository()
        ..items.add(appointment('a1'))
        ..failure = const ApiException(
          code: 'appointment_answered',
          message: 'This request is already cancelled. Refresh the list.',
        );
      await _open(tester, UserRole.physiotherapist, store);
      await tapKey(tester, 'reject-a1');
      await tapKey(tester, 'note-confirm');
      expect(find.textContaining('already cancelled'), findsOneWidget);
      store.failure = null;
      await tapKey(tester, 'note-confirm');
      expect(store.acted.single.what, 'reject');
    });

    testWidgets('has no way into the records of someone else\'s patient', (
      tester,
    ) async {
      final store = FakeAppointmentsRepository()
        ..items.addAll([
          appointment('mine'),
          appointment('theirs', assigned: false),
        ]);
      await _open(tester, UserRole.physiotherapist, store);
      expect(find.byKey(const Key('open-patient-mine')), findsOneWidget);
      expect(find.byKey(const Key('open-patient-theirs')), findsNothing);
      expect(find.text('Not one of your patients'), findsOneWidget);
    });

    testWidgets('sees waiting requests on the dashboard', (tester) async {
      final store = FakeAppointmentsRepository()..items.add(appointment('a1'));
      await _open(tester, UserRole.physiotherapist, store);
      await tester.tap(find.text('Dashboard').first);
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('visits-to-answer')), findsOneWidget);
    });
  });

  // An overflow fails a widget test by itself.
  for (final role in [UserRole.patient, UserRole.physiotherapist]) {
    testWidgets('fits a phone for a ${role.label.toLowerCase()}', (
      tester,
    ) async {
      final store = FakeAppointmentsRepository()
        ..city = 'Lahore'
        ..assignedClinic = clinicCard(sarahRef)
        ..others.add(clinicCard(omarRef, inLocality: true))
        ..items.add(appointment('a1', assigned: false, reason: 'Knee'))
        ..stored = const Clinic(
          offersInPerson: true,
          visitMinutes: 30,
          hours: [
            HoursWindow(weekday: 0, start: '10:15', end: '13:00'),
            HoursWindow(weekday: 0, start: '16:00', end: '18:00'),
          ],
          cities: cities,
          visitLengths: [20, 30, 45, 60],
          clinicName: 'Green Clinic',
          address: '12 Main Boulevard',
          city: 'Lahore',
          locality: 'Gulberg',
        );
      await _open(tester, role, store, size: _phone);
      if (role == UserRole.patient) {
        await tapKey(tester, 'book-${sarahRef.id}');
        expect(find.byKey(const Key('booking-dialog')), findsOneWidget);
      } else {
        await tester.tap(find.text('Clinic settings'));
        await tester.pumpAndSettle();
        // Hours set to an uneven time are kept as they are.
        expect(find.text('10:15'), findsOneWidget);
      }
    });
  }
}
