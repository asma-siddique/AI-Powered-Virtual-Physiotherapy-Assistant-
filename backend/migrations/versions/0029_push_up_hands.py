"""push-up hands a little wider than the shoulders

Revision ID: 0029
Revises: 0028
Create Date: 2027-01-01

The exercise guide shows the hands a little wider than the shoulders; the
instructions on the exercise plan said under them. Both now say the same.

Only the instructions as shipped (0003, 0015) are changed: wording somebody
has edited since stays as it is.

"""
from typing import Sequence, Union

from alembic import op
import sqlalchemy as sa


# revision identifiers, used by Alembic.
revision: str = "0029"
down_revision: Union[str, Sequence[str], None] = "0028"
branch_labels: Union[str, Sequence[str], None] = None
depends_on: Union[str, Sequence[str], None] = None

WORDS = (
    "Set up side-on to the camera. Start in a plank with your hands {hands} and your body in a "
    "straight line. Bend your elbows to lower your chest, then push back up. Keep "
    "your hips level throughout."
)
BEFORE = WORDS.format(hands="under your shoulders")
AFTER = WORDS.format(hands="a little wider than your shoulders")

templates = sa.table(
    "exercise_templates",
    sa.column("slug", sa.String),
    sa.column("instructions", sa.Text),
    sa.column("version", sa.Integer),
)


def upgrade() -> None:
    """Upgrade schema."""
    # A new version, so sessions already recorded keep saying which one they used.
    op.execute(
        templates.update()
        .where(templates.c.slug == "push-ups", templates.c.instructions == BEFORE)
        .values(instructions=AFTER, version=templates.c.version + 1)
    )


def downgrade() -> None:
    """Downgrade schema."""
    op.execute(
        templates.update()
        .where(templates.c.slug == "push-ups", templates.c.instructions == AFTER)
        .values(instructions=BEFORE)
    )
