"""the classifier's verdict is kept beside the patient's reference

Revision ID: 0023
Revises: 0022
Create Date: 2026-12-01

The safety tiers, the classifier and the patient's reference are three
separate outputs. Until now a session judged against the patient's reference
did not run the classifier at all. From now on every session records the
production classifier it started with, and every repetition what that
classifier made of it, whatever scores the session. Earlier sessions are left
as they were: what was not measured then is not filled in.
"""

from typing import Sequence, Union

from alembic import op
import sqlalchemy as sa


# revision identifiers, used by Alembic.
revision: str = "0023"
down_revision: Union[str, Sequence[str], None] = "0022"
branch_labels: Union[str, Sequence[str], None] = None
depends_on: Union[str, Sequence[str], None] = None


def upgrade() -> None:
    """Upgrade schema."""
    op.add_column("exercise_sessions", sa.Column("classifier_version", sa.String(length=80), nullable=True))
    op.create_foreign_key(
        "fk_exercise_sessions_classifier_version",
        "exercise_sessions",
        "scoring_models",
        ["classifier_version"],
        ["version"],
    )
    op.add_column("session_repetitions", sa.Column("classifier_probability", sa.Float(), nullable=True))


def downgrade() -> None:
    """Downgrade schema."""
    op.drop_column("session_repetitions", "classifier_probability")
    op.drop_constraint("fk_exercise_sessions_classifier_version", "exercise_sessions", type_="foreignkey")
    op.drop_column("exercise_sessions", "classifier_version")
