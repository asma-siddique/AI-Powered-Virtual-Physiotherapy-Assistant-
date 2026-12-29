"""The first admin of a hosted database (`python -m app.first_admin`)."""

import pytest
from sqlalchemy import select

from app import first_admin
from app.config import get_settings
from app.models import Account, Role

PASSWORD = "First-Admin-2026"


@pytest.fixture
def details(monkeypatch):
    def give(email: str | None = "Owner@Clinic.test", password: str | None = PASSWORD) -> None:
        monkeypatch.setattr(get_settings(), "first_admin_name", "Clinic Owner")
        monkeypatch.setattr(get_settings(), "first_admin_email", email)
        monkeypatch.setattr(get_settings(), "first_admin_password", password)

    return give


def admins(db) -> list[Account]:
    return list(db.execute(select(Account).where(Account.role == Role.admin)).scalars())


def test_the_first_admin_can_sign_in(client, db, details):
    details()

    first_admin.main()

    assert [(a.full_name, a.email) for a in admins(db)] == [("Clinic Owner", "owner@clinic.test")]
    signed_in = client.post(
        "/api/v1/auth/login", json={"identifier": "owner@clinic.test", "password": PASSWORD}
    )
    assert signed_in.status_code == 200, signed_in.text


def test_with_an_admin_already_there_nothing_happens(db, details):
    details()
    first_admin.main()
    details(email="other@clinic.test", password="Another-Admin-2026")

    first_admin.main()

    assert [a.email for a in admins(db)] == ["owner@clinic.test"]


def test_without_the_details_nothing_happens(db, details):
    details(email=None, password=None)

    first_admin.main()

    assert admins(db) == []


def test_a_weak_password_is_refused(db, details):
    details(password="short")

    with pytest.raises(SystemExit, match="FIRST_ADMIN_PASSWORD"):
        first_admin.main()

    assert admins(db) == []
