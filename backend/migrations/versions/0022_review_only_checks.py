"""review-only checks: only a validated check speaks to the patient

Revision ID: 0022
Revises: 0021
Create Date: 2026-12-01

REHAB24-6 shows a measurable difference between correct and incorrect
repetitions (bootstrap 95% interval of the separation above chance, filmed
from the side the app uses) for 4 of the 12 shipped checks only
(ml/evaluations/thresholds-app-view.json). Their learned thresholds
(migration 0017) are validated by that evidence. For the other 8 the data
cannot tell a correct repetition from a wrong one, so any threshold for them
is unproven: they become review-only. They are still measured and stored,
and what they would have said is kept for the physiotherapist, but they give
the patient no feedback and never pause a session until a physiotherapist
has reviewed them and an admin marks them validated (US 7.1).

A shipped check is only marked validated when its thresholds are still
exactly the learned ones (or, for squat knee valgus, the team's advisory
version of them, migration 0020): an admin's own numbers are not what the
evidence is about. Every other check, in every exercise, starts review-only. Each changed
exercise gets a new version, so sessions already recorded keep the checks
they were judged against (they were all judged as validated then).

Repetitions also keep what their review-only checks would have said.
"""

from typing import Sequence, Union

from alembic import op
import sqlalchemy as sa


# revision identifiers, used by Alembic.
revision: str = "0022"
down_revision: Union[str, Sequence[str], None] = "0021"
branch_labels: Union[str, Sequence[str], None] = None
depends_on: Union[str, Sequence[str], None] = None

# At most 200 characters, like every validation note (app.exercise_schemas).
_EVIDENCE = (
    "REHAB24-6, app's camera view, 8 non-test subjects: separates incorrect from correct, "
    "AUC {auc} (95% CI {low}-{high}). Learned thresholds (migration 0017)."
)

# slug -> check key -> (learned [INFO, AMBER, RED], AUC, interval)
VALIDATED = {
    "leg-abduction": {
        "trunk_lean": ([17.0, 19.0, 21.0], 0.787, (0.686, 0.872)),
        "knee_bend": ([11.0, 13.5, None], 0.805, (0.708, 0.89)),
    },
    "push-ups": {
        "hip_sag": ([25.0, 31.0, 33.0], 0.822, (0.732, 0.905)),
    },
    "squats": {
        "knee_valgus": ([3.0, 5.0, 10.0], 0.714, (0.584, 0.836)),
    },
}
# The team's own decision (migration 0020, 1 Dec 2026): squat knee valgus is
# advisory, its RED removed because a squat turned slightly from the camera
# reads as valgus that is not there. The same evidence validates what is left
# of it: it warns, and never pauses.
ALSO_VALIDATED = {("squats", "knee_valgus"): [3.0, 5.0, None]}

_templates = sa.table(
    "exercise_templates",
    sa.column("id", sa.Uuid),
    sa.column("slug", sa.String),
    sa.column("checks", sa.JSON),
    sa.column("version", sa.Integer),
)


def _marked(slug: str, check: dict) -> dict:
    found = VALIDATED.get(slug, {}).get(check["key"])
    levels = [check["info"], check["amber"], check.get("red")]
    if found is not None and levels in (found[0], ALSO_VALIDATED.get((slug, check["key"]))):
        auc, (low, high) = found[1], found[2]
        note = _EVIDENCE.format(auc=auc, low=low, high=high)
        if levels != found[0]:
            note += " Advisory only, no RED (migration 0020)."
        return {**check, "validated": True, "validation_note": note}
    return {**check, "validated": False, "validation_note": None}


def upgrade() -> None:
    """Upgrade schema."""
    connection = op.get_bind()
    for template_id, slug, checks in connection.execute(
        sa.select(_templates.c.id, _templates.c.slug, _templates.c.checks)
    ).all():
        connection.execute(
            _templates.update()
            .where(_templates.c.id == template_id)
            .values(checks=[_marked(slug, c) for c in checks], version=_templates.c.version + 1)
        )
    op.add_column("session_repetitions", sa.Column("review", sa.JSON(none_as_null=True), nullable=True))


def downgrade() -> None:
    """Downgrade schema."""
    op.drop_column("session_repetitions", "review")
    connection = op.get_bind()
    for template_id, checks in connection.execute(sa.select(_templates.c.id, _templates.c.checks)).all():
        stripped = [{k: v for k, v in c.items() if k not in ("validated", "validation_note")} for c in checks]
        connection.execute(
            _templates.update()
            .where(_templates.c.id == template_id)
            .values(checks=stripped, version=_templates.c.version + 1)
        )
