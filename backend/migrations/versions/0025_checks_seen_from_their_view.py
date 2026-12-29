"""checks are only kept where the camera can see what they claim to measure

Revision ID: 0025
Revises: 0024
Create Date: 2026-12-01

The app films each exercise from one side (migration 0015), and some checks
only measure what they claim from the other one (app.pose_features
.CHECK_VIEW, the same table as ml/rehab/thresholds.py). Measured on the
labelled repetitions of the 8 non-test subjects of REHAB24-6 from both
cameras (separation of incorrect from correct, AUC, bootstrap 95% interval):

- Leg Lunge, filmed from the side: knee alignment (knee valgus) is a sideways
  movement of the knee. From the side the same formula reads knee bend
  (about 95 degrees on correct repetitions) and points the wrong way, AUC
  0.32 (0.19 to 0.45); from the front it tells mistakes apart, AUC 0.70
  (0.58 to 0.81).
- Squats, filmed from the front: depth is the knee's bend, foreshortened from
  the front, where correct repetitions read 36 degrees short of the target
  (1 degree from the side). It points the wrong way from both sides (AUC 0.35
  from the front, 0.24 from the side): in REHAB24-6 the incorrect squats are
  not the shallow ones, so the data cannot validate a depth threshold anyway.
- Squats, filmed from the front: back posture is a forward lean of the trunk,
  which cannot be seen from the front.

These three were review-only already (migration 0022): no feedback, no
pause. They are now removed from those exercises, so a physiotherapist is
not shown numbers that measure something else, and the admin screen refuses
a check that cannot be seen from the exercise's camera view (US 7.1). Each
changed exercise gets a new version; sessions already recorded keep the
checks they were judged against.

Filming the lunge from the front, where its mistakes do show, would change
how its repetitions are counted, and is left to the team.
"""

from collections.abc import Sequence

import sqlalchemy as sa
from alembic import op

# revision identifiers, used by Alembic.
revision: str = "0025"
down_revision: str | Sequence[str] | None = "0024"
branch_labels: str | Sequence[str] | None = None
depends_on: str | Sequence[str] | None = None

# The same as app.pose_features.CHECK_VIEW when this was written.
CHECK_VIEW = {"knee_valgus": "front", "knee_forward": "side", "hip_sag": "side", "depth": "side"}

# What is removed from the shipped exercises, as migration 0022 left it, so a
# downgrade can put it back.
REMOVED = {
    "leg-lunge": [
        {
            "key": "knee_valgus",
            "label": "Knee alignment",
            "measure": "Inward deviation of the front knee from the hip-ankle line",
            "unit": "degrees",
            "info": 101.0,
            "amber": 112.0,
            "red": None,
            "corrective_message": "Keep your front knee in line with your toes.",
            "validated": False,
            "validation_note": None,
        }
    ],
    "squats": [
        {
            "key": "trunk_lean",
            "label": "Back posture",
            "measure": "Forward lean of the trunk beyond the expected range",
            "unit": "degrees",
            "info": 5.0,
            "amber": 8.5,
            "red": None,
            "corrective_message": "Lift your chest and keep your back straight.",
            "validated": False,
            "validation_note": None,
        },
        {
            "key": "depth",
            "label": "Depth",
            "measure": "Knee angle short of the target depth",
            "unit": "degrees",
            "info": 56.5,
            "amber": 70.5,
            "red": None,
            "corrective_message": "Lower a little further if it is comfortable.",
            "validated": False,
            "validation_note": None,
        },
    ],
}

_templates = sa.table(
    "exercise_templates",
    sa.column("id", sa.Uuid),
    sa.column("slug", sa.String),
    sa.column("camera_view", sa.String),
    sa.column("checks", sa.JSON),
    sa.column("version", sa.Integer),
)


def seen(check: dict, view: str) -> bool:
    """Whether the check measures what it claims from this camera view."""
    if CHECK_VIEW.get(check["key"], view) != view:
        return False
    # The trunk's lean is forward from the side and sideways from the front:
    # a check that names the other one cannot be seen.
    measure = str(check.get("measure", "")).lower()
    if check["key"] == "trunk_lean":
        if view == "front" and "forward" in measure:
            return False
        if view == "side" and "sideways" in measure:
            return False
    return True


def upgrade() -> None:
    """Upgrade schema."""
    connection = op.get_bind()
    for template_id, view, checks in connection.execute(
        sa.select(_templates.c.id, _templates.c.camera_view, _templates.c.checks)
    ).all():
        kept = [c for c in checks if seen(c, view)]
        # An exercise always keeps at least one check (US 7.1).
        if len(kept) == len(checks) or not kept:
            continue
        connection.execute(
            _templates.update()
            .where(_templates.c.id == template_id)
            .values(checks=kept, version=_templates.c.version + 1)
        )


def downgrade() -> None:
    """Downgrade schema."""
    connection = op.get_bind()
    for template_id, slug, checks in connection.execute(
        sa.select(_templates.c.id, _templates.c.slug, _templates.c.checks)
    ).all():
        missing = [c for c in REMOVED.get(slug, []) if c["key"] not in {k["key"] for k in checks}]
        if missing:
            connection.execute(
                _templates.update()
                .where(_templates.c.id == template_id)
                .values(checks=checks + missing, version=_templates.c.version + 1)
            )
