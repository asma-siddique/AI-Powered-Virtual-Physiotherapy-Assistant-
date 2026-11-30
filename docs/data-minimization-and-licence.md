# Data minimization and the REHAB24-6 licence (US 8.2)

The write-up for SCRUM-303 to SCRUM-307 (story SCRUM-79): what PhysioAI
keeps about a session, how big it is, and whether our use of REHAB24-6
meets its licence. Checked on 1 Dec 2026 against branch
`feat/data-minimization-report`.

## 1. No picture or video is stored or sent (SCRUM-303)

### What the code does

| Where | What happens to the camera picture | Evidence |
|---|---|---|
| Browser bridge (`frontend/web/pose_bridge.js`) | The video stays in a `<video>` element on the device. MediaPipe reads it there and returns 33 landmark points. | `detect()` |
| Brightness check (same file) | The only place pixels are read: the frame is shrunk to a 32×24 canvas and reduced to **one number**, the mean brightness. The canvas is reused for the next frame. | `measureBrightness()` |
| What the bridge hands the app | A `Float32Array` of brightness, a timestamp and, per landmark, x, y and visibility. No pixels. | `sendFrame()` |
| The bridge's only network request | `fetch` of the pose model's own `manifest.json`, to see whether a local copy exists. | `hasLocalCopy()` |
| No other route out | The app has no `toDataURL`, `toBlob`, `captureStream`, `MediaRecorder`, `FormData` or multipart upload anywhere (searched in `lib/` and `web/`; the only `createObjectURL` saves a PDF report the user asked for). | `grep` on 1 Dec 2026 |
| API (`backend/app/session_schemas.py`) | Every request a patient's device sends during a session (`SessionStart`, `PrecheckEvidence`, `RepetitionIn`, `PainIn`) refuses any field it does not know, so a picture sent "just in case" is a 422 error, not silently dropped. | `MEASUREMENTS_ONLY`; `test_a_picture_sent_with_a_repetition_is_refused`, `test_a_picture_sent_with_the_camera_check_or_a_pain_rating_is_refused` |
| Database | No column can hold binary data except the classifier's weights, which are not patient data. | `test_no_column_can_hold_a_picture_or_a_video` |

### Still to do by hand

The story asks for a screenshot of the browser's network panel during a real
session. That needs a webcam, so it is done on a laptop:

1. Start the API and the app (`README.md`, "Run it locally"); sign in as a test patient.
2. Press **F12** and open **Network**. Tick **Preserve log**, then filter by **Fetch/XHR**.
3. Start an exercise and do a few repetitions.
4. Click each request to `/api/v1/patient/sessions…` and check its **Payload**. It should hold numbers only: `brightness`, `visibility`, `measures`, `frames` (angles).
5. Change the filter to **Img** and **Media**: nothing should appear except the app's own icons.
6. Save a screenshot of steps 4 and 5 and attach it to SCRUM-303.

## 2. What is kept for each repetition (SCRUM-304)

| Kept | Why | Size |
|---|---|---|
| The measured value of each check (`measures`) | The tier is decided from these alone | a few numbers |
| The tier and the feedback shown | The record behind what the patient saw | a few short strings |
| The session's own copy of the thresholds (once per session) | So a later edit to the exercise never changes a past result | about 1 KB per session |
| The joint angles, resampled to 32 steps in tenths of a degree, **first 10 repetitions only** | So a physiotherapist can make the patient's reference from them | about 1.6 KB each |
| Not kept | Landmark positions, raw frame-by-frame angles of repetitions 11 onwards, any picture | — |

**Explaining a score later:** `test_every_stored_repetition_reproduces_its_recorded_tier`
re-classifies every stored repetition from only its stored measures and the
session's stored thresholds, and gets exactly the recorded tier and
feedback, for a clean, an INFO, an AMBER and a partly unmeasured repetition.

## 3. Stored size per session (SCRUM-305)

Measured with `pytest -s tests/test_data_minimization.py` (`pg_column_size`,
indexes not counted), using the five exercises exactly as the migrations ship
them, every check at AMBER (the heaviest a repetition gets without a pause),
and the first 10 repetitions keeping their angles.

| Exercise | Checks | Repetition with angles (B) | Repetition (B) | Typical, 3×10 (B) | Largest, 10×50 (B) |
|---|---|---|---|---|---|
| Arm abduction | 2 | 2,112 | 504 | 32,189 | 269,069 |
| Leg abduction | 2 | 2,120 | 472 | 31,603 | 253,443 |
| Leg lunge | 3 | 2,208 | 672 | 36,770 | 352,610 |
| Push-ups | 2 | 2,216 | 488 | 33,012 | 262,372 |
| Squats | 3 | 2,232 | 672 | 36,995 | **352,835** |

The limit is 500 KB. The largest session the API accepts (it refuses sets
and repetitions beyond the prescription, and a plan allows at most 10×50) is
353 KB, 71% of the limit. A typical session is under 40 KB.

## 4. Oversized sessions (SCRUM-306)

None. Every measured case is under 500 KB, so no compaction was needed.
The test fails if any exercise's largest session reaches the limit, so a
future change (more checks, longer series) is caught.

## 5. REHAB24-6 licence check (SCRUM-307)

REHAB24-6 (Černek, Sedmidubsky and Budikova, SISAP 2024;
[zenodo.org/records/13305826](https://zenodo.org/records/13305826)) is
published under **Creative Commons Attribution-NonCommercial 4.0
International (CC BY-NC 4.0)**.

| Condition | What we do | Status |
|---|---|---|
| **Use** is allowed for non-commercial purposes | A university final-year project, not sold or offered as a paid service | ✅ Met |
| **Attribution**: credit the creators, link the licence, say if changes were made | `ml/README.md` ("Licence") names the authors, the paper and the licence. The derived files in the repository are listed below. | ⚠️ Partly: the changes we made (re-tracking with MediaPipe, our own features) should be stated next to the credit; added in this branch to `ml/README.md` |
| **NonCommercial**: no use mainly for commercial advantage | Nothing is sold. The app ships thresholds learned from the data (migration 0017) and can run a model trained on it | ⚠️ **Flag:** if PhysioAI is ever offered commercially, the learned thresholds and any model trained on REHAB24-6 must be replaced or licensed separately |
| **Redistribution** of the dataset | The videos, annotations, landmarks and `reps.npz` are **not** in the repository (`ml/.gitignore`); each person downloads them from Zenodo | ✅ Met |
| **Derived data in the repository** (adapted material) | `splits/rehab24_splits.json` (subject and recording ids), `evaluations/*.json` and `model_records/*.json` (scores and checksums), the learned thresholds in migration 0017. The repository is public, so these are shared adapted material | ✅ Allowed with attribution and for non-commercial use; the credit in `ml/README.md` covers them |
| **Trained model weights** | Not in the repository; shared within the team only | ⚠️ **Flag:** whether weights count as adapted material is legally unsettled. Treated as if they do: non-commercial only, with the same credit |
| **No additional restrictions** on others | We add no terms or technical locks to the dataset itself | ✅ Met |
| **No endorsement implied** | Nothing says the dataset's authors endorse PhysioAI | ✅ Met |

Conditions we cannot confirm ourselves, for the supervisor:

1. Whether a trained model's weights are "adapted material" under CC BY-NC 4.0.
2. Whether a future demo to a clinic or company (even free) could count as commercial.

**Done when the supervisor has seen it:** share this page with the
supervisor and record their answer on SCRUM-307.
