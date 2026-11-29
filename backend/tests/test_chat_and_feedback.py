"""Chat between a patient and their physiotherapist, and patient feedback
with the staff's answers (migration 0018)."""

import pytest
from sqlalchemy import select, text, update
from sqlalchemy.exc import ProgrammingError

from app.models import AuditLog, Feedback, Message, Notification, Role
from tests.conftest import bearer, sign_in
from tests.test_repetitions import Arm
from tests.test_rls import acting_as, count
from tests.test_sessions import SESSIONS, Case, good_setup

PATIENT_CHAT = "/api/v1/patient/messages"
PATIENT_FEEDBACK = "/api/v1/patient/feedback"
PHYSIO_FEEDBACK = "/api/v1/physio/feedback"
ADMIN_FEEDBACK = "/api/v1/admin/feedback"


def physio_chat(patient) -> str:
    return f"/api/v1/physio/patients/{patient.id}/messages"


class Clinic:
    """Sarah treats Jane and Ali; Omar treats Marcus; and an admin."""

    def __init__(self, client, make) -> None:
        self.client = client
        self.sarah = make.account(Role.physiotherapist, full_name="Sarah Malik")
        self.omar = make.account(Role.physiotherapist, full_name="Omar Farooq")
        self.admin = make.account(Role.admin, full_name="Ayesha Admin")
        self.jane = make.patient_of(self.sarah)
        self.jane.full_name = "Jane Doe"
        self.ali = make.patient_of(self.sarah)
        self.marcus = make.patient_of(self.omar)
        make.db.commit()
        self.headers = {
            name: bearer(sign_in(client, getattr(self, name)))
            for name in ("sarah", "omar", "admin", "jane", "ali", "marcus")
        }

    def get(self, who: str, path: str, **params):
        return self.client.get(path, params=params or None, headers=self.headers[who])

    def post(self, who: str, path: str, body: dict | None = None):
        return self.client.post(path, json=body, headers=self.headers[who])


@pytest.fixture
def clinic(client, make) -> Clinic:
    return Clinic(client, make)


# --- Chat ----------------------------------------------------------------------


def test_a_patient_and_their_physiotherapist_exchange_messages(clinic):
    sent = clinic.post("jane", PATIENT_CHAT, {"body": "  My knee hurts after squats.  "})
    assert sent.status_code == 201, sent.text
    assert (sent.json()["body"], sent.json()["mine"]) == ("My knee hurts after squats.", True)
    assert clinic.post("sarah", physio_chat(clinic.jane), {"body": "Stop squats for now."}).status_code == 201

    mine = clinic.get("jane", PATIENT_CHAT).json()
    assert mine["with_person"]["full_name"] == "Sarah Malik"
    assert mine["can_send"] is True
    assert [(m["body"], m["mine"]) for m in mine["messages"]] == [
        ("My knee hurts after squats.", True),
        ("Stop squats for now.", False),
    ]
    assert mine["unread"] == 1

    theirs = clinic.get("sarah", physio_chat(clinic.jane)).json()
    assert theirs["with_person"]["id"] == str(clinic.jane.id)
    assert [m["mine"] for m in theirs["messages"]] == [False, True]
    assert theirs["unread"] == 1


def test_reading_a_conversation_marks_only_the_other_persons_messages_read(clinic, db):
    clinic.post("jane", PATIENT_CHAT, {"body": "Hello"})
    clinic.post("sarah", physio_chat(clinic.jane), {"body": "Hi Jane"})

    assert clinic.post("jane", f"{PATIENT_CHAT}/read").status_code == 204
    read = dict(db.execute(select(Message.body, Message.read_at)).all())
    assert read["Hi Jane"] is not None
    assert read["Hello"] is None  # Sarah has not opened it yet
    assert clinic.get("jane", PATIENT_CHAT).json()["unread"] == 0

    assert clinic.post("sarah", f"{physio_chat(clinic.jane)}/read").status_code == 204
    assert clinic.get("sarah", physio_chat(clinic.jane)).json()["unread"] == 0


def test_the_conversation_list_has_every_patient_the_latest_first(clinic, time):
    clinic.post("ali", PATIENT_CHAT, {"body": "First"})
    time.advance(minutes=1)
    clinic.post("jane", PATIENT_CHAT, {"body": "Second"})
    time.advance(minutes=1)
    clinic.post("jane", PATIENT_CHAT, {"body": "Third"})
    clinic.headers["sarah"] = bearer(sign_in(clinic.client, clinic.sarah))

    rows = clinic.get("sarah", "/api/v1/physio/conversations").json()
    assert [(r["patient"]["id"], r["last_message"]["body"], r["unread"]) for r in rows] == [
        (str(clinic.jane.id), "Third", 2),
        (str(clinic.ali.id), "First", 1),
    ]
    # Omar's patient is not Sarah's to talk to.
    assert str(clinic.marcus.id) not in {r["patient"]["id"] for r in rows}
    (marcus,) = clinic.get("omar", "/api/v1/physio/conversations").json()
    assert (marcus["last_message"], marcus["unread"]) == (None, 0)


def test_a_burst_of_messages_is_one_notification_until_it_is_read(clinic, db):
    for body in ("One", "Two", "Three"):
        clinic.post("jane", PATIENT_CHAT, {"body": body})
    notes = (
        db.execute(select(Notification).where(Notification.recipient_id == clinic.sarah.id)).scalars().all()
    )
    assert [(n.kind, n.link) for n in notes] == [("chat_message", f"/physio/chat?patient={clinic.jane.id}")]
    # Nothing of what was written goes into the notification.
    assert "One" not in notes[0].body

    clinic.post("sarah", f"{physio_chat(clinic.jane)}/read")
    clinic.post("jane", PATIENT_CHAT, {"body": "Four"})
    assert count(db, Notification, Notification.recipient_id == clinic.sarah.id) == 2


def test_nobody_else_can_read_or_write_a_conversation(clinic):
    clinic.post("jane", PATIENT_CHAT, {"body": "Private"})
    # Omar is not Jane's physiotherapist: the same "not found" as everywhere.
    assert clinic.get("omar", physio_chat(clinic.jane)).status_code == 404
    assert clinic.post("omar", physio_chat(clinic.jane), {"body": "Hi"}).status_code == 404
    assert clinic.post("omar", f"{physio_chat(clinic.jane)}/read").status_code == 404
    # Admins and patients have no way in.
    assert clinic.get("admin", physio_chat(clinic.jane)).status_code == 403
    assert clinic.get("admin", PATIENT_CHAT).status_code == 403
    assert clinic.get("jane", physio_chat(clinic.jane)).status_code == 403
    # Another patient sees only their own conversation.
    assert clinic.get("ali", PATIENT_CHAT).json()["messages"] == []


def test_the_database_hides_a_conversation_from_everyone_outside_it(clinic):
    clinic.post("jane", PATIENT_CHAT, {"body": "Private"})
    for outsider in (clinic.omar, clinic.admin, clinic.ali, None):
        with acting_as(outsider) as session:
            assert count(session, Message) == 0, outsider
    for insider in (clinic.jane, clinic.sarah):
        with acting_as(insider) as session:
            assert count(session, Message) == 1
    # Nobody can delete a message.
    with acting_as(clinic.jane) as session, pytest.raises(ProgrammingError):
        session.execute(text("DELETE FROM messages"))


@pytest.mark.parametrize("body", ["", "   ", "x" * 2001])
def test_a_message_must_have_something_in_it_and_not_too_much(clinic, body):
    assert clinic.post("jane", PATIENT_CHAT, {"body": body}).status_code == 422


def test_a_patient_without_a_physiotherapist_cannot_send(clinic, make):
    loner = make.account(Role.patient)
    headers = bearer(sign_in(clinic.client, loner))
    thread = clinic.client.get(PATIENT_CHAT, headers=headers).json()
    assert (thread["with_person"], thread["can_send"]) == (None, False)
    refused = clinic.client.post(PATIENT_CHAT, json={"body": "Anyone?"}, headers=headers)
    assert refused.status_code == 409
    assert refused.json()["detail"]["code"] == "no_physiotherapist"


def test_after_a_reassignment_the_new_physiotherapist_starts_a_new_conversation(clinic):
    clinic.post("jane", PATIENT_CHAT, {"body": "To Sarah"})
    moved = clinic.post(
        "admin", f"/api/v1/admin/users/{clinic.jane.id}/reassign", {"physiotherapist_id": str(clinic.omar.id)}
    )
    assert moved.status_code == 200, moved.text

    assert clinic.get("sarah", physio_chat(clinic.jane)).status_code == 404
    assert clinic.get("omar", physio_chat(clinic.jane)).json()["messages"] == []
    thread = clinic.get("jane", PATIENT_CHAT).json()
    assert (thread["with_person"]["full_name"], thread["messages"]) == ("Omar Farooq", [])


# --- Feedback ------------------------------------------------------------------


def test_feedback_reaches_the_physiotherapist_and_the_admins(clinic, db):
    given = clinic.post(
        "jane", PATIENT_FEEDBACK, {"category": "app", "rating": 4, "message": "Voice is great."}
    )
    assert given.status_code == 201, given.text
    assert given.json()["status"] == "open"
    assert given.json()["physiotherapist"]["full_name"] == "Sarah Malik"

    assert [f["message"] for f in clinic.get("sarah", PHYSIO_FEEDBACK).json()] == ["Voice is great."]
    assert [f["patient"]["id"] for f in clinic.get("admin", ADMIN_FEEDBACK).json()] == [str(clinic.jane.id)]
    assert clinic.get("omar", PHYSIO_FEEDBACK).json() == []

    (note,) = db.execute(select(Notification).where(Notification.recipient_id == clinic.sarah.id)).scalars()
    assert (note.kind, note.link) == ("feedback_received", "/physio/feedback")
    (entry,) = db.execute(select(AuditLog).where(AuditLog.action == "feedback.submitted")).scalars()
    # The trail says that feedback was given, never what it said.
    assert entry.detail == {"category": "app", "rating": 4}


def test_an_answer_resolves_the_feedback_and_the_patient_sees_it(clinic, db):
    feedback_id = clinic.post(
        "jane", PATIENT_FEEDBACK, {"category": "exercises", "message": "Too hard"}
    ).json()["id"]
    answered = clinic.post(
        "sarah", f"{PHYSIO_FEEDBACK}/{feedback_id}/respond", {"response": "I will lower the reps."}
    )
    assert answered.status_code == 200, answered.text
    assert (answered.json()["status"], answered.json()["responded_by"]["full_name"]) == (
        "resolved",
        "Sarah Malik",
    )

    (mine,) = clinic.get("jane", PATIENT_FEEDBACK).json()
    assert (mine["response"], mine["status"]) == ("I will lower the reps.", "resolved")
    assert clinic.get("sarah", PHYSIO_FEEDBACK).json() == []
    assert len(clinic.get("sarah", PHYSIO_FEEDBACK, state="resolved").json()) == 1
    assert count(db, Notification, Notification.kind == "feedback_answered") == 1

    # An admin can answer too, and leave it open.
    reopened = clinic.post(
        "admin", f"{ADMIN_FEEDBACK}/{feedback_id}/respond", {"response": "Following up.", "resolve": False}
    )
    assert (reopened.json()["status"], reopened.json()["responded_by"]["full_name"]) == (
        "open",
        "Ayesha Admin",
    )


def test_only_the_physiotherapist_it_was_written_to_can_answer(clinic):
    feedback_id = clinic.post("jane", PATIENT_FEEDBACK, {"category": "other", "message": "Hi"}).json()["id"]
    assert (
        clinic.post("omar", f"{PHYSIO_FEEDBACK}/{feedback_id}/respond", {"response": "x"}).status_code == 404
    )
    assert (
        clinic.post("jane", f"{PHYSIO_FEEDBACK}/{feedback_id}/respond", {"response": "x"}).status_code == 403
    )
    assert clinic.get("jane", ADMIN_FEEDBACK).status_code == 403


def test_feedback_about_a_session_names_one_of_the_patients_own(client, make):
    arm = Arm(client, make)
    # Someone else's session, of another exercise (slugs are unique).
    other = Case(client, make, exercise="Wall Sit")
    other_session = other.start(good_setup()).json()["id"]
    assert client.post(f"{SESSIONS}/{arm.session_id}/end", headers=arm.headers).status_code == 200

    missing = client.post(
        PATIENT_FEEDBACK, json={"category": "session", "message": "That one"}, headers=arm.headers
    )
    assert missing.status_code == 422
    assert missing.json()["detail"]["code"] == "session_required"
    stranger = client.post(
        PATIENT_FEEDBACK,
        json={"category": "session", "message": "That one", "session_id": other_session},
        headers=arm.headers,
    )
    assert stranger.status_code == 404

    given = client.post(
        PATIENT_FEEDBACK,
        json={"category": "session", "message": "My shoulder clicked", "session_id": arm.session_id},
        headers=arm.headers,
    )
    assert given.status_code == 201, given.text
    assert given.json()["session"]["exercise_name"] == "Arm Abduction"
    (seen,) = client.get(PHYSIO_FEEDBACK, headers=arm.physio_headers).json()
    assert seen["session"]["id"] == arm.session_id


@pytest.mark.parametrize(
    "body",
    [
        {"category": "app", "message": ""},
        {"category": "app", "message": "ok", "rating": 6},
        {"category": "praise", "message": "ok"},
    ],
)
def test_feedback_that_does_not_make_sense_is_refused(clinic, body):
    assert clinic.post("jane", PATIENT_FEEDBACK, body).status_code == 422


def test_the_database_keeps_feedback_to_its_readers_and_forever(clinic):
    clinic.post("jane", PATIENT_FEEDBACK, {"category": "app", "message": "Mine"})
    for reader in (clinic.jane, clinic.sarah, clinic.admin):
        with acting_as(reader) as session:
            assert count(session, Feedback) == 1, reader
    for outsider in (clinic.ali, clinic.omar, None):
        with acting_as(outsider) as session:
            assert count(session, Feedback) == 0, outsider
    # The patient cannot answer their own feedback, and nobody can delete it.
    with acting_as(clinic.jane) as session:
        changed = session.execute(update(Feedback).values(response="Solved it myself"))
        assert changed.rowcount == 0
    with acting_as(clinic.admin) as session, pytest.raises(ProgrammingError):
        session.execute(text("DELETE FROM feedback"))
