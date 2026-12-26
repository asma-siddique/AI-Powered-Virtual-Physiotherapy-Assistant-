"""session pauses: a session paused because the patient was out of view

Revision ID: 0027
Revises: 0026
Create Date: 2026-12-02

Until now a session could pause only on a RED repetition, and that pause is
kept on the repetition itself (session_repetitions.acknowledged_at). A patient
who stays out of the camera's view for too long now pauses the session too,
and the physiotherapist must be able to see that in the session's review.

- session_pauses: one row per pause that is not a RED one, with its reason,
  when it started and ended, and how it ended. Protected like the session it
  belongs to: a row is visible exactly when its session is.
"""

from collections.abc import Sequence

import sqlalchemy as sa
from alembic import op

# revision identifiers, used by Alembic.
revision: str = "0027"
down_revision: str | Sequence[str] | None = "0026"
branch_labels: str | Sequence[str] | None = None
depends_on: str | Sequence[str] | None = None

ROLE = "physioai_app"
# The same rule as session_repetitions (migration 0012).
_OWN_SESSION = "EXISTS (SELECT 1 FROM exercise_sessions s WHERE s.id = session_id)"


def upgrade() -> None:
    """Upgrade schema."""
    op.create_table(
        "session_pauses",
        sa.Column("id", sa.Uuid(), nullable=False),
        sa.Column("session_id", sa.Uuid(), nullable=False),
        sa.Column("reason", sa.String(length=16), nullable=False),
        sa.Column("started_at", sa.DateTime(timezone=True), nullable=False),
        sa.Column("out_of_view_ms", sa.Integer(), nullable=True),
        sa.Column("ended_at", sa.DateTime(timezone=True), nullable=True),
        sa.Column("outcome", sa.String(length=16), nullable=True),
        sa.CheckConstraint("reason IN ('out_of_view')", name="ck_session_pauses_reason"),
        sa.CheckConstraint("outcome IN ('resumed', 'session_ended')", name="ck_session_pauses_outcome"),
        sa.CheckConstraint("(ended_at IS NULL) = (outcome IS NULL)", name="ck_session_pauses_ended"),
        sa.CheckConstraint("ended_at IS NULL OR ended_at >= started_at", name="ck_session_pauses_order"),
        sa.ForeignKeyConstraint(["session_id"], ["exercise_sessions.id"]),
        sa.PrimaryKeyConstraint("id"),
    )
    op.create_index(
        "uq_session_pauses_open",
        "session_pauses",
        ["session_id"],
        unique=True,
        postgresql_where=sa.text("ended_at IS NULL"),
    )
    op.create_index("ix_session_pauses_session", "session_pauses", ["session_id", "started_at"])
    op.execute(f"GRANT SELECT, INSERT, UPDATE, DELETE ON session_pauses TO {ROLE}")
    op.execute("ALTER TABLE session_pauses ENABLE ROW LEVEL SECURITY")
    op.execute(
        "CREATE POLICY session_pauses_isolation ON session_pauses "
        f"USING ({_OWN_SESSION}) WITH CHECK ({_OWN_SESSION})"
    )


def downgrade() -> None:
    """Downgrade schema."""
    op.drop_table("session_pauses")
