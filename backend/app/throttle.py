"""Limits on what anyone can do without signing in.

Applying to join as a physiotherapist (POST /auth/apply) is open to anyone:
each application makes an account and notifies every admin. Without a limit,
a script could fill the accounts table and bury the admins' notifications.
Applications are counted from the audit log, which records every one with
its address and time, so no other store is needed:

- per address: at most `apply_limit_per_ip_per_hour` in any hour, which
  leaves room for a few colleagues behind one clinic's connection;
- across the site: at most `apply_limit_per_hour`, so a script spread over
  many addresses cannot flood the admins either.

Applications from one address are checked one after the other (a lock held
until the transaction ends), so a burst sent at once cannot all pass before
any is counted.
"""

from datetime import timedelta

from sqlalchemy import func, select, text
from sqlalchemy.orm import Session

from app import clock, errors
from app.config import get_settings
from app.models import AuditLog

APPLIED = "account.applied"
WINDOW = timedelta(hours=1)


def _retry_after(db: Session, *where) -> int:
    """Seconds until the oldest application in the window leaves it."""
    oldest = db.execute(select(func.min(AuditLog.created_at)).where(*where)).scalar_one()
    return max(1, int((oldest + WINDOW - clock.utcnow()).total_seconds()))


def check_application(db: Session, ip: str | None) -> None:
    """Refuses an application over either limit, with how long to wait."""
    settings = get_settings()
    since = clock.utcnow() - WINDOW
    recent = (AuditLog.action == APPLIED, AuditLog.created_at > since)
    # One address at a time; released when the transaction ends.
    db.execute(text("SELECT pg_advisory_xact_lock(hashtext(:key))"), {"key": f"apply:{ip or '-'}"})
    if ip is not None:
        from_here = (*recent, AuditLog.ip == ip)
        if (
            db.execute(select(func.count()).where(*from_here)).scalar_one()
            >= settings.apply_limit_per_ip_per_hour
        ):
            raise errors.too_many_applications(_retry_after(db, *from_here))
    if db.execute(select(func.count()).where(*recent)).scalar_one() >= settings.apply_limit_per_hour:
        raise errors.too_many_applications(_retry_after(db, *recent))
