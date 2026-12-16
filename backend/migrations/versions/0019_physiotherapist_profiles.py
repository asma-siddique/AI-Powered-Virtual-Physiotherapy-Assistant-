"""physiotherapist profiles: registration and an admin's verification

Revision ID: 0019
Revises: 0018
Create Date: 2026-11-30

A physiotherapist applies with their registration number and the council that
issued it (in Pakistan, the Allied Health Professionals Council). An admin
checks it by hand on the council's own website and marks it verified or
rejected; the app never checks a registration by itself.

Every physiotherapist account that exists already is marked verified as an
"existing_account", so nobody who works with patients today is locked out.

Row-level security: a physiotherapist sees their own profile only; admins and
the system see all of them. Only admins and the system write it, so nobody can
verify themselves. Nothing is deleted: a decision stays on record.
"""

from typing import Sequence, Union

from alembic import op
import sqlalchemy as sa


# revision identifiers, used by Alembic.
revision: str = "0019"
down_revision: Union[str, Sequence[str], None] = "0018"
branch_labels: Union[str, Sequence[str], None] = None
depends_on: Union[str, Sequence[str], None] = None

ROLE = "physioai_app"

_OWN = "app_role() = 'physiotherapist' AND account_id = app_user_id()"
_STAFF = "app_role() IN ('admin', 'system')"


def upgrade() -> None:
    """Upgrade schema."""
    op.create_table(
        "physiotherapist_profiles",
        sa.Column("account_id", sa.Uuid(), nullable=False),
        sa.Column("licence_number", sa.String(length=40), nullable=True),
        sa.Column("council", sa.String(length=120), nullable=True),
        sa.Column("status", sa.String(length=10), server_default="pending", nullable=False),
        sa.Column("submitted_at", sa.DateTime(timezone=True), nullable=False),
        sa.Column("review_method", sa.String(length=20), nullable=True),
        sa.Column("reviewed_by", sa.Uuid(), nullable=True),
        sa.Column("reviewed_at", sa.DateTime(timezone=True), nullable=True),
        sa.Column("review_note", sa.Text(), nullable=True),
        sa.CheckConstraint(
            "status IN ('pending', 'verified', 'rejected')", name="ck_physiotherapist_profiles_status"
        ),
        sa.CheckConstraint(
            "review_method IN ('existing_account', 'seeded', 'manual')", name="ck_physiotherapist_profiles_review_method"
        ),
        sa.CheckConstraint(
            "(status = 'pending') = (reviewed_at IS NULL AND review_method IS NULL)",
            name="ck_physiotherapist_profiles_review_recorded",
        ),
        sa.CheckConstraint(
            "(licence_number IS NOT NULL AND council IS NOT NULL) "
            "OR COALESCE(review_method, '') IN ('existing_account', 'seeded')",
            name="ck_physiotherapist_profiles_registration",
        ),
        sa.CheckConstraint(
            "review_note IS NULL OR char_length(review_note) BETWEEN 1 AND 500",
            name="ck_physiotherapist_profiles_review_note_length",
        ),
        sa.ForeignKeyConstraint(["account_id"], ["accounts.id"]),
        sa.ForeignKeyConstraint(["reviewed_by"], ["accounts.id"]),
        sa.PrimaryKeyConstraint("account_id"),
    )
    op.create_index(
        "uq_physiotherapist_profiles_registration",
        "physiotherapist_profiles",
        ["council", "licence_number"],
        unique=True,
        # A rejected claim does not count, so a false one cannot keep the real holder out.
        postgresql_where=sa.text("licence_number IS NOT NULL AND status <> 'rejected'"),
    )
    op.create_index(
        "ix_physiotherapist_profiles_status", "physiotherapist_profiles", ["status", "submitted_at"]
    )

    # Everyone who is a physiotherapist today stays able to work.
    op.execute(
        "INSERT INTO physiotherapist_profiles (account_id, status, submitted_at, review_method, reviewed_at) "
        "SELECT id, 'verified', created_at, 'existing_account', now() FROM accounts "
        "WHERE role = 'physiotherapist'"
    )

    # No DELETE: a decision stays on record. (The default privileges of
    # migration 0012 would grant it.)
    op.execute(f"GRANT SELECT, INSERT, UPDATE ON physiotherapist_profiles TO {ROLE}")
    op.execute(f"REVOKE DELETE, TRUNCATE ON physiotherapist_profiles FROM {ROLE}")
    op.execute("ALTER TABLE physiotherapist_profiles ENABLE ROW LEVEL SECURITY")
    op.execute(
        "CREATE POLICY physiotherapist_profiles_read ON physiotherapist_profiles FOR SELECT "
        f"USING (({_OWN}) OR {_STAFF})"
    )
    op.execute(
        f"CREATE POLICY physiotherapist_profiles_insert ON physiotherapist_profiles FOR INSERT WITH CHECK ({_STAFF})"
    )
    op.execute(
        "CREATE POLICY physiotherapist_profiles_update ON physiotherapist_profiles FOR UPDATE "
        f"USING ({_STAFF}) WITH CHECK ({_STAFF})"
    )


def downgrade() -> None:
    """Downgrade schema."""
    op.drop_index("ix_physiotherapist_profiles_status", table_name="physiotherapist_profiles")
    op.drop_index("uq_physiotherapist_profiles_registration", table_name="physiotherapist_profiles")
    op.drop_table("physiotherapist_profiles")
