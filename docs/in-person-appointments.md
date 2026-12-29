# In-person appointments

Supervisor feedback, final phase, point 2: a patient can meet a
physiotherapist at a clinic near them. Built on
`feat/in-person-appointments` in December 2026.

## Gap analysis (before this work)

| Area | What existed | What was missing |
|---|---|---|
| Who may see patients | Registration checked by an admin (migration 0019) | Nothing; reused, so only approved physiotherapists are listed |
| Physiotherapist's details | Name, registration number | Specialization, clinic, address, city, hours |
| Patient's details | Name, email or mobile | Where they are |
| Appointments | Nothing (no table, API or screen) | All of it |
| Assignment | One physiotherapist per patient, changed only by an admin | Nothing; a visit does not change it |
| Notifications, audit log | Working | Three new kinds of notification, five audited actions |
| Privacy | Row-level security on every patient table | Policies for the new tables |

## How it works

1. **The physiotherapist** opens Appointments > Clinic settings and switches
   on **Available for Physical Appointments**. The switch needs the clinic's
   name, address, city, area and weekly hours. It is off to begin with.
   Switching it off keeps the details and any appointment already made.
2. **The patient** opens Appointments and chooses their city and, if they
   like, their area. Their own physiotherapist is shown first when they see
   patients in person. When they do not, the page says so and lists the
   others in the city, those in the patient's area first.
3. The patient picks a free time and can say why they want the visit. The
   request is **pending** and the time is held for them.
4. The physiotherapist **accepts** or **declines** it, with a note if they
   like. The patient is notified.
5. Either side can **cancel** until it starts. The other is notified, and the
   time is free again.

## Rules

- **Being available is not the same as every hour being free.** A time is
  offered only when it is inside the clinic's hours, at least 2 hours and at
  most 28 days ahead, and not held by another request or visit.
- **No double booking.** Requests for one clinic are handled one at a time (a
  row lock), and the database refuses two live appointments at the same time
  for a physiotherapist or a patient.
- A patient can wait for one answer per physiotherapist and three in all.
- A request nobody answered before its time shows as "Not answered in time".
- "Near" is the same city, then the same area, compared as text ("Gulberg"
  matches "Gulberg III"). Cities come from a list (`CITIES` in
  `backend/app/appointment_schemas.py`).
- Times are on the clinic's clock (`CLINIC_UTC_OFFSET_MINUTES`, 300 for
  Pakistan), whatever the device's clock says.
- When an admin switches an account off, or a physiotherapist changes role,
  their coming appointments are cancelled and the other side is told.

## Privacy

- **A visit does not open a patient's records.** A physiotherapist the
  patient is not assigned to sees that appointment, the patient's name and
  the reason they gave. No plan, session, pain entry or chat. The booking
  screen says this before the patient asks.
- The patient types their city and area. The device's location is never read,
  and physiotherapists do not see where a patient searched from.
- Admins cannot see appointments: the reason for a visit is health
  information. Reasons and notes are left out of notifications and the audit
  log.
- Row-level security says the same in the database (migration 0028): only the
  physiotherapist can accept or decline, a patient can only ask and cancel,
  and nobody can delete an appointment.

## Tables (migration `0028_in_person_appointments.py`)

| Table | What |
|---|---|
| `clinic_profiles` | One row per physiotherapist: available or not, specialization, clinic, address, city, area, phone, length of a visit |
| `clinic_hours` | Weekly hours, in minutes since midnight |
| `patient_localities` | The city and area a patient searches in |
| `appointments` | One visit: who, when, status (`pending`, `accepted`, `rejected`, `cancelled`), reason, notes, and the clinic's details as they were when it was asked for |

## API

| Endpoint | Who | What |
|---|---|---|
| `GET`, `PUT /api/v1/physio/clinic` | Physiotherapist | Their clinic settings; 422 when switched on with something missing |
| `GET /api/v1/physio/appointments` | Physiotherapist | Their appointments, latest first |
| `POST /api/v1/physio/appointments/{id}/accept`, `/reject`, `/cancel` | Physiotherapist | `{note?}`; 409 `appointment_answered`, `appointment_past`, `appointment_pending`, `appointment_closed` |
| `GET`, `PUT /api/v1/patient/locality` | Patient | `{city, locality?}` |
| `GET /api/v1/patient/clinics` | Patient | `assigned`, `assigned_clinic` and `others` |
| `GET /api/v1/patient/clinics/{physiotherapist_id}/slots` | Patient | Free times by day; 409 `clinic_unavailable` |
| `GET`, `POST /api/v1/patient/appointments` | Patient | Their appointments; ask with `{physiotherapist_id, starts_at, reason?}`; 409 `time_taken`, `already_requested`, `too_many_requests`, `own_overlap` |
| `POST /api/v1/patient/appointments/{id}/cancel` | Patient | `{note?}` |

Notifications: `appointment_requested` (physiotherapist),
`appointment_answered` (patient), `appointment_cancelled` (the other side).
Audited: `clinic.saved`, `appointment.requested`, `.accepted`, `.rejected`,
`.cancelled`.

## Code

- API: `backend/app/appointment_service.py`, `appointment_schemas.py`,
  `routers/appointments.py`
- App: `frontend/lib/features/appointments/`
- Tests: `backend/tests/test_appointments.py`,
  `frontend/test/appointments_test.dart`

## Try it

```
cd backend
python -m app.seed --clinics
```

gives the demo physiotherapist a made-up clinic in Gulberg, Lahore, and adds
two more physiotherapists in Lahore (`dr.imran@physioai.test`,
`dr.nadia@physioai.test`, password `SEED_PHYSIO_PASSWORD`). Sign in as a
patient, open Appointments and search Lahore. To see what happens when the
patient's own physiotherapist is not available, switch the demo
physiotherapist's clinic off.

## Not included

- Distances and maps: they need coordinates and a map service.
- Days off: a physiotherapist declines or cancels on those days, or changes
  the weekly hours.
- Reminders before a visit, and payment.
- Sharing a patient's sessions with a physiotherapist they visit. That needs
  the patient's consent and belongs with sharing frames (point 3).
