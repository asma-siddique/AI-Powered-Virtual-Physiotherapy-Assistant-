"""physiotherapists' labels and feedback times: validating the app on its own patients

Revision ID: 0026
Revises: 0025
Create Date: 2026-12-01

REHAB24-6 can say whether a repetition was correct, but not how serious a
mistake was (US 3.4 asks for agreement with expert-labelled tiers), not
whether a reference made in one session judges the next one well (in the
dataset both come from the same recording), and not how fast feedback appears
on a real device (US 3.4: within 300 ms). Only the app's own sessions can.

- repetition_labels: a physiotherapist's judgment of a repetition they
  watched: correct or not, the tier they would give it, and which checks went
  wrong. Protected like the repetition it is about.
- exercise_sessions.feedback_ms: how long each repetition's feedback took to
  appear on the patient's screen after the movement ended, as the app
  measured it.

An admin exports both, without names, for ml/rehab/app_validation.py.
"""

from collections.abc import Sequence

import sqlalchemy as sa
from alembic import op

# revision identifiers, used by Alembic.
revision: str = "0026"
down_revision: str | Sequence[str] | None = "0025"
branch_labels: str | Sequence[str] | None = None
depends_on: str | Sequence[str] | None = None

ROLE = "physioai_app"
_SEES_PATIENT = "app_can_see_patient(patient_id)"


def upgrade() -> None:
    """Upgrade schema."""
    op.create_table(
        "repetition_labels",
        sa.Column("id", sa.Uuid(), nullable=False),
        sa.Column("repetition_id", sa.Uuid(), nullable=False),
        sa.Column("patient_id", sa.Uuid(), nullable=False),
        sa.Column("correct", sa.Boolean(), nullable=False),
        sa.Column("tier", sa.String(length=8), nullable=True),
        sa.Column("wrong_checks", sa.JSON(), nullable=False),
        sa.Column("note", sa.String(length=300), nullable=True),
        sa.Column("labelled_by", sa.Uuid(), nullable=False),
        sa.Column("created_at", sa.DateTime(timezone=True), nullable=False),
        sa.Column("updated_at", sa.DateTime(timezone=True), nullable=False),
        sa.CheckConstraint(
            "tier IS NULL OR tier IN ('ok', 'info', 'amber', 'red')", name="ck_repetition_labels_tier"
        ),
        sa.ForeignKeyConstraint(["repetition_id"], ["session_repetitions.id"]),
        sa.ForeignKeyConstraint(["patient_id"], ["accounts.id"]),
        sa.ForeignKeyConstraint(["labelled_by"], ["accounts.id"]),
        sa.PrimaryKeyConstraint("id"),
        sa.UniqueConstraint("repetition_id", name="uq_repetition_labels_repetition"),
    )
    op.execute(f"GRANT SELECT, INSERT, UPDATE, DELETE ON repetition_labels TO {ROLE}")
    op.execute("ALTER TABLE repetition_labels ENABLE ROW LEVEL SECURITY")
    op.execute(
        "CREATE POLICY repetition_labels_isolation ON repetition_labels "
        f"USING ({_SEES_PATIENT}) WITH CHECK ({_SEES_PATIENT})"
    )
    op.add_column("exercise_sessions", sa.Column("feedback_ms", sa.JSON(), nullable=True))


def downgrade() -> None:
    """Downgrade schema."""
    op.drop_column("exercise_sessions", "feedback_ms")
    op.drop_table("repetition_labels")
