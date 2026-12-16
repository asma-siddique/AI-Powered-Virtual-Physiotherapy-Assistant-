# Screens: what is built and what is left

Every screen of the app, by role, with the user story it belongs to and
where its code is. Last checked on 16 Dec 2026, against the Jira project
(SCRUM) and the code on `dev`.

On 16 Dec 2026 stories 4.3, 5.3 and 8.3 were moved to Done in Jira, with
the commits and tests as evidence, and 6.2 to In Progress (only push
notifications are left). Some smaller Jira tasks may still say "To Do"
although the work is merged; the code and this page are the reference.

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
| **Feedback** | `/patient/feedback` | none (team addition) | **Built in this branch** | `features/feedback/feedback_pages.dart` |
| Help | `/patient/help` | 1.4 | Built | `features/consent/help_page.dart` |
| Account & Security | `/patient/security` | 1.2 | Built | `features/account/security_page.dart` |
| Notification settings (from Account & Security) | `/patient/notification-settings` | 6.2 (SCRUM-424, SCRUM-425, SCRUM-431) | Built | `features/notifications/notification_settings_page.dart` |

## Physiotherapist

| Screen | Route | Story | Status | Code |
|---|---|---|---|---|
| **Apply to join** (from the physiotherapist sign-in) | `/apply` | Onboarding (panel) | **Built** | `features/auth/ui/apply_screen.dart` |
| **Waiting for approval** (all a pending or rejected physiotherapist sees) | `/awaiting-approval` | Onboarding (panel) | **Built** | `features/auth/ui/awaiting_approval_screen.dart` |
| Dashboard (patients, invite codes) | `/physio` | 1.1 | Built | `features/physio/physio_pages.dart` |
| Patients (Plan, Reference, Report per patient) | `/physio/patients` | 2.1, 5.3 | Built | `features/physio/physio_pages.dart` |
| **A patient's page**: Progress, Sessions, Insights | `/physio/patients/:id` | 5.1 (SCRUM-327, SCRUM-220) | **Built in this branch** | `features/physio/patient_detail_page.dart` |
| Plan Builder | `/physio/plan-builder?patient=` | 2.1 to 2.3 | Built | `features/physio/plan_builder_page.dart` |
| Flagged Sessions, session review, notes (red, low score or high pain) | `/physio/flagged` | 5.2, 5.3 (SCRUM-395) | Built | `features/physio/flagged_sessions_page.dart` |
| **Chat** | `/physio/chat?patient=` | none (team addition) | **Built in this branch** | `features/chat/chat_pages.dart` |
| **Patient Feedback** | `/physio/feedback` | none (team addition) | **Built in this branch** | `features/feedback/feedback_pages.dart` |
| Account & Security | `/physio/security` | 1.2 | Built | `features/account/security_page.dart` |
| Notification settings (from Account & Security) | `/physio/notification-settings` | 6.2 (SCRUM-424, SCRUM-425, SCRUM-431) | Built | `features/notifications/notification_settings_page.dart` |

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
| Notification settings (from Account & Security) | `/admin/notification-settings` | 6.2 (SCRUM-424, SCRUM-425, SCRUM-431) | Built | `features/notifications/notification_settings_page.dart` |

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

## Still left

From the Jira plan, not built yet:

| What | Jira | Notes |
|---|---|---|
| Push notifications (app closed) | SCRUM-60, SCRUM-405 | Needs a Firebase project and its credentials |
| Stopping a session for pain while it is under way | none yet | The physio's reference document asks for it. A pain rating of 7 or more out of 10, before or after a session, already flags it and alerts the physiotherapist (SCRUM-395) |
| Clinical review of the thresholds | SCRUM-371, SCRUM-372, SCRUM-409 | The review sheet is with the physiotherapist; apply the answers in a migration |
| Pose tracking on Android and iOS | SCRUM-169 | The app shows a message on phones; tracking is web only |
| Data retention rule | SCRUM-79 (8.2) | How long session data is kept is not decided |
| Hosted demo and its measurements | SCRUM-132, SCRUM-143, SCRUM-566 | No API host chosen yet |
| Live counts on the dashboard (Redis) and the caseload (Neo4j) | none | The endpoints exist (`/physio/live-sessions`, `/physio/insights/caseload`); no screen uses them yet |
