"""rehab.app_validation: the app's own patients, from physiotherapists' labels."""

import numpy as np
import pytest

from rehab import app_validation

CHECKS = [
    {"key": "trunk_lean", "info": 2.5, "amber": 4.0, "red": None, "validated": False},
    {"key": "elbow_bend", "info": 26.0, "amber": 37.0, "red": None, "validated": False},
]


def rep(
    i: int, *, correct: bool, system: str, label_tier: str | None, lean: float, cross_session: bool = True
):
    session = f"s{i % 7}"
    return {
        "patient": f"p{i % 3}",
        "exercise": "arm-abduction",
        "session_id": session,
        "checks": CHECKS,
        "measures": {"trunk_lean": lean, "elbow_bend": 10.0},
        "system_tier": system,
        "correct_probability": 0.8 if correct else 0.2,
        "classifier_probability": 0.6,
        "reference": {"from_sessions": ["s-earlier" if cross_session else session]},
        "label": {
            "correct": correct,
            "tier": label_tier,
            "wrong_checks": [] if correct else ["trunk_lean"],
        },
    }


def export(reps, sessions=()):
    return {
        "format": 1,
        "exported_at": "2026-12-01T10:00:00+00:00",
        "repetitions": reps,
        "sessions": list(sessions),
    }


def test_severity_agreement_counts_each_tier_and_missed_reds():
    reps = [rep(i, correct=True, system="ok", label_tier="ok", lean=1.0) for i in range(18)]
    reps += [rep(18, correct=False, system="amber", label_tier="red", lean=9.0)]
    reps += [rep(19, correct=False, system="red", label_tier="red", lean=9.0)]

    result = app_validation.severity(reps)

    assert result["repetitions"] == 20
    assert result["agreement"] == pytest.approx(19 / 20)
    assert result["meets_target"] is True
    assert result["flagged_agreement"] == 1.0
    assert (result["red_missed"], result["red_unwarranted"]) == (1, 0)
    assert result["confusion"]["red_called_amber"] == 1


def test_too_few_labels_give_no_number():
    result = app_validation.severity([rep(0, correct=True, system="ok", label_tier="ok", lean=1.0)])
    assert "agreement" not in result and "fewer than" in result["note"]


def test_the_reference_is_only_scored_where_it_came_from_an_earlier_session():
    reps = [rep(i, correct=i % 2 == 0, system="ok", label_tier=None, lean=1.0) for i in range(20)]
    reps += [
        rep(i, correct=True, system="ok", label_tier=None, lean=1.0, cross_session=False)
        for i in range(20, 30)
    ]

    result = app_validation.correctness(reps)

    assert result["scorer"]["repetitions"] == 30
    assert result["reference_across_sessions"]["repetitions"] == 20
    assert result["reference_across_sessions"]["agreement"] == 1.0
    # The classifier said "correct" every time.
    assert result["classifier"]["agreement"] == pytest.approx(20 / 30)


def test_a_check_is_shown_to_separate_what_physiotherapists_saw_go_wrong():
    rng = np.random.default_rng(1)
    reps = [
        rep(i, correct=True, system="ok", label_tier="ok", lean=float(rng.uniform(0, 3))) for i in range(15)
    ]
    reps += [
        rep(i, correct=False, system="ok", label_tier="amber", lean=float(rng.uniform(6, 9)))
        for i in range(15)
    ]

    result = app_validation.checks(reps)

    lean = result["arm-abduction/trunk_lean"]
    assert (lean["labelled_wrong"], lean["signal"], lean["auc"]) == (15, True, 1.0)
    assert lean["validated_in_app"] is False
    # Never said to go wrong: nothing to measure it against.
    assert "note" in result["arm-abduction/elbow_bend"]


def test_speed_is_judged_on_the_95th_percentile_against_300_ms():
    sessions = [{"feedback_ms": [100] * 19 + [900]}, {"feedback_ms": [150] * 20}]

    result = app_validation.speed(sessions)

    assert (result["repetitions"], result["sessions"]) == (40, 2)
    assert result["within_target"] == pytest.approx(39 / 40)
    assert result["meets_target"] is True


def test_a_whole_export_is_reported(tmp_path):
    reps = [rep(i, correct=True, system="ok", label_tier="ok", lean=1.0) for i in range(20)]
    path = tmp_path / "export.json"
    path.write_text(__import__("json").dumps(export(reps, [{"feedback_ms": [120] * 20}])))
    out = tmp_path / "report.json"

    app_validation.main(["--export", str(path), "--out", str(out)])

    report = __import__("json").loads(out.read_text())
    assert (report["labelled_repetitions"], report["patients"]) == (20, 3)
    assert report["speed"]["meets_target"] is True
