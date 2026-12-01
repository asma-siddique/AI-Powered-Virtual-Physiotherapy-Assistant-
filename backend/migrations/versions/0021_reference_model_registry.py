"""personal-2 joins the model registry as the production reference model

Revision ID: 0021
Revises: 0020
Create Date: 2026-12-01

How a repetition is judged against a patient's own reference (app.personal)
is a model like the classifier: its spreads and cuts were learned on the 8
non-test subjects of REHAB24-6 and scored once on the 2 test subjects. Until
now it shipped as a file with the code, outside the governance of US 4.3.
From now on it is registered like a classifier, with its held-out evaluation
kept for good, and a new one is promoted only through the same gate (at least
as good as the current one on the same held-out set) and rolled back without
deploying code.

Two models are in production from now on, one of each part: the one that
scores a session without a reference (the rule or a classifier) and the
reference model. personal-2 is registered as the production reference model,
as it has judged patients with a reference since migration 0016. Its record
is ml/model_records/personal-2.json, written by
`python -m rehab.personal --record`: on 79 test repetitions
it agrees with the expert labels 83.5% of the time
(balanced 84.0%). The 85% target is not met.
"""

import json
from typing import Sequence, Union

from alembic import op
import sqlalchemy as sa


# revision identifiers, used by Alembic.
revision: str = "0021"
down_revision: Union[str, Sequence[str], None] = "0020"
branch_labels: Union[str, Sequence[str], None] = None
depends_on: Union[str, Sequence[str], None] = None

VERSION = "personal-2"
# ml/model_records/personal-2.json (backend tests hold the two equal).
RECORD = json.loads(
    r"""
{
 "model_version": "personal-2",
 "kind": "reference",
 "created_at": "2026-11-25T13:20:05+00:00",
 "task": "Judge a repetition correct or incorrect by its distance from the patient's own reference (the mean of repetitions a physiotherapist saw done correctly).",
 "description": "Distance from the patient's own reference over the exercise's own joints and checks, each in units of its learned spread; correct up to the exercise's learned cut.",
 "training_data": {
  "dataset": "REHAB24-6",
  "segmentation_sha256": "72c70bc7e56eafb132452a850f7a56d21c3cb4a602bab1e98370f9b606567100",
  "splits_sha256": "db08126fe3508971206c76e0116b41e69592203e00f548396e358248aa42f099",
  "landmarks_sha256": "76cd2a5135dbf3e6da7259ec1ecdead57d08ba10f5ec5c3b391041d630c9ab96",
  "dataset_sha256": "b3af0672185b33eb2cf9498fc39e415c5ea95b8a29690b884651ac30a5eac20f",
  "channels": [
   "left_shoulder",
   "right_shoulder",
   "left_elbow",
   "right_elbow",
   "left_hip",
   "right_hip",
   "left_knee",
   "right_knee",
   "left_ankle",
   "right_ankle",
   "trunk_lean",
   "elbow_bend",
   "knee_bend",
   "knee_valgus",
   "knee_forward",
   "hip_sag",
   "depth"
  ],
  "steps": 32,
  "exercises": [
   "arm-abduction",
   "leg-abduction",
   "leg-lunge",
   "push-ups",
   "squats"
  ],
  "reference_repetitions": 2,
  "views": {
   "arm-abduction": "front",
   "leg-abduction": "front",
   "leg-lunge": "side",
   "push-ups": "side",
   "squats": "front"
  }
 },
 "model": {
  "exercises": {
   "arm-abduction": {
    "cut": 1.4841,
    "spreads": {
     "left_shoulder": 0.794,
     "right_shoulder": 6.579,
     "left_elbow": 1.238,
     "right_elbow": 2.71,
     "left_hip": 0.755,
     "right_hip": 0.578,
     "trunk_lean": 0.5,
     "elbow_bend": 2.616
    }
   },
   "leg-abduction": {
    "cut": 1.8392,
    "spreads": {
     "left_hip": 2.856,
     "right_hip": 2.696,
     "left_knee": 1.68,
     "right_knee": 1.129,
     "left_ankle": 4.083,
     "right_ankle": 4.479,
     "trunk_lean": 2.131,
     "knee_bend": 1.323
    }
   },
   "leg-lunge": {
    "cut": 1.6339,
    "spreads": {
     "left_hip": 5.86,
     "right_hip": 8.689,
     "left_knee": 7.139,
     "right_knee": 9.474,
     "left_ankle": 5.917,
     "right_ankle": 5.061,
     "knee_valgus": 8.038,
     "knee_forward": 4.39,
     "trunk_lean": 1.657
    }
   },
   "push-ups": {
    "cut": 2.724,
    "spreads": {
     "left_shoulder": 1.0,
     "right_shoulder": 5.742,
     "left_elbow": 1.0,
     "right_elbow": 6.946,
     "left_hip": 0.5,
     "right_hip": 2.925,
     "left_knee": 0.5,
     "right_knee": 1.218,
     "left_ankle": 1.765,
     "right_ankle": 2.697,
     "hip_sag": 2.977,
     "depth": 6.946
    }
   },
   "squats": {
    "cut": 2.0392,
    "spreads": {
     "left_hip": 3.173,
     "right_hip": 2.528,
     "left_knee": 4.198,
     "right_knee": 1.876,
     "left_ankle": 2.676,
     "right_ankle": 2.671,
     "knee_valgus": 0.5,
     "trunk_lean": 0.741,
     "depth": 3.906
    }
   }
  }
 },
 "cross_validation": {
  "folds": [
   [
    9,
    10
   ],
   [
    3,
    6
   ],
   [
    7,
    8
   ],
   [
    1,
    5
   ]
  ],
  "repetitions": 308,
  "agreement": 0.7824675324675324,
  "balanced_accuracy": 0.7823862675460849,
  "confusion": {
   "correct_called_correct": 114,
   "correct_called_incorrect": 32,
   "incorrect_called_correct": 35,
   "incorrect_called_incorrect": 127
  },
  "by_exercise": {
   "arm-abduction": {
    "repetitions": 53,
    "agreement": 0.7735849056603774,
    "balanced_accuracy": 0.7668621700879765,
    "confusion": {
     "correct_called_correct": 16,
     "correct_called_incorrect": 6,
     "incorrect_called_correct": 6,
     "incorrect_called_incorrect": 25
    }
   },
   "push-ups": {
    "repetitions": 65,
    "agreement": 0.7846153846153846,
    "balanced_accuracy": 0.7717181467181468,
    "confusion": {
     "correct_called_correct": 19,
     "correct_called_incorrect": 9,
     "incorrect_called_correct": 5,
     "incorrect_called_incorrect": 32
    }
   },
   "leg-abduction": {
    "repetitions": 82,
    "agreement": 0.8414634146341463,
    "balanced_accuracy": 0.8428741800834825,
    "confusion": {
     "correct_called_correct": 34,
     "correct_called_incorrect": 5,
     "incorrect_called_correct": 8,
     "incorrect_called_incorrect": 35
    }
   },
   "leg-lunge": {
    "repetitions": 44,
    "agreement": 0.6136363636363636,
    "balanced_accuracy": 0.6347368421052632,
    "confusion": {
     "correct_called_correct": 15,
     "correct_called_incorrect": 4,
     "incorrect_called_correct": 13,
     "incorrect_called_incorrect": 12
    }
   },
   "squats": {
    "repetitions": 64,
    "agreement": 0.828125,
    "balanced_accuracy": 0.8370445344129555,
    "confusion": {
     "correct_called_correct": 30,
     "correct_called_incorrect": 8,
     "incorrect_called_correct": 3,
     "incorrect_called_incorrect": 23
    }
   }
  },
  "majority_baseline_agreement": 0.525974025974026,
  "meets_target": false
 },
 "test": {
  "repetitions": 79,
  "agreement": 0.8354430379746836,
  "balanced_accuracy": 0.8395378690629012,
  "confusion": {
   "correct_called_correct": 30,
   "correct_called_incorrect": 11,
   "incorrect_called_correct": 2,
   "incorrect_called_incorrect": 36
  },
  "by_exercise": {
   "arm-abduction": {
    "repetitions": 17,
    "agreement": 0.8823529411764706,
    "balanced_accuracy": 0.8571428571428572,
    "confusion": {
     "correct_called_correct": 5,
     "correct_called_incorrect": 2,
     "incorrect_called_correct": 0,
     "incorrect_called_incorrect": 10
    }
   },
   "push-ups": {
    "repetitions": 14,
    "agreement": 1.0,
    "balanced_accuracy": 1.0,
    "confusion": {
     "correct_called_correct": 6,
     "correct_called_incorrect": 0,
     "incorrect_called_correct": 0,
     "incorrect_called_incorrect": 8
    }
   },
   "leg-abduction": {
    "repetitions": 16,
    "agreement": 0.9375,
    "balanced_accuracy": 0.95,
    "confusion": {
     "correct_called_correct": 6,
     "correct_called_incorrect": 0,
     "incorrect_called_correct": 1,
     "incorrect_called_incorrect": 9
    }
   },
   "leg-lunge": {
    "repetitions": 16,
    "agreement": 0.75,
    "balanced_accuracy": 0.7,
    "confusion": {
     "correct_called_correct": 3,
     "correct_called_incorrect": 3,
     "incorrect_called_correct": 1,
     "incorrect_called_incorrect": 9
    }
   },
   "squats": {
    "repetitions": 16,
    "agreement": 0.625,
    "balanced_accuracy": 0.625,
    "confusion": {
     "correct_called_correct": 10,
     "correct_called_incorrect": 6,
     "incorrect_called_correct": 0,
     "incorrect_called_incorrect": 0
    }
   }
  },
  "majority_baseline_agreement": 0.5189873417721519,
  "meets_target": false
 },
 "classifier_on_the_same_repetitions": {
  "model_version": "rehab-cnn-202611121625-ae9b9741",
  "repetitions": 79,
  "agreement": 0.6329113924050633,
  "balanced_accuracy": 0.6318998716302953,
  "confusion": {
   "correct_called_correct": 27,
   "correct_called_incorrect": 14,
   "incorrect_called_correct": 15,
   "incorrect_called_incorrect": 23
  },
  "by_exercise": {
   "arm-abduction": {
    "repetitions": 17,
    "agreement": 0.11764705882352941,
    "balanced_accuracy": 0.14285714285714285,
    "confusion": {
     "correct_called_correct": 2,
     "correct_called_incorrect": 5,
     "incorrect_called_correct": 10,
     "incorrect_called_incorrect": 0
    }
   },
   "push-ups": {
    "repetitions": 14,
    "agreement": 0.7857142857142857,
    "balanced_accuracy": 0.8125,
    "confusion": {
     "correct_called_correct": 6,
     "correct_called_incorrect": 0,
     "incorrect_called_correct": 3,
     "incorrect_called_incorrect": 5
    }
   },
   "leg-abduction": {
    "repetitions": 16,
    "agreement": 1.0,
    "balanced_accuracy": 1.0,
    "confusion": {
     "correct_called_correct": 6,
     "correct_called_incorrect": 0,
     "incorrect_called_correct": 0,
     "incorrect_called_incorrect": 10
    }
   },
   "leg-lunge": {
    "repetitions": 16,
    "agreement": 0.8125,
    "balanced_accuracy": 0.8166666666666667,
    "confusion": {
     "correct_called_correct": 5,
     "correct_called_incorrect": 1,
     "incorrect_called_correct": 2,
     "incorrect_called_incorrect": 8
    }
   },
   "squats": {
    "repetitions": 16,
    "agreement": 0.5,
    "balanced_accuracy": 0.5,
    "confusion": {
     "correct_called_correct": 8,
     "correct_called_incorrect": 8,
     "incorrect_called_correct": 0,
     "incorrect_called_incorrect": 0
    }
   }
  },
  "majority_baseline_agreement": 0.5189873417721519,
  "meets_target": false
 },
 "target_agreement": 0.85,
 "meets_target_on_test": false,
 "limitations": "Tested with the reference and the judged repetitions from the same recording; in the app the reference comes from an earlier session, which REHAB24-6 cannot test.",
 "licence_note": "Learned on REHAB24-6 (CC BY-NC 4.0): academic, non-commercial use only."
}
"""
)
EVAL_SET = (
    f"{RECORD['training_data']['dataset']}:test:{RECORD['training_data']['splits_sha256'][:16]}"
    f":{RECORD['training_data']['dataset_sha256'][:16]}"
    f":reference-{RECORD['training_data']['reference_repetitions']}"
)

_models = sa.table(
    "scoring_models",
    sa.column("version", sa.String),
    sa.column("kind", sa.String),
    sa.column("status", sa.String),
    sa.column("record", sa.JSON),
    sa.column("registered_at", sa.DateTime(timezone=True)),
)
_evaluations = sa.table(
    "model_evaluations",
    sa.column("id", sa.Uuid),
    sa.column("model_version", sa.String),
    sa.column("eval_set", sa.String),
    sa.column("agreement", sa.Float),
    sa.column("balanced_accuracy", sa.Float),
    sa.column("repetitions", sa.Integer),
    sa.column("metrics", sa.JSON),
    sa.column("source", sa.String),
    sa.column("created_at", sa.DateTime(timezone=True)),
)


def upgrade() -> None:
    """Upgrade schema."""
    op.drop_constraint("ck_scoring_models_kind", "scoring_models", type_="check")
    op.create_check_constraint(
        "ck_scoring_models_kind", "scoring_models", "kind IN ('rule', 'classifier', 'reference')"
    )
    op.drop_constraint("ck_scoring_models_weights", "scoring_models", type_="check")
    # A classifier cannot exist here without the weights to run it; a
    # reference model's numbers are in its record.
    op.create_check_constraint(
        "ck_scoring_models_weights",
        "scoring_models",
        "kind <> 'classifier' OR (weights IS NOT NULL AND weights_sha256 IS NOT NULL)",
    )
    # One production model of each part: what scores a session, and the
    # reference model.
    op.drop_index("uq_scoring_models_production", table_name="scoring_models")
    op.execute(
        "CREATE UNIQUE INDEX uq_scoring_models_production ON scoring_models ((kind = 'reference')) "
        "WHERE status = 'production'"
    )
    op.execute(
        _models.insert().values(
            version=VERSION, kind="reference", status="production", record=RECORD, registered_at=sa.func.now()
        )
    )
    test = RECORD["test"]
    op.execute(
        _evaluations.insert().values(
            id=sa.text("gen_random_uuid()"),
            model_version=VERSION,
            eval_set=EVAL_SET,
            agreement=test["agreement"],
            balanced_accuracy=test["balanced_accuracy"],
            repetitions=test["repetitions"],
            metrics=test,
            source="training_record",
            created_at=sa.func.now(),
        )
    )


def downgrade() -> None:
    """Downgrade schema."""
    # The evaluation record is append-only (migration 0013); only undoing this
    # migration may remove it.
    op.execute("ALTER TABLE model_evaluations DISABLE TRIGGER model_evaluations_append_only")
    op.execute(
        "DELETE FROM model_evaluations WHERE model_version IN "
        "(SELECT version FROM scoring_models WHERE kind = 'reference')"
    )
    op.execute("ALTER TABLE model_evaluations ENABLE TRIGGER model_evaluations_append_only")
    op.execute("ALTER TABLE model_promotions DISABLE TRIGGER model_promotions_append_only")
    op.execute(
        "DELETE FROM model_promotions WHERE model_version IN "
        "(SELECT version FROM scoring_models WHERE kind = 'reference')"
    )
    op.execute("ALTER TABLE model_promotions ENABLE TRIGGER model_promotions_append_only")
    op.execute("DELETE FROM scoring_models WHERE kind = 'reference'")
    op.execute("DROP INDEX uq_scoring_models_production")
    op.create_index(
        "uq_scoring_models_production",
        "scoring_models",
        ["status"],
        unique=True,
        postgresql_where=sa.text("status = 'production'"),
    )
    op.drop_constraint("ck_scoring_models_weights", "scoring_models", type_="check")
    op.create_check_constraint(
        "ck_scoring_models_weights",
        "scoring_models",
        "kind = 'rule' OR (weights IS NOT NULL AND weights_sha256 IS NOT NULL)",
    )
    op.drop_constraint("ck_scoring_models_kind", "scoring_models", type_="check")
    op.create_check_constraint("ck_scoring_models_kind", "scoring_models", "kind IN ('rule', 'classifier')")
