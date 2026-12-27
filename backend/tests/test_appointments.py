"""Meeting a physiotherapist in person (migration 0028): the clinic, finding
one nearby, asking for a time, and who can see what."""

import threading
from datetime import UTC, datetime, timedelta

import pytest
from sqlalchemy import select, update
from sqlalchemy.exc import DBAPIError

from app import appointment_service as service
from app import clock
from app.models import (
    Appointment,
    AuditLog,
    ClinicHours,
    ClinicProfile,
    ExerciseSession,
    Notification,
    PatientLocality,
    Role,
)
from tests.conftest import bearer, sign_in
from tests.test_rls import acting_as, count

CLINIC = "/api/v1/physio/clinic"
PHYSIO = "/api/v1/physio/appointments"
LOCALITY = "/api/v1/patient/locality"
CLINICS = "/api/v1/patient/clinics"
MINE = "/api/v1/patient/appointments"

# Sunday 3 January 2027, 09:00 in Lahore.
NOW = datetime(2027, 1, 3, 4, 0, tzinfo=UTC)
# Monday 4 January, 16:00 in Lahore: the first time of the clinics below.
MONDAY = datetime(2027, 1, 4, 11, 0, tzinfo=UTC)


def clinic_form(**changes) -> dict:
    return {
        "offers_in_person": True,
        "specialization": "Sports injuries",
        "clinic_name": "Green Clinic",
        "address": "12 Main Boulevard",
        "city": "Lahore",
        "locality": "Gulberg",
        "phone": "042 1234567",
        "visit_minutes": 30,
        "hours": [{"weekday": 0, "start": "16:00", "end": "18:00"}],
    } | changes


class Town:
    """Sarah treats Jane and Ali; Omar treats Marcus; Nadia treats nobody."""

    def __init__(self, client, make, time) -> None:
        self.client, self.time = client, time
        time._now = NOW
        self.sarah = make.account(Role.physiotherapist, full_name="Sarah Malik")
        self.omar = make.account(Role.physiotherapist, full_name="Omar Farooq")
        self.nadia = make.account(Role.physiotherapist, full_name="Nadia Aslam")
        self.admin = make.account(Role.admin, full_name="Ayesha Admin")
        self.jane = make.patient_of(self.sarah)
        self.ali = make.patient_of(self.sarah)
        self.marcus = make.patient_of(self.omar)
        self.tokens: dict[str, dict] = {}

    def headers(self, who: str) -> dict:
        """Signed in the first time they do something."""
        if who not in self.tokens:
            self.tokens[who] = bearer(sign_in(self.client, getattr(self, who)))
        return self.tokens[who]

    def at(self, moment: datetime) -> None:
        self.time._now = moment
        self.tokens.clear()

    def get(self, who: str, path: str):
        return self.client.get(path, headers=self.headers(who))

    def post(self, who: str, path: str, body: dict | None = None):
        return self.client.post(path, json=body or {}, headers=self.headers(who))

    def put(self, who: str, path: str, body: dict):
        return self.client.put(path, json=body, headers=self.headers(who))

    def open_clinic(self, who: str, **changes) -> None:
        saved = self.put(who, CLINIC, clinic_form(**changes))
        assert saved.status_code == 200, saved.text

    def ask(self, who: str, physio, at: datetime = MONDAY, **extra):
        return self.post(
            who, MINE, {"physiotherapist_id": str(physio.id), "starts_at": at.isoformat()} | extra
        )

    def booked(self, who: str, physio, at: datetime = MONDAY) -> str:
        asked = self.ask(who, physio, at)
        assert asked.status_code == 201, asked.text
        return asked.json()["id"]

    def free(self, who: str, physio) -> list[str]:
        days = self.get(who, f"{CLINICS}/{physio.id}/slots").json()
        return [f"{d['day']} {s['time']}" for d in days for s in d["slots"]]


@pytest.fixture
def town(client, make, time) -> Town:
    return Town(client, make, time)


def code(response) -> str:
    return response.json()["detail"]["code"]


# --- The clinic ----------------------------------------------------------------


def test_visits_are_off_until_a_physiotherapist_switches_them_on(town):
    first = town.get("sarah", CLINIC).json()
    assert first["offers_in_person"] is False
    assert "Lahore" in first["cities"]
    town.put("jane", LOCALITY, {"city": "Lahore"})
    assert town.get("jane", CLINICS).json()["assigned_clinic"] is None

    town.open_clinic("sarah")
    assert town.get("sarah", CLINIC).json()["hours"] == [{"weekday": 0, "start": "16:00", "end": "18:00"}]
    assert town.get("jane", CLINICS).json()["assigned_clinic"]["clinic_name"] == "Green Clinic"


def test_switching_visits_off_keeps_the_details_and_the_appointments(town):
    town.open_clinic("sarah")
    booked = town.booked("jane", town.sarah)
    town.open_clinic("sarah", offers_in_person=False)

    assert town.get("sarah", CLINIC).json()["clinic_name"] == "Green Clinic"
    assert town.get("jane", CLINICS).json()["assigned_clinic"] is None
    assert code(town.get("jane", f"{CLINICS}/{town.sarah.id}/slots")) == "clinic_unavailable"
    assert code(town.ask("ali", town.sarah, MONDAY + timedelta(hours=1))) == "clinic_unavailable"
    # The one already made is still hers to answer.
    assert town.post("sarah", f"{PHYSIO}/{booked}/accept").json()["status"] == "accepted"


@pytest.mark.parametrize(
    "changes",
    [
        {"clinic_name": "  "},
        {"address": None},
        {"city": None},
        {"city": "Atlantis"},
        {"locality": ""},
        {"hours": []},
        {"hours": [{"weekday": 0, "start": "18:00", "end": "16:00"}]},
        {"hours": [{"weekday": 0, "start": "16:00", "end": "16:20"}]},
        {
            "hours": [
                {"weekday": 0, "start": "16:00", "end": "18:00"},
                {"weekday": 0, "start": "17:00", "end": "19:00"},
            ]
        },
        {"hours": [{"weekday": 7, "start": "16:00", "end": "18:00"}]},
        {"visit_minutes": 7},
        {"phone": "call me"},
    ],
)
def test_a_clinic_patients_could_not_visit_is_refused(town, changes):
    assert town.put("sarah", CLINIC, clinic_form(**changes)).status_code == 422
    assert town.get("sarah", CLINIC).json()["offers_in_person"] is False


def test_an_unfinished_clinic_can_be_saved_while_visits_are_off(town):
    saved = town.put("sarah", CLINIC, {"offers_in_person": False, "city": "Lahore"})
    assert saved.status_code == 200, saved.text


# --- Finding one ---------------------------------------------------------------


def test_the_own_physiotherapist_comes_first_then_the_patients_area(town):
    town.open_clinic("sarah", city="Karachi", locality="Clifton")
    town.open_clinic("omar", locality="Johar Town")
    town.open_clinic("nadia", locality="gulberg  III")
    town.put("jane", LOCALITY, {"city": "Lahore", "locality": "Gulberg"})

    found = town.get("jane", CLINICS).json()
    # Her own, although it is in another city.
    assert found["assigned_clinic"]["city"] == "Karachi"
    assert [(c["physiotherapist"]["full_name"], c["in_locality"]) for c in found["others"]] == [
        ("Nadia Aslam", True),
        ("Omar Farooq", False),
    ]
    assert found["others"][0]["next_free"] == "2027-01-04T16:00:00"


def test_when_the_own_physiotherapist_has_no_clinic_others_are_offered(town):
    town.open_clinic("omar")
    town.put("jane", LOCALITY, {"city": "Lahore", "locality": "Gulberg"})
    found = town.get("jane", CLINICS).json()
    assert found["assigned"]["full_name"] == "Sarah Malik"
    assert found["assigned_clinic"] is None
    assert [c["physiotherapist"]["full_name"] for c in found["others"]] == ["Omar Farooq"]
    assert town.ask("jane", town.omar).status_code == 201


def test_only_clinics_in_the_city_of_working_physiotherapists_are_listed(town, make, db):
    town.open_clinic("omar", city="Karachi")
    town.open_clinic("nadia")
    pending = make.account(Role.physiotherapist, verified=False)
    db.add(
        ClinicProfile(
            physiotherapist_id=pending.id,
            offers_in_person=True,
            clinic_name="X",
            address="X",
            city="Lahore",
            locality="Gulberg",
            updated_at=clock.utcnow(),
        )
    )
    town.nadia.is_active = False
    db.commit()
    town.put("jane", LOCALITY, {"city": "Lahore"})
    assert town.get("jane", CLINICS).json()["others"] == []
    assert code(town.ask("jane", town.nadia)) == "clinic_unavailable"
    assert code(town.ask("jane", pending)) == "clinic_unavailable"


def test_a_patient_who_has_not_said_where_they_are_sees_only_their_own(town):
    town.open_clinic("sarah")
    town.open_clinic("omar")
    assert town.get("jane", LOCALITY).json()["city"] is None
    found = town.get("jane", CLINICS).json()
    assert found["assigned_clinic"] is not None
    assert found["others"] == []
    assert town.put("jane", LOCALITY, {"city": "Atlantis"}).status_code == 422


@pytest.mark.parametrize(
    ("one", "other", "same"),
    [
        ("Gulberg", "gulberg III", True),
        ("DHA Phase 5", "D.H.A", False),
        ("DHA", "DHA, Phase 5", True),
        ("Johar Town", "Model Town", False),
        ("Town", "Johar Town", False),
        (None, "Gulberg", False),
        ("", "", False),
    ],
)
def test_areas_are_compared_as_people_write_them(one, other, same):
    assert service.same_area(one, other) is same


# --- Free times ----------------------------------------------------------------


def test_free_times_follow_the_hours_the_notice_and_the_bookings(town):
    town.open_clinic("sarah")
    first_day = [t for t in town.free("jane", town.sarah) if t.startswith("2027-01-04")]
    assert first_day == [f"2027-01-04 {t}" for t in ("16:00", "16:30", "17:00", "17:30")]
    # Four Mondays in four weeks, nothing on any other day.
    assert {t[:10] for t in town.free("jane", town.sarah)} == {
        "2027-01-04",
        "2027-01-11",
        "2027-01-18",
        "2027-01-25",
    }

    town.booked("ali", town.sarah)
    assert "2027-01-04 16:00" not in town.free("jane", town.sarah)
    # Monday 15:00: 16:30 is less than two hours away.
    town.at(MONDAY - timedelta(hours=1))
    assert town.free("jane", town.sarah)[0] == "2027-01-04 17:00"


def test_a_longer_visit_does_not_run_into_a_booked_one(town):
    town.open_clinic("sarah")
    town.booked("ali", town.sarah, MONDAY + timedelta(minutes=30))
    town.open_clinic("sarah", visit_minutes=60)
    # 16:00 to 17:00 would overlap Ali's 16:30; 17:00 to 18:00 would not.
    assert [t for t in town.free("jane", town.sarah) if t.startswith("2027-01-04")] == ["2027-01-04 17:00"]


@pytest.mark.parametrize(
    "at",
    [
        MONDAY + timedelta(minutes=10),  # not one of the times offered
        MONDAY + timedelta(hours=5),  # after hours
        MONDAY + timedelta(days=1),  # a day without hours
        MONDAY - timedelta(days=7),  # past
        MONDAY + timedelta(days=7 * 10),  # too far ahead
    ],
)
def test_only_a_time_on_offer_can_be_asked_for(town, at):
    town.open_clinic("sarah")
    assert code(town.ask("jane", town.sarah, at)) == "time_taken"


# --- Asking and answering ------------------------------------------------------


def test_a_request_is_accepted_and_both_see_it(town, db):
    town.open_clinic("sarah")
    asked = town.ask("jane", town.sarah, reason="  My knee is swollen ").json()
    assert (asked["status"], asked["is_open"]) == ("pending", True)
    assert asked["clinic_time"] == "2027-01-04T16:00:00"
    assert asked["reason"] == "My knee is swollen"

    (theirs,) = town.get("sarah", PHYSIO).json()
    assert theirs["patient"]["id"] == str(town.jane.id)
    assert theirs["assigned"] is True
    answered = town.post("sarah", f"{PHYSIO}/{asked['id']}/accept", {"note": "Bring your X-ray"}).json()
    assert answered["status"] == "accepted"
    (mine,) = town.get("jane", MINE).json()
    assert (mine["status"], mine["answer_note"], mine["address"]) == (
        "accepted",
        "Bring your X-ray",
        "12 Main Boulevard",
    )

    notes = {n.recipient_id: n for n in db.execute(select(Notification)).scalars()}
    assert notes[town.sarah.id].kind == "appointment_requested"
    assert "Monday 4 January at 16:00" in notes[town.jane.id].body
    # The words stay between the two of them.
    actions = db.execute(select(AuditLog).where(AuditLog.target_type == "appointment")).scalars().all()
    assert [a.action for a in actions] == ["appointment.requested", "appointment.accepted"]
    everything = " ".join([n.body for n in notes.values()] + [str(a.detail) for a in actions])
    assert "knee" not in everything and "X-ray" not in everything


def test_a_rejected_or_cancelled_time_is_free_again(town):
    town.open_clinic("sarah")
    first = town.booked("jane", town.sarah)
    assert code(town.ask("ali", town.sarah)) == "time_taken"
    assert town.post("sarah", f"{PHYSIO}/{first}/reject", {"note": "Full"}).json()["status"] == "rejected"
    second = town.booked("ali", town.sarah)
    town.post("sarah", f"{PHYSIO}/{second}/accept")
    cancelled = town.post("ali", f"{MINE}/{second}/cancel").json()
    assert (cancelled["status"], cancelled["cancelled_by"]) == ("cancelled", "patient")
    assert town.ask("jane", town.sarah).status_code == 201


def test_an_answer_or_a_cancellation_is_given_once(town):
    town.open_clinic("sarah")
    one = town.booked("jane", town.sarah)
    assert code(town.post("sarah", f"{PHYSIO}/{one}/cancel")) == "appointment_pending"
    town.post("sarah", f"{PHYSIO}/{one}/accept")
    assert code(town.post("sarah", f"{PHYSIO}/{one}/reject")) == "appointment_answered"
    assert town.post("sarah", f"{PHYSIO}/{one}/cancel").json()["cancelled_by"] == "physiotherapist"
    assert code(town.post("jane", f"{MINE}/{one}/cancel")) == "appointment_closed"


def test_nothing_changes_once_the_time_has_come(town):
    town.open_clinic("sarah")
    one = town.booked("jane", town.sarah)
    town.at(MONDAY)
    assert code(town.post("sarah", f"{PHYSIO}/{one}/accept")) == "appointment_past"
    assert code(town.post("jane", f"{MINE}/{one}/cancel")) == "appointment_past"
    (row,) = town.get("jane", MINE).json()
    assert (row["status"], row["is_open"], row["unanswered"]) == ("pending", False, True)


def test_a_patient_cannot_hold_many_times_at_once(town, make):
    town.open_clinic("sarah")
    town.booked("jane", town.sarah)
    assert code(town.ask("jane", town.sarah, MONDAY + timedelta(minutes=30))) == "already_requested"
    town.open_clinic("omar")
    assert code(town.ask("jane", town.omar)) == "own_overlap"
    town.booked("jane", town.omar, MONDAY + timedelta(minutes=30))
    town.open_clinic("nadia")
    town.booked("jane", town.nadia, MONDAY + timedelta(minutes=60))
    town.extra = make.account(Role.physiotherapist)
    town.open_clinic("extra")
    assert code(town.ask("jane", town.extra, MONDAY + timedelta(minutes=90))) == "too_many_requests"


def test_two_patients_asking_at_once_never_get_the_same_time(town, db):
    town.open_clinic("sarah")
    town.headers("jane"), town.headers("ali")
    results, start = [], threading.Barrier(2)

    def ask(who: str) -> None:
        start.wait()
        results.append(town.ask(who, town.sarah).status_code)

    threads = [threading.Thread(target=ask, args=(who,)) for who in ("jane", "ali")]
    for thread in threads:
        thread.start()
    for thread in threads:
        thread.join()
    assert sorted(results) == [201, 409]
    assert count(db, Appointment) == 1


# --- Who can see what ----------------------------------------------------------


def test_nobody_else_can_see_or_answer_an_appointment(town):
    town.open_clinic("sarah")
    one = town.booked("jane", town.sarah)
    assert town.get("omar", PHYSIO).json() == []
    assert town.get("ali", MINE).json() == []
    for who, path in (("omar", f"{PHYSIO}/{one}/accept"), ("ali", f"{MINE}/{one}/cancel")):
        assert town.post(who, path).status_code == 404
    assert town.post("jane", f"{PHYSIO}/{one}/accept").status_code == 403
    assert town.get("admin", MINE).status_code == 403
    assert town.get("admin", PHYSIO).status_code == 403
    assert town.get("sarah", CLINICS).status_code == 403
    assert town.get("jane", CLINIC).status_code == 403
    assert town.client.get(MINE).status_code == 401


def test_a_visit_does_not_open_the_patients_records(town):
    """Omar sees Jane's appointment and nothing else about her."""
    town.open_clinic("omar")
    one = town.booked("jane", town.omar)
    town.post("omar", f"{PHYSIO}/{one}/accept")
    (row,) = town.get("omar", PHYSIO).json()
    assert row["assigned"] is False
    assert set(row["patient"]) == {"id", "full_name"}
    assert town.get("omar", f"/api/v1/physio/patients/{town.jane.id}").status_code == 404
    assert town.get("omar", f"/api/v1/physio/patients/{town.jane.id}/sessions").status_code == 404
    with acting_as(town.omar) as session:
        assert count(session, ExerciseSession) == 0
    assert town.get("jane", "/api/v1/auth/me").json()["physiotherapist"]["id"] == str(town.sarah.id)


def test_the_database_isolates_appointments_by_itself(town):
    town.open_clinic("sarah")
    town.open_clinic("omar", offers_in_person=False)
    town.put("jane", LOCALITY, {"city": "Lahore"})
    town.booked("jane", town.sarah)
    rows = {
        "jane": (1, 1, 1, 1),
        "sarah": (1, 1, 1, 0),
        "ali": (0, 1, 1, 0),
        "omar": (0, 1, 1, 0),  # his own clinic, switched off
        "nadia": (0, 0, 0, 0),
        "admin": (0, 0, 0, 0),
    }
    for who, expected in rows.items():
        with acting_as(getattr(town, who)) as session:
            seen = tuple(
                count(session, model) for model in (Appointment, ClinicProfile, ClinicHours, PatientLocality)
            )
        assert seen == expected, who
    with acting_as() as session:
        assert count(session, Appointment) == 0


def test_the_database_lets_only_the_physiotherapist_accept(town):
    town.open_clinic("sarah")
    town.booked("jane", town.sarah)
    accept = update(Appointment).values(status="accepted", answered_at=NOW)
    with acting_as(town.jane) as session, pytest.raises(DBAPIError, match="row-level security"):
        session.execute(accept)
    with acting_as(town.omar) as session:
        assert session.execute(accept).rowcount == 0
    with acting_as(town.sarah) as session:
        assert session.execute(accept).rowcount == 1
    with acting_as(town.sarah) as session, pytest.raises(DBAPIError, match="permission denied"):
        session.execute(Appointment.__table__.delete())


# --- Accounts that close -------------------------------------------------------


def test_switching_an_account_off_cancels_what_is_ahead_and_says_so(town, db):
    town.open_clinic("nadia")
    town.booked("jane", town.nadia)
    done = town.post("admin", f"/api/v1/admin/users/{town.nadia.id}/deactivate")
    assert done.status_code == 200, done.text

    (row,) = town.get("jane", MINE).json()
    assert (row["status"], row["cancelled_by"]) == ("cancelled", "system")
    note = db.execute(select(Notification).where(Notification.recipient_id == town.jane.id)).scalar_one()
    assert note.kind == "appointment_cancelled"


def test_the_demo_clinics_are_created_once(db, make):
    from app import seed

    demo = make.account(Role.physiotherapist)
    for _ in range(2):
        seed.ensure_demo_clinics(db, demo, "Demo-Password-1")
    assert count(db, ClinicProfile, ClinicProfile.offers_in_person.is_(True)) == 3
    assert demo.id in set(db.execute(select(ClinicProfile.physiotherapist_id)).scalars())
