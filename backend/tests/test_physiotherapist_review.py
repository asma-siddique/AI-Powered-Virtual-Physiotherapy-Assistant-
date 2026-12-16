"""Physiotherapist onboarding, B3: an admin reviews registrations."""

import uuid

import pytest
from sqlalchemy import select

from app.models import Account, AuditLog, Notification, PhysiotherapistProfile, Role
from tests.conftest import bearer, sign_in

APPLY = "/api/v1/auth/apply"
REVIEW = "/api/v1/admin/physiotherapist-applications"
USERS = "/api/v1/admin/users"


def apply(client, name: str, number: str) -> str:
    response = client.post(
        APPLY,
        json={
            "full_name": name,
            "identifier": f"{uuid.uuid4().hex[:8]}@example.test",
            "password": "Recover-2026",
            "licence_number": number,
        },
    )
    assert response.status_code == 201, response.text
    return response.json()["account"]["id"]


@pytest.fixture
def admin(make) -> Account:
    return make.account(Role.admin, full_name="Alex Morgan")


@pytest.fixture
def headers(client, admin) -> dict:
    return bearer(sign_in(client, admin))


def notices(db, account_id) -> list[Notification]:
    db.expire_all()
    return list(db.execute(select(Notification).where(Notification.recipient_id == account_id)).scalars())


# --- The queue ----------------------------------------------------------------


def test_admins_hear_of_each_application_and_see_the_queue_oldest_first(client, db, admin, headers):
    first = apply(client, "Dr. Hina Shah", "AHPC-1")
    second = apply(client, "Dr. Omar Farooq", "AHPC-2")

    queue = client.get(REVIEW, headers=headers).json()

    assert [a["account_id"] for a in queue] == [first, second]
    assert queue[0]["licence_number"] == "AHPC-1"
    assert queue[0]["council_name"] == "Allied Health Professionals Council (Pakistan)"
    assert queue[0]["status"] == "pending" and queue[0]["reviewed_by"] is None
    assert [n.kind for n in notices(db, admin.id)] == ["physiotherapist_applied"] * 2


def test_the_queue_shows_one_state_at_a_time(client, make, headers):
    waiting = apply(client, "Dr. Hina Shah", "AHPC-1")
    approved = apply(client, "Dr. Omar Farooq", "AHPC-2")
    client.post(f"{REVIEW}/{approved}/verify", headers=headers)

    def ids(status: str) -> list[str]:
        return [a["account_id"] for a in client.get(f"{REVIEW}?status={status}", headers=headers).json()]

    assert ids("pending") == [waiting]
    assert ids("verified") == [approved]
    assert ids("rejected") == []
    assert set(ids("all")) == {waiting, approved}
    assert client.get(f"{REVIEW}?status=maybe", headers=headers).status_code == 422


def test_only_admins_review(client, make):
    apply(client, "Dr. Hina Shah", "AHPC-1")
    physio = bearer(sign_in(client, make.account(Role.physiotherapist)))
    patient = bearer(sign_in(client, make.account(Role.patient)))

    for who in (physio, patient):
        assert client.get(REVIEW, headers=who).status_code == 403
    assert client.get(REVIEW).status_code == 401


# --- Deciding -----------------------------------------------------------------


def test_approving_records_who_checked_it_and_tells_the_physiotherapist(client, db, admin, headers):
    applicant = apply(client, "Dr. Hina Shah", "AHPC-1")

    response = client.post(f"{REVIEW}/{applicant}/verify", headers=headers)

    assert response.status_code == 200, response.text
    decided = response.json()
    assert decided["status"] == "verified" and decided["review_method"] == "manual"
    assert decided["reviewed_by"] == {"id": str(admin.id), "full_name": "Alex Morgan"}
    assert decided["reviewed_at"] is not None
    entry = db.execute(select(AuditLog).where(AuditLog.action == "physiotherapist.verified")).scalar_one()
    assert entry.actor_id == admin.id and entry.target_id == applicant
    [notice] = notices(db, uuid.UUID(applicant))
    assert notice.kind == "physiotherapist_reviewed" and "approved" in notice.title


def test_rejecting_needs_a_reason_the_physiotherapist_is_told(client, db, headers):
    applicant = apply(client, "Dr. Hina Shah", "AHPC-1")

    blank = client.post(f"{REVIEW}/{applicant}/reject", json={"reason": "  "}, headers=headers)
    assert blank.status_code == 422
    response = client.post(
        f"{REVIEW}/{applicant}/reject",
        json={"reason": "The council lists this number under another name."},
        headers=headers,
    )

    assert response.status_code == 200, response.text
    assert response.json()["status"] == "rejected"
    assert response.json()["review_note"] == "The council lists this number under another name."
    entry = db.execute(select(AuditLog).where(AuditLog.action == "physiotherapist.rejected")).scalar_one()
    assert entry.detail["reason"] == "The council lists this number under another name."
    [notice] = notices(db, uuid.UUID(applicant))
    assert notice.body == "The council lists this number under another name."


def test_a_decision_is_made_once(client, db, headers):
    applicant = apply(client, "Dr. Hina Shah", "AHPC-1")
    client.post(f"{REVIEW}/{applicant}/verify", headers=headers)

    for again in (
        client.post(f"{REVIEW}/{applicant}/verify", headers=headers),
        client.post(f"{REVIEW}/{applicant}/reject", json={"reason": "Changed my mind."}, headers=headers),
    ):
        assert again.status_code == 409
        assert again.json()["detail"]["code"] == "application_decided"
    db.expire_all()
    assert db.get(PhysiotherapistProfile, uuid.UUID(applicant)).status == "verified"


def test_an_unknown_application_is_not_found(client, make, headers):
    patient = make.account(Role.patient)  # an account, but no application

    for account in (patient.id, uuid.uuid4()):
        assert client.post(f"{REVIEW}/{account}/verify", headers=headers).status_code == 404


def test_a_rejected_number_is_free_for_its_real_holder(client, headers):
    imposter = apply(client, "Someone Else", "AHPC-1")
    client.post(f"{REVIEW}/{imposter}/reject", json={"reason": "Not their registration."}, headers=headers)

    apply(client, "Dr. Hina Shah", "AHPC-1")  # no 409 any more


# --- Physiotherapists who did not apply ----------------------------------------


def test_an_admin_creating_a_physiotherapist_gives_the_number_they_checked(client, db, make, headers):
    body = {"full_name": "Dr. Omar Farooq", "identifier": "omar@clinic.test", "role": "physiotherapist"}

    assert client.post(USERS, json=body, headers=headers).status_code == 422  # no number
    patient_with_number = {**body, "role": "admin", "licence_number": "AHPC-9"}
    assert client.post(USERS, json=patient_with_number, headers=headers).status_code == 422

    apply(client, "Dr. Hina Shah", "AHPC-9")
    taken = client.post(USERS, json={**body, "licence_number": "ahpc-9"}, headers=headers)
    assert taken.status_code == 409
    assert taken.json()["detail"]["code"] == "registration_number_taken"
    assert db.execute(select(Account).where(Account.email == "omar@clinic.test")).first() is None


def test_an_account_does_not_become_a_physiotherapist_by_a_role_change(client, db, make, headers):
    other_admin = make.account(Role.admin)

    to_physio = {"role": "physiotherapist"}
    response = client.post(f"{USERS}/{other_admin.id}/role", json=to_physio, headers=headers)

    assert response.status_code == 409
    assert response.json()["detail"]["code"] == "physiotherapist_must_apply"
    db.expire_all()
    assert db.get(Account, other_admin.id).role == Role.admin


def test_a_former_physiotherapist_keeps_their_checked_registration(client, db, headers):
    physio = apply(client, "Dr. Hina Shah", "AHPC-1")
    client.post(f"{REVIEW}/{physio}/verify", headers=headers)

    for role in ("admin", "physiotherapist"):
        response = client.post(f"{USERS}/{physio}/role", json={"role": role}, headers=headers)
        assert response.status_code == 200, response.text


def test_an_unapproved_applicant_does_not_return_as_a_physiotherapist(client, headers):
    # A pending physiotherapist made admin must not come back unchecked.
    applicant = apply(client, "Dr. Hina Shah", "AHPC-1")
    client.post(f"{USERS}/{applicant}/role", json={"role": "admin"}, headers=headers)

    back = client.post(f"{USERS}/{applicant}/role", json={"role": "physiotherapist"}, headers=headers)

    assert back.status_code == 409
