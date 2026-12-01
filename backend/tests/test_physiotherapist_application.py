"""Physiotherapist onboarding, B2: a physiotherapist applies to join."""

import pytest
from sqlalchemy import func, select

from app import clock
from app.models import Account, AuditLog, PhysiotherapistProfile, Role
from tests.conftest import bearer

URL = "/api/v1/auth/apply"


def payload(**overrides) -> dict:
    return {
        "full_name": "Dr. Hina Shah",
        "identifier": "hina@example.test",
        "password": "Recover-2026",
        "licence_number": "AHPC-12345",
        **overrides,
    }


def profiles(db) -> list[PhysiotherapistProfile]:
    db.expire_all()
    return list(db.execute(select(PhysiotherapistProfile)).scalars())


def accounts(db) -> int:
    return db.execute(select(func.count()).select_from(Account)).scalar_one()


def test_applying_makes_a_physiotherapist_account_waiting_for_an_admin(client, db):
    response = client.post(URL, json=payload(licence_number="  ahpc-12345 "))

    assert response.status_code == 201, response.text
    body = response.json()
    assert body["account"]["role"] == "physiotherapist"
    assert body["account"]["email"] == "hina@example.test"

    [profile] = profiles(db)
    assert str(profile.account_id) == body["account"]["id"]
    assert profile.status == "pending"
    assert (profile.licence_number, profile.council) == ("AHPC-12345", "AHPC")
    assert profile.reviewed_by is None and profile.review_method is None

    # Signed straight in, to see how the application stands.
    me = client.get("/api/v1/auth/me", headers=bearer(body))
    assert me.status_code == 200 and me.json()["account"]["id"] == body["account"]["id"]


def test_an_application_is_audited_without_the_number(client, db):
    client.post(URL, json=payload())

    entry = db.execute(select(AuditLog).where(AuditLog.action == "account.applied")).scalar_one()
    assert entry.detail == {"role": "physiotherapist", "council": "AHPC"}


def test_an_applicant_cannot_choose_their_role_or_their_own_verdict(client, db):
    response = client.post(URL, json=payload(role="admin", status="verified", review_method="manual"))

    assert response.status_code == 201, response.text
    assert response.json()["account"]["role"] == "physiotherapist"
    assert profiles(db)[0].status == "pending"


def test_a_number_someone_else_applied_with_is_refused_and_nothing_is_kept(client, db, make):
    client.post(URL, json=payload())
    before = accounts(db)

    again = client.post(URL, json=payload(identifier="imposter@example.test", licence_number="ahpc-12345"))

    assert again.status_code == 409
    assert again.json()["detail"]["code"] == "registration_number_taken"
    assert accounts(db) == before  # no account without its profile
    assert len(profiles(db)) == 1


def test_a_rejected_claim_does_not_block_the_real_holder(client, db):
    client.post(URL, json=payload(identifier="imposter@example.test"))
    [false_claim] = profiles(db)
    false_claim.status, false_claim.review_method = "rejected", "manual"
    false_claim.reviewed_at, false_claim.review_note = clock.utcnow(), "Not their registration."
    db.commit()

    response = client.post(URL, json=payload())

    assert response.status_code == 201, response.text


def test_an_existing_email_gets_the_same_neutral_answer_as_patient_sign_up(client, db, make):
    make.account(Role.patient, "hina@example.test")

    response = client.post(URL, json=payload(identifier="HINA@example.test"))

    assert response.status_code == 400
    assert response.json()["detail"]["code"] == "registration_failed"
    assert profiles(db) == []


@pytest.mark.parametrize(
    "changes",
    [
        {"licence_number": ""},
        {"licence_number": "#12"},  # not as on a certificate
        {"licence_number": "A" * 41},
        {"council": "Some Other Council"},  # only the councils the app knows
        {"password": "short1"},
        {"full_name": " "},
    ],
)
def test_an_incomplete_application_is_refused(client, db, changes):
    response = client.post(URL, json=payload(**changes))

    assert response.status_code == 422
    assert accounts(db) == 0


def test_an_identifier_that_is_neither_email_nor_mobile_is_refused(client, db):
    response = client.post(URL, json=payload(identifier="not-an-identifier"))

    assert response.status_code == 422
    assert response.json()["detail"]["code"] == "identifier_invalid"


# --- Limits on applying (app.throttle) -------------------------------------------


def apply_as(client, n: int):
    return client.post(
        URL, json=payload(identifier=f"applicant{n}@example.test", licence_number=f"AHPC-9{n:04d}")
    )


@pytest.fixture
def addresses(monkeypatch):
    """Lets a test choose the address each application comes from."""
    from app.routers import auth  # noqa: PLC0415

    sender = {"ip": "203.0.113.7"}
    monkeypatch.setattr(auth, "client_ip", lambda request: sender["ip"])
    return sender


def test_one_address_may_apply_only_a_few_times_an_hour(client, db, addresses, time):
    for n in range(3):
        assert apply_as(client, n).status_code == 201

    refused = apply_as(client, 3)

    assert refused.status_code == 429
    detail = refused.json()["detail"]
    assert detail["code"] == "too_many_applications"
    assert 0 < detail["retry_after_seconds"] <= 3600
    assert "Try again in" in detail["message"]
    # Nothing was made, and no admin was told about it.
    assert db.execute(select(func.count()).select_from(PhysiotherapistProfile)).scalar_one() == 3
    assert db.execute(select(Account).where(Account.email == "applicant3@example.test")).first() is None

    # Another address is not held up by it.
    addresses["ip"] = "198.51.100.4"
    assert apply_as(client, 4).status_code == 201

    # An hour after the first, the first address may apply again.
    time.advance(hours=1, seconds=1)
    addresses["ip"] = "203.0.113.7"
    assert apply_as(client, 5).status_code == 201


def test_the_whole_site_has_a_limit_too(client, db, addresses, monkeypatch):
    from app.config import get_settings  # noqa: PLC0415

    monkeypatch.setattr(get_settings(), "apply_limit_per_hour", 2)
    for n in range(2):
        addresses["ip"] = f"192.0.2.{n + 1}"
        assert apply_as(client, n).status_code == 201

    addresses["ip"] = "192.0.2.99"
    refused = apply_as(client, 2)

    assert (refused.status_code, refused.json()["detail"]["code"]) == (429, "too_many_applications")


def test_admins_are_notified_only_of_applications_that_got_through(client, db, make, addresses):
    from app.models import Notification  # noqa: PLC0415

    make.account(Role.admin)
    for n in range(5):
        apply_as(client, n)

    assert db.execute(select(func.count()).select_from(Notification)).scalar_one() == 3
