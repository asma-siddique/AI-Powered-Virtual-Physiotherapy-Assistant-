"""Physiotherapist registrations and an admin's review of them (onboarding,
migration 0019).

The app never checks a registration by itself: an admin looks the number up
on the council's own website and records the decision here. Every profile is
written as the system or by an admin, so nobody can verify themselves."""

import uuid
from datetime import datetime

from sqlalchemy import select
from sqlalchemy.exc import IntegrityError
from sqlalchemy.orm import Session

from app import audit, clock, errors, notifications, rls
from app.admin_schemas import ApplicationOut
from app.models import Account, PhysiotherapistProfile, Role
from app.schemas import COUNCILS, PersonRef

STATUSES = ("pending", "verified", "rejected")


def _save(db: Session, profile: PhysiotherapistProfile) -> None:
    """Adds the profile; a registration another live profile holds is a 409,
    and nothing of the request is kept."""
    db.add(profile)
    try:
        db.flush()
    except IntegrityError as exc:
        db.rollback()
        if "uq_physiotherapist_profiles_registration" in str(exc.orig):
            raise errors.registration_number_taken() from exc
        raise


def add_application(db: Session, account: Account, licence_number: str, council: str) -> None:
    """A pending profile for someone who applied, and a note to every admin."""
    now = clock.utcnow()
    # Nobody is signed in yet: the system writes it, and tells the admins.
    with rls.system(db):
        _save(
            db,
            PhysiotherapistProfile(
                account_id=account.id, licence_number=licence_number, council=council, submitted_at=now
            ),
        )
        admins = db.execute(
            select(Account.id).where(Account.role == Role.admin, Account.is_active.is_(True))
        ).scalars()
        for admin_id in admins:
            notifications.send(
                db,
                admin_id,
                notifications.PHYSIOTHERAPIST_APPLIED,
                "A physiotherapist applied to join",
                f"{account.full_name} is waiting for their registration to be checked.",
                link="/admin/applications",
            )


def add_checked_by(db: Session, admin: Account, account: Account, licence_number: str, council: str) -> None:
    """The profile of a physiotherapist an admin created, having checked the
    registration on the council's website first."""
    now = clock.utcnow()
    _save(
        db,
        PhysiotherapistProfile(
            account_id=account.id,
            licence_number=licence_number,
            council=council,
            submitted_at=now,
            status="verified",
            review_method="manual",
            reviewed_by=admin.id,
            reviewed_at=now,
        ),
    )


def add_seeded(db: Session, account: Account) -> None:
    """The demo physiotherapist: no real registration, and said so."""
    now = clock.utcnow()
    _save(
        db,
        PhysiotherapistProfile(
            account_id=account.id,
            submitted_at=now,
            status="verified",
            review_method="seeded",
            reviewed_at=now,
        ),
    )


def status_of(db: Session, account_id: uuid.UUID) -> str | None:
    """ "pending", "verified" or "rejected"; None for an account with no
    registration. Read as the system, so it works before anyone is signed in
    (an invite code being redeemed) as well as for the person themselves."""
    with rls.system(db):
        profile = db.get(PhysiotherapistProfile, account_id)
        return profile.status if profile is not None else None


def is_verified(db: Session, account_id: uuid.UUID) -> bool:
    """Whether this account's registration has been checked and approved."""
    return status_of(db, account_id) == "verified"


def _out(profile: PhysiotherapistProfile, account: Account, reviewer: Account | None) -> ApplicationOut:
    return ApplicationOut(
        account_id=account.id,
        full_name=account.full_name,
        email=account.email,
        mobile=account.mobile,
        is_active=account.is_active,
        licence_number=profile.licence_number,
        council=profile.council,
        council_name=COUNCILS.get(profile.council) if profile.council else None,
        status=profile.status,
        submitted_at=profile.submitted_at,
        review_method=profile.review_method,
        reviewed_by=PersonRef.model_validate(reviewer) if reviewer else None,
        reviewed_at=profile.reviewed_at,
        review_note=profile.review_note,
    )


def applications(db: Session, status: str | None) -> list[ApplicationOut]:
    """Profiles in one state (every state when None), oldest first: the
    admin's queue is worked from the front."""
    query = select(PhysiotherapistProfile).order_by(
        PhysiotherapistProfile.submitted_at, PhysiotherapistProfile.account_id
    )
    if status is not None:
        query = query.where(PhysiotherapistProfile.status == status)
    profiles = list(db.execute(query).scalars())
    ids = {p.account_id for p in profiles} | {p.reviewed_by for p in profiles if p.reviewed_by}
    people = {a.id: a for a in db.execute(select(Account).where(Account.id.in_(ids))).scalars()}
    return [_out(p, people[p.account_id], people.get(p.reviewed_by)) for p in profiles]


def _pending(db: Session, account_id: uuid.UUID) -> tuple[PhysiotherapistProfile, Account]:
    # Row lock: two admins deciding at once are handled one after the other,
    # and the second finds it already decided.
    query = select(PhysiotherapistProfile).where(PhysiotherapistProfile.account_id == account_id)
    profile = db.execute(query.with_for_update()).scalar_one_or_none()
    if profile is None:
        raise errors.not_found("There is no application from this account.")
    if profile.status != "pending":
        raise errors.conflict(
            "application_decided", f"This application has already been {profile.status}. Refresh the list."
        )
    account = db.get(Account, account_id)
    assert account is not None  # the foreign key guarantees it
    return profile, account


def _decide(
    db: Session, admin: Account, profile: PhysiotherapistProfile, status: str, now: datetime, note: str | None
) -> None:
    profile.status = status
    profile.review_method = "manual"
    profile.reviewed_by = admin.id
    profile.reviewed_at = now
    profile.review_note = note


def verify(db: Session, admin: Account, account_id: uuid.UUID, ip: str | None) -> ApplicationOut:
    """The admin found the registration on the council's website and it is
    this person's."""
    profile, account = _pending(db, account_id)
    _decide(db, admin, profile, "verified", clock.utcnow(), None)
    audit.record(
        db,
        "physiotherapist.verified",
        actor_id=admin.id,
        target_type="account",
        target_id=account.id,
        detail={"council": profile.council, "method": "manual"},
        ip=ip,
    )
    notifications.send(
        db,
        account.id,
        notifications.PHYSIOTHERAPIST_REVIEWED,
        "Your registration was approved",
        "An admin checked your registration. You can now invite patients.",
        link="/physio",
    )
    return _out(profile, account, admin)


def reject(db: Session, admin: Account, account_id: uuid.UUID, reason: str, ip: str | None) -> ApplicationOut:
    """The admin could not match the registration to this person. The reason
    is shown to the applicant, and the number is free for its real holder."""
    profile, account = _pending(db, account_id)
    _decide(db, admin, profile, "rejected", clock.utcnow(), reason)
    audit.record(
        db,
        "physiotherapist.rejected",
        actor_id=admin.id,
        target_type="account",
        target_id=account.id,
        detail={"council": profile.council, "reason": reason},
        ip=ip,
    )
    notifications.send(
        db,
        account.id,
        notifications.PHYSIOTHERAPIST_REVIEWED,
        "Your application was not approved",
        reason,
        link="/physio",
    )
    return _out(profile, account, admin)
