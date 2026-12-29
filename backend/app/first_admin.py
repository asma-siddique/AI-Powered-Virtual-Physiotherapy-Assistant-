"""Creates the first admin of a hosted database: `python -m app.first_admin`.

A new database has nobody in it, and only an admin can let others in. The
hosted API runs this each time it starts (render.yaml): with an admin already
there, or FIRST_ADMIN_EMAIL and FIRST_ADMIN_PASSWORD not set, it does nothing.
An existing account is never changed, so the password cannot be reset here."""

import uuid

from sqlalchemy import select
from sqlalchemy.orm import Session

from app import audit, clock, rls
from app.config import get_settings
from app.db import get_engine
from app.identifiers import normalize_identifier
from app.models import Account, Role
from app.security import hash_password, password_problem


def main() -> None:
    settings = get_settings()
    if not settings.first_admin_email or not settings.first_admin_password:
        print("First admin: FIRST_ADMIN_EMAIL and FIRST_ADMIN_PASSWORD are not set, nothing to do.")
        return
    with rls.as_system(Session(get_engine())) as db:
        if db.execute(select(Account.id).where(Account.role == Role.admin).limit(1)).first():
            print("First admin: there is an admin already, nothing to do.")
            return
        problem = password_problem(settings.first_admin_password)
        if problem:
            raise SystemExit(f"FIRST_ADMIN_PASSWORD: {problem}")
        identifier = normalize_identifier(settings.first_admin_email)
        if identifier is None or identifier[0] != "email":
            raise SystemExit("FIRST_ADMIN_EMAIL must be an email address.")
        email = identifier[1]
        if db.execute(select(Account.id).where(Account.email == email)).first():
            raise SystemExit("FIRST_ADMIN_EMAIL already belongs to somebody who is not an admin.")
        account = Account(
            id=uuid.uuid4(),
            full_name=settings.first_admin_name,
            email=email,
            password_hash=hash_password(settings.first_admin_password),
            role=Role.admin,
            created_at=clock.utcnow(),
        )
        db.add(account)
        db.flush()
        audit.record(
            db,
            "account.first_admin",
            target_type="account",
            target_id=account.id,
            detail={"role": Role.admin.value},
        )
        db.commit()
    print("First admin: created.")


if __name__ == "__main__":
    main()
