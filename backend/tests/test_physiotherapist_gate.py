"""Physiotherapist onboarding, B4: only an approved physiotherapist works with
patients. One waiting for a review, or rejected, sees their own status and
nothing else."""

import importlib
import pkgutil
import re
import uuid

import pytest
from fastapi import APIRouter
from fastapi.routing import APIRoute

from app import routers
from app.deps import require_verified_physiotherapist
from app.models import Account, Role
from tests.conftest import bearer, sign_in

APPLY = "/api/v1/auth/apply"
REVIEW = "/api/v1/admin/physiotherapist-applications"
USERS = "/api/v1/admin/users"


def apply(client, number: str = "AHPC-1") -> tuple[str, dict]:
    response = client.post(
        APPLY,
        json={
            "full_name": "Dr. Hina Shah",
            "identifier": f"{uuid.uuid4().hex[:8]}@example.test",
            "password": "Recover-2026",
            "licence_number": number,
        },
    )
    assert response.status_code == 201, response.text
    body = response.json()
    return body["account"]["id"], bearer(body)


@pytest.fixture
def admin(client, make) -> dict:
    return bearer(sign_in(client, make.account(Role.admin)))


def _guarded(dependant) -> bool:
    return any(d.call is require_verified_physiotherapist or _guarded(d) for d in dependant.dependencies)


def _routers() -> list[APIRouter]:
    """Every router in app/routers, whatever it is called there."""
    found = []
    for module in pkgutil.iter_modules(routers.__path__):
        loaded = importlib.import_module(f"app.routers.{module.name}")
        found += [value for value in vars(loaded).values() if isinstance(value, APIRouter)]
    return found


# Every endpoint only an approved physiotherapist may use, found from the
# routers themselves, so a new one cannot be left out of this test.
PHYSIO_ONLY = sorted(
    {
        (method, f"/api/v1{route.path}")
        for router in _routers()
        for route in router.routes
        if isinstance(route, APIRoute) and _guarded(route.dependant)
        for method in route.methods
    }
)


def test_every_physiotherapist_endpoint_goes_through_the_gate():
    # A sanity check that the search finds them: invite codes, patients,
    # plans, sessions, chat, feedback and insights.
    paths = {path for _, path in PHYSIO_ONLY}
    assert len(paths) > 20
    assert "/api/v1/physio/invite-codes" in paths
    assert all(path.startswith("/api/v1/physio") for path in paths)


@pytest.mark.parametrize(("method", "path"), PHYSIO_ONLY)
def test_a_physiotherapist_waiting_for_review_reaches_no_patient_feature(client, method, path):
    _, headers = apply(client)
    url = re.sub(r"\{[^}]+\}", str(uuid.uuid4()), path)

    response = client.request(method, url, headers=headers, json={})

    assert response.status_code == 403, response.text
    assert response.json()["detail"]["code"] == "physiotherapist_pending"


def test_the_applicant_sees_their_own_status_and_notifications(client):
    _, headers = apply(client, "ahpc-12345")

    me = client.get("/api/v1/auth/me", headers=headers).json()

    assert me["registration"] == {
        "status": "pending",
        "licence_number": "AHPC-12345",
        "council": "AHPC",
        "council_name": "Allied Health Professionals Council (Pakistan)",
        "review_note": None,
    }
    assert client.get("/api/v1/notifications", headers=headers).status_code == 200


def test_approval_opens_the_physiotherapist_features_at_once(client, admin):
    account_id, headers = apply(client)
    assert client.post("/api/v1/physio/invite-codes", headers=headers).status_code == 403

    client.post(f"{REVIEW}/{account_id}/verify", headers=admin)

    # The same sign-in: the gate reads the status on every request.
    assert client.post("/api/v1/physio/invite-codes", headers=headers).status_code == 201
    assert client.get("/api/v1/auth/me", headers=headers).json()["registration"]["status"] == "verified"


def test_a_rejected_physiotherapist_is_told_why_and_stays_out(client, admin):
    account_id, headers = apply(client)
    reason = "The council lists this number under another name."
    client.post(f"{REVIEW}/{account_id}/reject", json={"reason": reason}, headers=admin)

    refused = client.get("/api/v1/physio/patients", headers=headers)
    me = client.get("/api/v1/auth/me", headers=headers).json()

    assert refused.status_code == 403
    assert refused.json()["detail"]["code"] == "physiotherapist_rejected"
    assert me["registration"]["status"] == "rejected"
    assert me["registration"]["review_note"] == reason


def test_signing_in_says_how_the_registration_stands(client, make):
    pending = make.account(Role.physiotherapist, verified=False)
    approved = make.account(Role.physiotherapist)

    # No profile at all (made before onboarding could exist) is not approved.
    assert sign_in(client, pending)["registration"] is None
    assert sign_in(client, approved)["registration"]["status"] == "verified"
    assert sign_in(client, make.account(Role.patient))["registration"] is None


def test_a_patient_cannot_join_through_an_unapproved_physiotherapist(client, db, make):
    unapproved = make.account(Role.physiotherapist, verified=False)
    make.invite(unapproved)

    response = client.post(
        "/api/v1/auth/register",
        json={
            "full_name": "Jane Cooper",
            "identifier": "jane@example.test",
            "password": "Recover-2026",
            "invite_code": "PHY-TEST-CODE",
        },
    )

    assert response.status_code == 400
    assert response.json()["detail"]["code"] == "invite_invalid"


def test_an_admin_cannot_give_a_patient_to_an_unapproved_physiotherapist(client, db, make, admin):
    unapproved = make.account(Role.physiotherapist, verified=False)
    approved = make.account(Role.physiotherapist)
    patient = make.patient_of(approved)

    created = client.post(
        USERS,
        json={
            "full_name": "Jane Cooper",
            "identifier": "jane@example.test",
            "role": "patient",
            "physiotherapist_id": str(unapproved.id),
        },
        headers=admin,
    )
    moved = client.post(
        f"{USERS}/{patient.id}/reassign", json={"physiotherapist_id": str(unapproved.id)}, headers=admin
    )

    for response in (created, moved):
        assert response.status_code == 422
        assert response.json()["detail"]["code"] == "physiotherapist_invalid"
    db.expire_all()
    assert db.get(Account, patient.id) is not None
