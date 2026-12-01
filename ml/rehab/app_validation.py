"""How the app does on its own patients, from what physiotherapists labelled
(backend migration 0023, Admin > Scoring Models > Validation data > Export).

REHAB24-6 cannot answer three questions the user stories ask, and the app's
own sessions can:

1. Severity (US 3.4): does the tier the system gave a repetition agree with
   the tier a physiotherapist would give it, at least 85% of the time? Also
   the coarser question a patient feels: was a repetition the
   physiotherapist calls AMBER or RED flagged at all?
2. Correctness (US 4.1), across sessions: how often do the session's scorer,
   the classifier, and the patient's reference agree with the
   physiotherapist? The reference only counts where it was made in an
   earlier session, the case REHAB24-6 cannot test.
3. Speed (US 3.4): how quickly did feedback appear after the movement ended?
   The target is 300 ms.

And, for each check: does what it measured tell the repetitions the
physiotherapist said it went wrong on from the rest? That is the evidence a
review-only check needs before an admin validates it (migration 0019).

    python -m rehab.app_validation --export validation-export.json

writes evaluations/app-validation-<date>.json. Nothing is guessed: a question
without enough labels says so instead of giving a number.
"""

from __future__ import annotations

import argparse
import json
from collections.abc import Sequence
from datetime import UTC, datetime
from pathlib import Path

import numpy as np

from rehab.metrics import TARGET_AGREEMENT, evaluate
from rehab.thresholds import _auc, separates

TIERS = ("ok", "info", "amber", "red")
CORRECT_FROM = 0.5  # backend app.scoring.CORRECT_FROM
FEEDBACK_TARGET_MS = 300
# Fewer labels than this answer nothing: a percentage of 5 repetitions is noise.
MIN_LABELS = 20


def _flagged(tier: str | None) -> bool | None:
    return None if tier is None else tier in ("amber", "red")


def severity(reps: list[dict]) -> dict:
    rows = [r for r in reps if r["label"].get("tier") is not None]
    if len(rows) < MIN_LABELS:
        return {"repetitions": len(rows), "note": f"fewer than {MIN_LABELS} repetitions labelled with a tier"}
    said = np.array([TIERS.index(r["system_tier"]) for r in rows])
    truth = np.array([TIERS.index(r["label"]["tier"]) for r in rows])
    confusion = {
        f"{TIERS[t]}_called_{TIERS[s]}": int(((truth == t) & (said == s)).sum())
        for t in range(len(TIERS))
        for s in range(len(TIERS))
        if ((truth == t) & (said == s)).any()
    }
    flagged_said = np.array([_flagged(r["system_tier"]) for r in rows])
    flagged_truth = np.array([_flagged(r["label"]["tier"]) for r in rows])
    agreement = float((said == truth).mean())
    return {
        "repetitions": len(rows),
        "agreement": agreement,
        "meets_target": agreement >= TARGET_AGREEMENT,
        "flagged_agreement": float((flagged_said == flagged_truth).mean()),
        "red_missed": int(((truth == 3) & (said != 3)).sum()),
        "red_unwarranted": int(((truth != 3) & (said == 3)).sum()),
        "confusion": confusion,
    }


def correctness(reps: list[dict]) -> dict:
    names = sorted({r["exercise"] for r in reps})
    out = {}

    def judged(key: str, keep) -> dict:
        rows = [r for r in reps if r.get(key) is not None and keep(r)]
        if len(rows) < MIN_LABELS:
            return {"repetitions": len(rows), "note": f"fewer than {MIN_LABELS} labelled repetitions"}
        labels = np.array([int(r["label"]["correct"]) for r in rows])
        said = np.array([int(r[key] >= CORRECT_FROM) for r in rows])
        exercise = np.array([names.index(r["exercise"]) for r in rows])
        return evaluate(labels, said, exercise, names)

    # What scored each session, whatever it was.
    out["scorer"] = judged("correct_probability", lambda r: True)
    out["classifier"] = judged("classifier_probability", lambda r: True)
    # The patient's reference, only where it was made in an earlier session.
    out["reference_across_sessions"] = judged(
        "correct_probability",
        lambda r: r.get("reference") is not None and r["session_id"] not in r["reference"]["from_sessions"],
    )
    return out


def checks(reps: list[dict]) -> dict:
    """Per exercise and check: does the measured value separate the
    repetitions the physiotherapist said the check went wrong on?"""
    out: dict[str, dict] = {}
    for exercise in sorted({r["exercise"] for r in reps}):
        rows = [r for r in reps if r["exercise"] == exercise]
        keys = sorted({c["key"] for r in rows for c in r["checks"]})
        for key in keys:
            have = [r for r in rows if r["measures"].get(key) is not None]
            values = np.array([float(r["measures"][key]) for r in have])
            # 0 = went wrong, 1 = did not, as rehab.thresholds expects.
            fine = np.array([int(key not in r["label"]["wrong_checks"]) for r in have])
            wrong = int((fine == 0).sum())
            entry: dict = {"repetitions": len(have), "labelled_wrong": wrong}
            if wrong >= 5 and len(have) - wrong >= 5:
                signal, interval = separates(values, fine)
                entry.update(auc=_auc(values, fine), interval=interval, signal=signal)
            else:
                entry["note"] = "at least 5 repetitions on each side are needed"
            validated = {c["validated"] for r in have for c in r["checks"] if c["key"] == key}
            entry["validated_in_app"] = validated == {True}
            out[f"{exercise}/{key}"] = entry
    return out


def speed(sessions: list[dict]) -> dict:
    ms = np.array([t for s in sessions for t in s["feedback_ms"]], dtype=float)
    if len(ms) < MIN_LABELS:
        return {"repetitions": int(len(ms)), "note": f"fewer than {MIN_LABELS} timed repetitions"}
    return {
        "repetitions": int(len(ms)),
        "sessions": len(sessions),
        "median_ms": float(np.median(ms)),
        "p95_ms": float(np.percentile(ms, 95)),
        "max_ms": float(ms.max()),
        "within_target": float((ms <= FEEDBACK_TARGET_MS).mean()),
        "target_ms": FEEDBACK_TARGET_MS,
        "meets_target": bool(np.percentile(ms, 95) <= FEEDBACK_TARGET_MS),
    }


def run(export: dict) -> dict:
    reps = export["repetitions"]
    return {
        "created_at": datetime.now(UTC).isoformat(timespec="seconds"),
        "export_format": export["format"],
        "exported_at": export["exported_at"],
        "labelled_repetitions": len(reps),
        "patients": len({r["patient"] for r in reps}),
        "severity": severity(reps),
        "correctness": correctness(reps),
        "checks": checks(reps),
        "speed": speed(export["sessions"]),
    }


def main(argv: Sequence[str] | None = None) -> None:
    parser = argparse.ArgumentParser(
        description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter
    )
    parser.add_argument("--export", type=Path, required=True, help="the file Admin > Validation data exports")
    parser.add_argument("--out", type=Path)
    args = parser.parse_args(argv)
    report = run(json.loads(args.export.read_text(encoding="utf-8")))
    out = args.out or Path("evaluations") / f"app-validation-{datetime.now(UTC):%Y%m%d}.json"
    out.parent.mkdir(parents=True, exist_ok=True)
    out.write_text(json.dumps(report, indent=2) + "\n")
    print(f"{report['labelled_repetitions']} labelled repetitions of {report['patients']} patients")
    for name in ("severity", "speed"):
        print(name, {k: v for k, v in report[name].items() if not isinstance(v, dict)})
    for name, result in report["correctness"].items():
        print(name, {k: result[k] for k in ("repetitions", "agreement", "note") if k in result})
    print("written to", out)


if __name__ == "__main__":
    main()
