# Retraining the correctness classifier (SCRUM-269)

How a new model gets from an idea to scoring patients' sessions, and how it
is taken back out. Nothing in this procedure promotes a model by itself: the
last step is always an admin's written decision, and the API refuses it
unless the new model does at least as well as the one in production on the
same held-out patients.

The commands are the ones in [README.md](README.md); this page puts them in
order, says what to check at each step and what to record.

## When to retrain

Retrain when there is a reason that can be written down, for example:

- the features changed (a measurement was fixed, as the lunge's
  knee-forward angle was on 12 Nov 2026), so the stored examples no
  longer match what the app measures;
- new labelled data is available (more REHAB24-6 subjects, or recordings the
  clinic labelled);
- a different setting or architecture did better in cross-validation.

Do **not** retrain to chase the test score: the two test subjects (2 and 4)
are never used to choose anything. Every choice is made on the other eight.

## Before you start

- [ ] On a branch from `dev`, with the `ml/` venv set up ([README.md](README.md), "Setup").
- [ ] `data/` holds the REHAB24-6 videos, `Segmentation.csv` and the pose model
      (kept out of the repository: CC BY-NC 4.0, see "Licence").
- [ ] `splits/rehab24_splits.json` is the committed one. **Never** regenerate it
      for a retrain: a new split makes the new model incomparable with the
      one in production, and the API refuses splits other than the record's.

## The procedure

| Step | Command (from `ml/`) | Check before going on |
|---|---|---|
| 1. Landmarks (only if the videos or the pose model changed) | `python -m rehab.extract … --out data/landmarks` | Every video found (`--list`) |
| 2. Examples | `python -m rehab.dataset --segmentation data/Segmentation.csv --splits splits/rehab24_splits.json --landmarks data/landmarks --out data/reps.npz` | Keep the old file (`reps-v1.npz`) if the features changed |
| 3. Choose the settings on the eight non-test subjects | `python -m rehab.crossval --data data/reps.npz` | The winner and every candidate's pooled score are in `evaluations/crossval-*.json` |
| 4. Train with the chosen settings | `python -m rehab.train --data data/reps.npz --out models` | A new file in `model_records/`; the test score is printed but **not** used to decide anything |
| 5. Package for the API | `python -m rehab.export --model models/<version> --splits splits/rehab24_splits.json` | It refuses if NumPy and PyTorch answer differently; nothing is written then |
| 6. Score it the way the API runs it | `python -m rehab.evaluate --data data/reps.npz --model models/<version>` | `evaluations/<version>.json`, with `by_exercise` |
| 7. Score the production model on the same repetitions | `python -m rehab.evaluate --data data/reps.npz --model models/<production>` (or `--rule …` for `rules-1`) | Same `eval_set` name as step 6 |
| 8. Register | Admin > Scoring Models > **Register a model**: `models/<version>/registration.json` | It appears as a *candidate*; it scores nothing yet |
| 9. Add the production model's evaluation | **Add an evaluation**: the file from step 7 | Both models now have a result on the same held-out set |
| 10. Decide | **Promote**, with a written reason | The API refuses (`not_better`) if the candidate agrees with the labels less often than production on the same set. Below the 85% target the admin is warned |

After a promotion, look at **Accuracy by exercise** on the same page: an
exercise far below the others is worth a note in the reason, and in the
README's "Results so far".

## What to commit

- `model_records/<version>.json` (what it was trained on, its settings, its scores)
- `evaluations/<version>.json` and any new `crossval-*.json`
- A row in README.md's "Results so far", whether or not it was promoted
- Not the weights: share `models/<version>/` with the team separately

## Taking a model back out

**Roll back** on the same page puts the previous production model back at
once, with a reason. The weights and records are in the database, so no
deployment is needed. A session keeps the model it started with, so scores
already given never change; sessions started afterwards use the restored
model.

## Dry run: the 12 Nov 2026 candidate

The procedure was run end to end once already, for a real reason: the lunge's
knee-forward angle had been measured on the back leg, so the examples were
rebuilt (step 2) with the front leg.

| Step | What happened |
|---|---|
| 2 | `data/reps.npz` rebuilt; the old file kept as `reps-v1.npz` |
| 3 | The cross-validation winner's settings were reused (mirror + time shift + noise, 21 epochs); no new search, so the test subjects were not consulted |
| 4–6 | `rehab-cnn-202611121716-5ff772ab`: 62.8% on the held-out subjects (balanced 60.3%); better on lunges (70.0%) and arm abduction (62.2%), worse on squats (48.8%) |
| 7 | The production model `rehab-cnn-202611121625-ae9b9741` on the same corrected repetitions: 66.4% (`evaluations/rehab-cnn-202611121625-ae9b9741-on-corrected-data.json`) |
| 8–10 | Registered as a candidate; **the gate refused the promotion** (`not_better`: 62.8% against 66.4%). Production was unchanged |

So the gate did its job: a model that was better on two exercises but worse
overall did not reach patients. What the dry run did not exercise is a
rollback after a promotion; that path is covered by the API's tests
(`backend/tests/test_model_registry.py`, "rolling back puts the previous
model back at once").

To repeat the dry run on another machine you need the dataset in `data/`;
it is not in the repository and is not on every team member's machine.
