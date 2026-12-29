# Screens: what is built and what is left

Every screen of the app, by role, with the user story it belongs to and
where its code is. Last checked on 29 Nov 2026, against the Jira project
(SCRUM) and the code on `feat/chat-feedback-and-staff-screens`.

Many Jira items are still "To Do" although the work is done and merged.
The code and this page are the reference; please move those items when you
next update the board.

## Patient

| Screen | Route | Story | Status | Code |
|---|---|---|---|---|
| Welcome, choose role, sign in, create account | `/`, `/sign-in/:role`, `/register` | 1.1, 1.2 | Built | `features/auth/ui/` |
| Advisory (until acknowledged) | `/advisory` | 1.4 | Built | `features/consent/advisory_screen.dart` |
| Home | `/patient` | 2.1 | Built | `features/patient/patient_home_page.dart` |
| My Exercise Plan | `/patient/plan` | 2.1, 6.1 | Built | `features/patient/exercise_plan_page.dart` |
| Camera check and live session (full screen) | `/patient/session/:itemId` | 3.1 to 3.4, 4.2 | Built (web only) | `features/session/session_screen.dart` |
| Session History | `/patient/history` | 5.1 | Built | `features/progress/progress_pages.dart` |
| Progress | `/patient/progress` | 5.1 | Built | `features/progress/progress_pages.dart` (`ProgressView`) |
| **Chat** | `/patient/chat` | none (team addition) | **Built in this branch** | `features/chat/chat_pages.dart` |
| **Appointments** (find a physiotherapist nearby, ask for a visit) | `/patient/appointments` | Supervisor feedback, point 2 | **Built** | `features/appointments/patient_appointments_page.dart` |
| **Feedback** | `/patient/feedback` | none (team addition) | **Built in this branch** | `features/feedback/feedback_pages.dart` |
| Help | `/patient/help` | 1.4 | Built | `features/consent/help_page.dart` |
| Account & Security | `/patient/security` | 1.2 | Built | `features/account/security_page.dart` |

## Physiotherapist

| Screen | Route | Story | Status | Code |
|---|---|---|---|---|
| **Apply to join** (from the physiotherapist sign-in) | `/apply` | Onboarding (panel) | **Built** | `features/auth/ui/apply_screen.dart` |
| **Waiting for approval** (all a pending or rejected physiotherapist sees) | `/awaiting-approval` | Onboarding (panel) | **Built** | `features/auth/ui/awaiting_approval_screen.dart` |
| Dashboard (patients, invite codes) | `/physio` | 1.1 | Built | `features/physio/physio_pages.dart` |
| Patients (Plan, Reference, Report per patient) | `/physio/patients` | 2.1, 5.3 | Built | `features/physio/physio_pages.dart` |
| **A patient's page**: Progress, Sessions, Insights | `/physio/patients/:id` | 5.1 (SCRUM-327, SCRUM-220) | **Built in this branch** | `features/physio/patient_detail_page.dart` |
| Plan Builder | `/physio/plan-builder?patient=` | 2.1 to 2.3 | Built | `features/physio/plan_builder_page.dart` |
| Flagged Sessions, session review, notes | `/physio/flagged` | 5.2, 5.3 | Built | `features/physio/flagged_sessions_page.dart` |
| **Chat** | `/physio/chat?patient=` | none (team addition) | **Built in this branch** | `features/chat/chat_pages.dart` |
| **Appointments** (requests, visits, clinic settings) | `/physio/appointments`, `/physio/appointments/clinic` | Supervisor feedback, point 2 | **Built** | `features/appointments/physio_appointments_page.dart` |
| **Patient Feedback** | `/physio/feedback` | none (team addition) | **Built in this branch** | `features/feedback/feedback_pages.dart` |
| Account & Security | `/physio/security` | 1.2 | Built | `features/account/security_page.dart` |

## Admin

| Screen | Route | Story | Status | Code |
|---|---|---|---|---|
| Overview | `/admin` | 7.3 | Built | `features/admin/admin_pages.dart` |
| Users & Roles | `/admin/users` | 7.3, 1.3 | Built | `features/admin/users_page.dart` |
| **Applications** (approve or reject physiotherapists) | `/admin/applications` | Onboarding (panel) | **Built** | `features/admin/applications_page.dart` |
| Exercise Library, exercise form | `/admin/exercises`, `/admin/exercises/:id` | 7.1, 7.2 | Built | `features/admin/exercise_library_page.dart` |
| Scoring Models (register, promote, roll back) | `/admin/models` | 4.3 (SCRUM-297) | Built | `features/admin/scoring_models_page.dart` |
| **Patient Feedback** (every patient) | `/admin/feedback` | none (team addition) | **Built in this branch** | `features/feedback/feedback_pages.dart` |
| **Data Stores** (big-data status) | `/admin/data-stores` | Big-data assignment | **Built in this branch** | `features/admin/data_stores_page.dart` |
| Audit Log | `/admin/audit-log` | 8.3 | Built | `features/admin/admin_pages.dart` |
| Account & Security | `/admin/security` | 1.2 | Built | `features/account/security_page.dart` |

No screen is a "coming soon" placeholder any more.

## The API behind the new screens

| Endpoint | Who | What |
|---|---|---|
| `GET /api/v1/patient/messages` | Patient | The conversation with their physiotherapist, oldest first, with the unread count |
| `POST /api/v1/patient/messages` | Patient | Send `{body}` (1 to 2000 characters); 409 `no_physiotherapist` without one |
| `POST /api/v1/patient/messages/read` | Patient | Mark the physiotherapist's messages read |
| `GET /api/v1/physio/conversations` | Physiotherapist | Every patient assigned now: the latest message and the unread count |
| `GET`, `POST /api/v1/physio/patients/{id}/messages` | Physiotherapist | One conversation; send a message |
| `POST /api/v1/physio/patients/{id}/messages/read` | Physiotherapist | Mark the patient's messages read |
| `GET`, `POST /api/v1/patient/feedback` | Patient | Their own feedback with answers; send `{category, message, rating?, session_id?}` |
| `GET /api/v1/physio/feedback?state=open\|resolved\|all` | Physiotherapist | Feedback from their own patients |
| `POST /api/v1/physio/feedback/{id}/respond` | Physiotherapist | `{response, resolve}` |
| `GET /api/v1/admin/feedback?state=…&category=…` | Admin | Everyone's feedback |
| `POST /api/v1/admin/feedback/{id}/respond` | Admin | `{response, resolve}` |

The patient's page and Data Stores use the existing insight endpoints of
[big-data.md](big-data.md). Tables, row-level security and the rules are in
migration `0018_messages_and_feedback.py`; the tests are
`backend/tests/test_chat_and_feedback.py` and
`frontend/test/staff_screens_test.dart`.

## Physiotherapist onboarding

A physiotherapist applies with their registration number; an admin checks it
on the council's own website (the app never checks it by itself) and approves
or rejects it. Until approved, every physiotherapist endpoint refuses them
(`PhysioUser` in `backend/app/deps.py`). Table, rules and row-level security:
migration `0019_physiotherapist_profiles.py`.

| Endpoint | Who | What |
|---|---|---|
| `POST /api/v1/auth/apply` | Anyone | Apply: name, email or mobile, password, `licence_number`, `council` ("AHPC"); signed in, pending. 409 `registration_number_taken` |
| `GET /api/v1/auth/me` | Signed in | Now also `registration` for a physiotherapist: status, number, council, rejection reason |
| `GET /api/v1/admin/physiotherapist-applications?status=pending\|verified\|rejected\|all` | Admin | The queue, oldest first |
| `POST /api/v1/admin/physiotherapist-applications/{id}/verify` | Admin | Approve; 409 `application_decided` if already decided |
| `POST /api/v1/admin/physiotherapist-applications/{id}/reject` | Admin | `{reason}` (5 to 500 characters), shown to the physiotherapist |
| `POST /api/v1/admin/users` | Admin | A physiotherapist now needs `licence_number`, checked by the admin |

Physiotherapist endpoints answer 403 `physiotherapist_pending` or
`physiotherapist_rejected` until approval. Tests: `backend/tests/test_physiotherapist_*.py`,
`frontend/test/physio_applications_test.dart` and the onboarding tests in
`frontend/test/auth_flow_test.dart`.

## Out-of-view pause

On the live session screen, a patient out of the camera's view for 10
seconds is paused; a second back in view ends the pause and the 3-2-1
countdown restarts counting. The live panel shows a "Session paused" card
with the server's message and the status reads "Paused: out of view"; the
red safety panel is for RED repetitions only. The session's detail, opened
from Session History or Flagged Sessions, lists each pause under **Pauses**.
Table, rules and row-level security: migration `0027_session_pauses.py`.

| Endpoint | Who | What |
|---|---|---|
| `GET /api/v1/patient/plan/items/{id}/precheck` | Patient | Now also `out_of_view_pause_ms` (10000) |
| `POST /api/v1/patient/sessions/{id}/pauses` | Patient | `{reason: "out_of_view", out_of_view_ms}`; pauses the session. 409 `pause_not_due` below the limit, while resting or after the last set; `session_not_active` once ended |
| `POST /api/v1/patient/sessions/{id}/pauses/{pause_id}/resume` | Patient | Ends the pause; asking twice changes nothing. 409 `wrong_pause`, `session_not_paused` |
| `GET /api/v1/patient/sessions/{id}/detail`, `GET /api/v1/physio/sessions/{id}` | Patient, physiotherapist | Now also `pauses`: reason, start, time out of view, end and outcome (`resumed` or `session_ended`) |

A session's `pause` now also says its `reason` (`red` or `out_of_view`) and,
out of view, its `pause_id`. Tests: `backend/tests/test_session_pauses.py`,
`frontend/test/out_of_view_watch_test.dart` and
`frontend/test/out_of_view_pause_test.dart`.

## In-person appointments

Rules, privacy, tables and API: [in-person-appointments.md](in-person-appointments.md).

## Still left

From the Jira plan, not built yet:

| What | Jira | Notes |
|---|---|---|
| Push notifications (app closed) | SCRUM-60, SCRUM-405 | Needs a Firebase project and its credentials |
| High pain flags the session and alerts the physiotherapist | SCRUM-395 | Pain is logged today but does not flag a session; the physio's reference document also asks for an in-session pain stop |
| Clinical review of the thresholds | SCRUM-371, SCRUM-372, SCRUM-409 | The review sheet is with the physiotherapist; apply the answers in a migration |
| Pose tracking on a real Android phone | SCRUM-169, SCRUM-170, SCRUM-171 | Built and run on an emulator; frame rate and accuracy on real phones are not measured ([mobile-and-hosting.md](mobile-and-hosting.md)) |
| Pose tracking on iOS | SCRUM-169 | The app shows a message; building for iOS needs a Mac |
| Data retention rule | SCRUM-79 (8.2) | How long session data is kept is not decided |
| Hosted demo and its measurements | SCRUM-132, SCRUM-143, SCRUM-566 | `render.yaml` is ready; the Render and Supabase accounts are not made yet ([mobile-and-hosting.md](mobile-and-hosting.md)) |
| Live counts on the dashboard (Redis) and the caseload (Neo4j) | none | The endpoints exist (`/physio/live-sessions`, `/physio/insights/caseload`); no screen uses them yet |
