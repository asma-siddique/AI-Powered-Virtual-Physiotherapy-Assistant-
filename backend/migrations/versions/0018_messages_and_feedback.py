"""chat between a patient and their physiotherapist; patient feedback

Revision ID: 0018
Revises: 0017
Create Date: 2026-11-29

- messages: a conversation per (patient, physiotherapist). Row-level
  security: the patient, and the physiotherapist of that conversation while
  the patient is assigned to them. Admins see none of it.
- feedback: what a patient wants to say about the app, their exercises or a
  session. Row-level security: the patient who wrote it, the physiotherapist
  they had then (while still assigned) and admins. Only patients add it, only
  staff answer it, and nobody can delete it.
"""

from typing import Sequence, Union

from alembic import op
import sqlalchemy as sa


# revision identifiers, used by Alembic.
revision: str = "0018"
down_revision: Union[str, Sequence[str], None] = "0017"
branch_labels: Union[str, Sequence[str], None] = None
depends_on: Union[str, Sequence[str], None] = None

ROLE = "physioai_app"

# The patient, or the physiotherapist of this very conversation while the
# patient is assigned to them (app_can_see_patient checks the assignment).
_IN_CONVERSATION = (
    "app_can_see_patient(patient_id) "
    "AND (app_role() <> 'physiotherapist' OR physiotherapist_id = app_user_id())"
)
# Staff who may read and answer a piece of feedback.
_FEEDBACK_STAFF = (
    "app_role() IN ('admin', 'system') "
    "OR (app_role() = 'physiotherapist' AND physiotherapist_id = app_user_id() "
    "AND app_can_see_patient(patient_id))"
)
_FEEDBACK_AUTHOR = "app_role() = 'patient' AND patient_id = app_user_id()"


def upgrade() -> None:
    """Upgrade schema."""
    op.create_table(
        "messages",
        sa.Column("id", sa.Uuid(), nullable=False),
        sa.Column("patient_id", sa.Uuid(), nullable=False),
        sa.Column("physiotherapist_id", sa.Uuid(), nullable=False),
        sa.Column("sender_id", sa.Uuid(), nullable=False),
        sa.Column("body", sa.Text(), nullable=False),
        sa.Column("created_at", sa.DateTime(timezone=True), nullable=False),
        sa.Column("read_at", sa.DateTime(timezone=True), nullable=True),
        sa.CheckConstraint("char_length(body) BETWEEN 1 AND 2000", name="ck_messages_body_length"),
        sa.ForeignKeyConstraint(["patient_id"], ["accounts.id"]),
        sa.ForeignKeyConstraint(["physiotherapist_id"], ["accounts.id"]),
        sa.ForeignKeyConstraint(["sender_id"], ["accounts.id"]),
        sa.PrimaryKeyConstraint("id"),
    )
    op.create_index("ix_messages_conversation", "messages", ["patient_id", "physiotherapist_id", "created_at"])
    # No DELETE: a conversation is part of the record. (The default
    # privileges of migration 0012 would grant it.)
    op.execute(f"GRANT SELECT, INSERT, UPDATE ON messages TO {ROLE}")
    op.execute(f"REVOKE DELETE, TRUNCATE ON messages FROM {ROLE}")
    op.execute("ALTER TABLE messages ENABLE ROW LEVEL SECURITY")
    op.execute(
        f"CREATE POLICY messages_isolation ON messages USING ({_IN_CONVERSATION}) "
        f"WITH CHECK ({_IN_CONVERSATION})"
    )

    op.create_table(
        "feedback",
        sa.Column("id", sa.Uuid(), nullable=False),
        sa.Column("patient_id", sa.Uuid(), nullable=False),
        sa.Column("physiotherapist_id", sa.Uuid(), nullable=True),
        sa.Column("category", sa.String(length=20), nullable=False),
        sa.Column("rating", sa.SmallInteger(), nullable=True),
        sa.Column("message", sa.Text(), nullable=False),
        sa.Column("session_id", sa.Uuid(), nullable=True),
        sa.Column("created_at", sa.DateTime(timezone=True), nullable=False),
        sa.Column("status", sa.String(length=20), server_default="open", nullable=False),
        sa.Column("response", sa.Text(), nullable=True),
        sa.Column("responded_by", sa.Uuid(), nullable=True),
        sa.Column("responded_at", sa.DateTime(timezone=True), nullable=True),
        sa.CheckConstraint("category IN ('app', 'exercises', 'session', 'other')", name="ck_feedback_category"),
        sa.CheckConstraint("status IN ('open', 'resolved')", name="ck_feedback_status"),
        sa.CheckConstraint("rating IS NULL OR rating BETWEEN 1 AND 5", name="ck_feedback_rating"),
        sa.CheckConstraint("char_length(message) BETWEEN 1 AND 2000", name="ck_feedback_message_length"),
        sa.ForeignKeyConstraint(["patient_id"], ["accounts.id"]),
        sa.ForeignKeyConstraint(["physiotherapist_id"], ["accounts.id"]),
        sa.ForeignKeyConstraint(["session_id"], ["exercise_sessions.id"]),
        sa.ForeignKeyConstraint(["responded_by"], ["accounts.id"]),
        sa.PrimaryKeyConstraint("id"),
    )
    op.create_index("ix_feedback_patient", "feedback", ["patient_id", "created_at"])
    op.create_index("ix_feedback_physiotherapist", "feedback", ["physiotherapist_id", "status"])
    # No DELETE: feedback is kept for good.
    op.execute(f"GRANT SELECT, INSERT, UPDATE ON feedback TO {ROLE}")
    op.execute(f"REVOKE DELETE, TRUNCATE ON feedback FROM {ROLE}")
    op.execute("ALTER TABLE feedback ENABLE ROW LEVEL SECURITY")
    op.execute(
        f"CREATE POLICY feedback_read ON feedback FOR SELECT USING (({_FEEDBACK_AUTHOR}) OR {_FEEDBACK_STAFF})"
    )
    op.execute(
        "CREATE POLICY feedback_insert ON feedback FOR INSERT "
        f"WITH CHECK (({_FEEDBACK_AUTHOR}) OR app_role() = 'system')"
    )
    op.execute(
        f"CREATE POLICY feedback_update ON feedback FOR UPDATE USING ({_FEEDBACK_STAFF}) "
        f"WITH CHECK ({_FEEDBACK_STAFF})"
    )


def downgrade() -> None:
    """Downgrade schema."""
    op.drop_index("ix_feedback_physiotherapist", table_name="feedback")
    op.drop_index("ix_feedback_patient", table_name="feedback")
    op.drop_table("feedback")
    op.drop_index("ix_messages_conversation", table_name="messages")
    op.drop_table("messages")
