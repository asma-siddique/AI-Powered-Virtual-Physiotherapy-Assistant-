"""sessions count the repetitions not judged because tracking was too slow

Revision ID: 0021
Revises: 0020
Create Date: 2026-12-01

SCRUM-345: below 10 frames a second the app stops counting and the API
refuses to judge a repetition (app/pose.py, MIN_FRAME_RATE). The session
keeps how many repetitions that happened to, so its score is never read as
covering the whole session.
"""

from typing import Sequence, Union

from alembic import op
import sqlalchemy as sa


# revision identifiers, used by Alembic.
revision: str = "0021"
down_revision: Union[str, Sequence[str], None] = "0020"
branch_labels: Union[str, Sequence[str], None] = None
depends_on: Union[str, Sequence[str], None] = None


def upgrade() -> None:
    """Upgrade schema."""
    op.add_column(
        "exercise_sessions",
        sa.Column("slow_tracking_repetitions", sa.Integer(), server_default="0", nullable=False),
    )


def downgrade() -> None:
    """Downgrade schema."""
    op.drop_column("exercise_sessions", "slow_tracking_repetitions")
