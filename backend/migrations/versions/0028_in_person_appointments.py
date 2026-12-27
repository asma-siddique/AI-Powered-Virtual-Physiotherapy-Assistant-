"""in-person appointments: clinics, their hours, patients' localities, bookings

Revision ID: 0028
Revises: 0027
Create Date: 2026-12-27

- clinic_profiles: whether a physiotherapist meets patients in person, and
  where. Off until they switch it on; the details are kept when it is off.
- clinic_hours: the weekly hours they see patients there, on the clinic's
  own clock. Times on offer are worked out from these and the bookings.
- patient_localities: the city and area a patient searches from. Typed or
  chosen by them, never read from a device.
- appointments: one visit, asked for by a patient and answered by the
  physiotherapist. It keeps its own copy of the clinic's details.

Row-level security: a patient sees the clinics that take visits, their own
locality and their own appointments; a physiotherapist sees their own clinic
and the appointments made with them, and nothing else of a patient who is not
assigned to them. Admins see no appointment: why someone needs a visit is
health information. A patient can only ask and cancel; only the
physiotherapist can accept or reject. No appointment can be deleted.
"""

from collections.abc import Sequence

import sqlalchemy as sa
from alembic import op

# revision identifiers, used by Alembic.
revision: str = "0028"
down_revision: str | Sequence[str] | None = "0027"
branch_labels: str | Sequence[str] | None = None
depends_on: str | Sequence[str] | None = None

ROLE = "physioai_app"

_SYSTEM = "app_role() = 'system'"
_PHYSIO = "app_role() = 'physiotherapist' AND physiotherapist_id = app_user_id()"
_PATIENT = "app_role() = 'patient' AND patient_id = app_user_id()"
_CLINIC_SEEN = f"{_SYSTEM} OR ({_PHYSIO}) OR (app_role() = 'patient' AND offers_in_person)"
# The hours are visible exactly when their clinic is.
_HOURS_SEEN = (
    "EXISTS (SELECT 1 FROM clinic_profiles c WHERE c.physiotherapist_id = clinic_hours.physiotherapist_id)"
)


def upgrade() -> None:
    """Upgrade schema."""
    op.create_table(
        "clinic_profiles",
        sa.Column("physiotherapist_id", sa.Uuid(), nullable=False),
        sa.Column("offers_in_person", sa.Boolean(), server_default=sa.false(), nullable=False),
        sa.Column("specialization", sa.String(length=120), nullable=True),
        sa.Column("clinic_name", sa.String(length=120), nullable=True),
        sa.Column("address", sa.String(length=300), nullable=True),
        sa.Column("city", sa.String(length=60), nullable=True),
        sa.Column("locality", sa.String(length=80), nullable=True),
        sa.Column("phone", sa.String(length=20), nullable=True),
        sa.Column("visit_minutes", sa.Integer(), server_default="30", nullable=False),
        sa.Column("updated_at", sa.DateTime(timezone=True), nullable=False),
        sa.CheckConstraint(
            "NOT offers_in_person OR (clinic_name IS NOT NULL AND address IS NOT NULL "
            "AND city IS NOT NULL AND locality IS NOT NULL)",
            name="ck_clinic_profiles_location",
        ),
        sa.CheckConstraint("visit_minutes BETWEEN 15 AND 120", name="ck_clinic_profiles_visit_minutes"),
        sa.ForeignKeyConstraint(["physiotherapist_id"], ["accounts.id"]),
        sa.PrimaryKeyConstraint("physiotherapist_id"),
    )
    op.create_index(
        "ix_clinic_profiles_city",
        "clinic_profiles",
        ["city"],
        postgresql_where=sa.text("offers_in_person"),
    )
    op.create_table(
        "clinic_hours",
        sa.Column("id", sa.Uuid(), nullable=False),
        sa.Column("physiotherapist_id", sa.Uuid(), nullable=False),
        sa.Column("weekday", sa.SmallInteger(), nullable=False),
        sa.Column("start_minutes", sa.Integer(), nullable=False),
        sa.Column("end_minutes", sa.Integer(), nullable=False),
        sa.CheckConstraint("weekday BETWEEN 0 AND 6", name="ck_clinic_hours_weekday"),
        sa.CheckConstraint(
            "start_minutes >= 0 AND end_minutes <= 1440 AND start_minutes < end_minutes",
            name="ck_clinic_hours_order",
        ),
        sa.ForeignKeyConstraint(["physiotherapist_id"], ["clinic_profiles.physiotherapist_id"]),
        sa.PrimaryKeyConstraint("id"),
    )
    op.create_index(
        "ix_clinic_hours_physiotherapist", "clinic_hours", ["physiotherapist_id", "weekday", "start_minutes"]
    )
    op.create_table(
        "patient_localities",
        sa.Column("patient_id", sa.Uuid(), nullable=False),
        sa.Column("city", sa.String(length=60), nullable=False),
        sa.Column("locality", sa.String(length=80), nullable=True),
        sa.Column("updated_at", sa.DateTime(timezone=True), nullable=False),
        sa.ForeignKeyConstraint(["patient_id"], ["accounts.id"]),
        sa.PrimaryKeyConstraint("patient_id"),
    )
    op.create_table(
        "appointments",
        sa.Column("id", sa.Uuid(), nullable=False),
        sa.Column("patient_id", sa.Uuid(), nullable=False),
        sa.Column("physiotherapist_id", sa.Uuid(), nullable=False),
        sa.Column("starts_at", sa.DateTime(timezone=True), nullable=False),
        sa.Column("ends_at", sa.DateTime(timezone=True), nullable=False),
        sa.Column("status", sa.String(length=10), server_default="pending", nullable=False),
        sa.Column("reason", sa.String(length=500), nullable=True),
        sa.Column("clinic_name", sa.String(length=120), nullable=False),
        sa.Column("address", sa.String(length=300), nullable=False),
        sa.Column("city", sa.String(length=60), nullable=False),
        sa.Column("locality", sa.String(length=80), nullable=False),
        sa.Column("phone", sa.String(length=20), nullable=True),
        sa.Column("created_at", sa.DateTime(timezone=True), nullable=False),
        sa.Column("answered_at", sa.DateTime(timezone=True), nullable=True),
        sa.Column("answer_note", sa.String(length=500), nullable=True),
        sa.Column("cancelled_at", sa.DateTime(timezone=True), nullable=True),
        sa.Column("cancelled_by", sa.String(length=16), nullable=True),
        sa.Column("cancel_note", sa.String(length=500), nullable=True),
        sa.CheckConstraint(
            "status IN ('pending', 'accepted', 'rejected', 'cancelled')", name="ck_appointments_status"
        ),
        sa.CheckConstraint("ends_at > starts_at", name="ck_appointments_order"),
        sa.CheckConstraint(
            "cancelled_by IN ('patient', 'physiotherapist', 'system')", name="ck_appointments_cancelled_by"
        ),
        sa.CheckConstraint(
            "(status = 'cancelled') = (cancelled_at IS NOT NULL AND cancelled_by IS NOT NULL)",
            name="ck_appointments_cancelled",
        ),
        sa.CheckConstraint(
            "status NOT IN ('accepted', 'rejected') OR answered_at IS NOT NULL",
            name="ck_appointments_answered",
        ),
        sa.ForeignKeyConstraint(["patient_id"], ["accounts.id"]),
        sa.ForeignKeyConstraint(["physiotherapist_id"], ["accounts.id"]),
        sa.PrimaryKeyConstraint("id"),
    )
    # The last word on double booking, whatever the API checked before.
    for name, columns in (
        ("uq_appointments_physiotherapist_time", ["physiotherapist_id", "starts_at"]),
        ("uq_appointments_patient_time", ["patient_id", "starts_at"]),
    ):
        op.create_index(
            name,
            "appointments",
            columns,
            unique=True,
            postgresql_where=sa.text("status IN ('pending', 'accepted')"),
        )

    op.execute(f"GRANT SELECT, INSERT, UPDATE ON clinic_profiles, patient_localities, appointments TO {ROLE}")
    # The default privileges of migration 0012 would grant it.
    op.execute(f"REVOKE DELETE, TRUNCATE ON clinic_profiles, patient_localities, appointments FROM {ROLE}")
    # Saving the hours replaces them.
    op.execute(f"GRANT SELECT, INSERT, UPDATE, DELETE ON clinic_hours TO {ROLE}")
    for table in ("clinic_profiles", "clinic_hours", "patient_localities", "appointments"):
        op.execute(f"ALTER TABLE {table} ENABLE ROW LEVEL SECURITY")

    own_clinic = f"{_SYSTEM} OR ({_PHYSIO})"
    op.execute(f"CREATE POLICY clinic_profiles_read ON clinic_profiles FOR SELECT USING ({_CLINIC_SEEN})")
    op.execute(f"CREATE POLICY clinic_profiles_insert ON clinic_profiles FOR INSERT WITH CHECK ({own_clinic})")
    op.execute(
        "CREATE POLICY clinic_profiles_update ON clinic_profiles FOR UPDATE "
        f"USING ({own_clinic}) WITH CHECK ({own_clinic})"
    )
    op.execute(f"CREATE POLICY clinic_hours_read ON clinic_hours FOR SELECT USING ({_HOURS_SEEN})")
    op.execute(f"CREATE POLICY clinic_hours_insert ON clinic_hours FOR INSERT WITH CHECK ({own_clinic})")
    op.execute(
        "CREATE POLICY clinic_hours_update ON clinic_hours FOR UPDATE "
        f"USING ({own_clinic}) WITH CHECK ({own_clinic})"
    )
    op.execute(f"CREATE POLICY clinic_hours_delete ON clinic_hours FOR DELETE USING ({own_clinic})")
    own_locality = f"{_SYSTEM} OR ({_PATIENT})"
    op.execute(
        "CREATE POLICY patient_localities_own ON patient_localities "
        f"USING ({own_locality}) WITH CHECK ({own_locality})"
    )
    both_sides = f"{_SYSTEM} OR ({_PATIENT}) OR ({_PHYSIO})"
    op.execute(f"CREATE POLICY appointments_read ON appointments FOR SELECT USING ({both_sides})")
    op.execute(
        "CREATE POLICY appointments_insert ON appointments FOR INSERT "
        f"WITH CHECK ({_SYSTEM} OR ({_PATIENT} AND status = 'pending'))"
    )
    # USING says whose rows; WITH CHECK says what each side may turn them into.
    op.execute(
        "CREATE POLICY appointments_update ON appointments FOR UPDATE "
        f"USING ({both_sides}) WITH CHECK ({_SYSTEM} OR ({_PATIENT} AND status = 'cancelled') "
        f"OR ({_PHYSIO} AND status IN ('accepted', 'rejected', 'cancelled')))"
    )


def downgrade() -> None:
    """Downgrade schema."""
    op.drop_table("appointments")
    op.drop_table("patient_localities")
    op.drop_table("clinic_hours")
    op.drop_table("clinic_profiles")
