"""Physiotherapist onboarding, B1: where a registration and its review are kept."""

import contextlib
from collections.abc import Iterator

import pytest
from alembic import command
from alembic.config import Config
from sqlalchemy import select, update
from sqlalchemy.exc import DBAPIError, IntegrityError
from sqlalchemy.orm import Session

from app import clock, rls
from app.db import get_engine
from app.models import Account, PhysiotherapistProfile, Role
from tests.conftest import BACKEND_DIR

COUNCIL = "AHPC"


def application(account: Account, **changes) -> PhysiotherapistProfile:
    """A physiotherapist's application, waiting for an admin."""
    fields = {
        "account_id": account.id,
        "licence_number": "AHPC-0001",
        "council": COUNCIL,
        "submitted_at": clock.utcnow(),
        **changes,
    }
    return PhysiotherapistProfile(**fields)


def migrate(direction: str, revision: str) -> None:
    config = Config(str(BACKEND_DIR / "alembic.ini"))
    config.set_main_option("script_location", str(BACKEND_DIR / "migrations"))
    getattr(command, direction)(config, revision)


@contextlib.contextmanager
def acting_as(account: Account | None = None) -> Iterator[Session]:
    """A database session as [account], or as nobody, the way a request has
    one. Whatever it does is rolled back."""
    with Session(get_engine(), expire_on_commit=False) as session:
        if account is not None:
            rls.set_user(session, account)
        yield session
        session.rollback()


def visible(session: Session) -> set:
    return set(session.execute(select(PhysiotherapistProfile.account_id)).scalars())


# --- The migration ------------------------------------------------------------


def test_physiotherapists_who_exist_already_are_marked_verified(db, make):
    physio = make.account(Role.physiotherapist)
    make.account(Role.patient)
    make.account(Role.admin)

    # Run migration 0019 again over accounts that are already there; this
    # also proves it can be undone.
    migrate("downgrade", "0018")
    migrate("upgrade", "head")

    [profile] = db.execute(select(PhysiotherapistProfile)).scalars()
    assert profile.account_id == physio.id  # nobody else gets a profile
    assert profile.status == "verified"
    assert profile.review_method == "existing_account"
    assert profile.reviewed_by is None and profile.reviewed_at is not None
    assert profile.licence_number is None  # they never gave one
    assert profile.submitted_at == physio.created_at


# --- What the database refuses ------------------------------------------------


DECIDED = {"review_method": "manual", "reviewed_at": clock.utcnow()}


@pytest.mark.parametrize(
    ("changes", "rule"),
    [
        ({"status": "approved", **DECIDED}, "status"),  # not one of the three states
        ({"status": "verified"}, "review_recorded"),  # a decision with no record of how or when
        (DECIDED, "review_recorded"),  # still pending, yet reviewed
        ({"status": "verified", **DECIDED, "review_method": "by_magic"}, "review_method"),
        ({"licence_number": None}, "registration"),  # a new application needs its registration
        ({"council": None}, "registration"),
        ({"status": "rejected", **DECIDED, "review_note": ""}, "review_note_length"),
    ],
)
def test_an_incomplete_or_inconsistent_profile_is_refused(db, make, changes, rule):
    db.add(application(make.account(Role.physiotherapist, verified=False), **changes))

    with pytest.raises(IntegrityError, match=f"ck_physiotherapist_profiles_{rule}"):
        db.commit()
    db.rollback()


def test_one_registration_cannot_be_claimed_by_two_accounts(db, make):
    db.add(application(make.account(Role.physiotherapist, verified=False)))
    db.commit()

    db.add(application(make.account(Role.physiotherapist, verified=False)))
    with pytest.raises(IntegrityError, match="uq_physiotherapist_profiles_registration"):
        db.commit()
    db.rollback()


def test_a_rejected_claim_does_not_keep_the_real_holder_out(db, make):
    rejected = {"status": "rejected", **DECIDED, "review_note": "Not theirs."}
    db.add(application(make.account(Role.physiotherapist, verified=False), **rejected))
    db.commit()

    db.add(application(make.account(Role.physiotherapist, verified=False)))
    db.commit()  # the same number, applied for again


# --- Who sees and changes a profile -------------------------------------------


@pytest.fixture
def two_applicants(db, make) -> tuple[Account, Account]:
    first = make.account(Role.physiotherapist, verified=False)
    second = make.account(Role.physiotherapist, verified=False)
    db.add_all([application(first), application(second, licence_number="AHPC-0002")])
    db.commit()
    return first, second


def test_a_physiotherapist_sees_only_their_own_profile(make, two_applicants):
    first, second = two_applicants

    with acting_as(first) as session:
        assert visible(session) == {first.id}
    with acting_as(make.account(Role.admin)) as session:
        assert visible(session) == {first.id, second.id}
    with acting_as(make.account(Role.patient)) as session:
        assert visible(session) == set()
    with acting_as() as session:
        assert visible(session) == set()


def test_a_physiotherapist_cannot_verify_themselves(db, make, two_applicants):
    first, _ = two_applicants
    verify = (
        update(PhysiotherapistProfile)
        .where(PhysiotherapistProfile.account_id == first.id)
        .values(status="verified", review_method="manual", reviewed_at=clock.utcnow())
    )

    with acting_as(first) as session:
        assert session.execute(verify).rowcount == 0
    db.expire_all()
    assert db.get(PhysiotherapistProfile, first.id).status == "pending"

    # An admin can: that is the review B3 builds a screen for.
    with acting_as(make.account(Role.admin)) as session:
        assert session.execute(verify).rowcount == 1


def test_a_physiotherapist_cannot_create_their_own_profile(make):
    applicant = make.account(Role.physiotherapist, verified=False)

    with acting_as(applicant) as session, pytest.raises(DBAPIError, match="row-level security"):
        session.add(application(applicant, status="verified", **DECIDED))
        session.flush()
