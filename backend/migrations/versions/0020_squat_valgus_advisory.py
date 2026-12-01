"""squat knee valgus warns but never pauses a session

Revision ID: 0020
Revises: 0019
Create Date: 2026-12-01

Squats are filmed from the front, where the knees bend towards the camera.
The camera setup study (docs/camera-setup-study.md, SCRUM-309) found that a
patient turned only 10 degrees from the camera reads as 11 degrees of knee
valgus that is not there, and 20 degrees as 27, and that the camera check
cannot see a turn that small. With RED at 10 degrees (migration 0017), a
correct squat could pause the session.

The team's decision (1 Dec 2026): squat knee valgus is advisory only. Its
INFO and AMBER levels stay, so the patient is still told to keep their knees
in line with their toes; it no longer has a RED level, so it never pauses a
session. To be confirmed by the physiotherapist with the threshold review.

Only changed when the check is still exactly as migration 0017 left it, so an
admin's own edit is kept. The exercise gets a new version, so sessions
already recorded keep the thresholds they were judged against.
"""

from typing import Sequence, Union

from alembic import op
import sqlalchemy as sa


# revision identifiers, used by Alembic.
revision: str = "0020"
down_revision: Union[str, Sequence[str], None] = "0019"
branch_labels: Union[str, Sequence[str], None] = None
depends_on: Union[str, Sequence[str], None] = None

SLUG, KEY = "squats", "knee_valgus"
# [INFO, AMBER, RED] as migration 0017 learned them, and without RED.
LEARNED = [3.0, 5.0, 10.0]
ADVISORY = [3.0, 5.0, None]

_templates = sa.table(
    "exercise_templates",
    sa.column("slug", sa.String),
    sa.column("checks", sa.JSON),
    sa.column("version", sa.Integer),
)


def _move(source: list, target: list) -> None:
    connection = op.get_bind()
    row = connection.execute(sa.select(_templates.c.checks).where(_templates.c.slug == SLUG)).first()
    if row is None:
        return
    checks = row[0]
    check = next((c for c in checks if c["key"] == KEY), None)
    if check is None or [check["info"], check["amber"], check.get("red")] != source:
        return
    moved = [
        {**c, "info": target[0], "amber": target[1], "red": target[2]} if c["key"] == KEY else c
        for c in checks
    ]
    connection.execute(
        _templates.update()
        .where(_templates.c.slug == SLUG)
        .values(checks=moved, version=_templates.c.version + 1)
    )


def upgrade() -> None:
    """Upgrade schema."""
    _move(LEARNED, ADVISORY)


def downgrade() -> None:
    """Downgrade schema."""
    _move(ADVISORY, LEARNED)
