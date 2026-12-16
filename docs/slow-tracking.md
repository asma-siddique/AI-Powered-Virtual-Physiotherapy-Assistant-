# When tracking is too slow to trust (SCRUM-345)

On a slow device the pose tracker may manage only a few frames a second.
The app then sees too little of each movement to count it or judge it
fairly, so below a minimum frame rate nothing is counted or scored, the
patient is told why, and the session keeps a mark of it. Built on
1 Dec 2026.

## The minimum is now 6 frames a second (team decision, 3 Dec 2026)

It was 10, chosen below. On the team's own laptop the app tracked about 6
frames a second in a debug build and 10 to 12 in a release build (README,
"App"), so a real arm-abduction session counted nothing at all. At 6 the
peak is under-read by about 6 degrees (the table below), the same size as
the camera's own tracking noise (5 to 7 degrees,
docs/camera-setup-study.md), so it adds no error of a new size; below 6 the
error grows fast (13 degrees at 4). `MIN_FRAME_RATE = 6` in
`backend/app/pose.py`; counting stops after 1 s below 6 and resumes after 2 s
at 8 or more. Everywhere below, read 6 for 10 and 8 for 12.

## Why 10 frames a second (the first choice)

The repetition counter and every check take the middle of the last three
frames, so a single bad camera frame can never pause a session. At a low
frame rate those three frames span a long time, and the peak of a
movement is smoothed away: the highest angle reached, and a short
deviation such as a brief trunk lean, are read lower than they were.

Simulated over 2,000 repetitions of 1.5 to 3 s each, the joint going from
20 to 100 degrees and back, with a deviation peaking at 15 degrees for
about 0.3 s (`frame_rate_study` in `backend/app/camera_study.py`):

| Frames a second | Highest angle under-read by (95th percentile) | Short deviation under-read by |
|---|---|---|
| 30 | 0.2° | 0.3° |
| 15 | 1.0° | 1.3° |
| 12 | 1.6° | 2.1° |
| **10** | **2.2°** | **2.9°** |
| 8 | 3.5° | 4.2° |
| 6 | 5.9° | 6.7° |
| 4 | 13.2° | 11.0° |
| 3 | 21.6° | 13.5° |

At 10 frames a second the error is under 3 degrees, small next to the
5-to-7-degree error the camera's own tracking noise already brings
(docs/camera-setup-study.md). Below about 8 it grows fast. The minimum is
`MIN_FRAME_RATE = 10` in `backend/app/pose.py`; the API sends it to the app
with the camera check's other limits (`min_frame_rate`).

## What happens

| Where | Behaviour |
|---|---|
| App, live (`tracking_rate.dart`) | Measures the frame rate over the last 2 s. After **1 s below 10**, counting stops, a movement in progress is dropped, and the screen and the voice say: "Your device cannot follow you closely enough right now, so repetitions are not being counted. Close other apps and browser tabs, or use a faster device." Counting resumes after **2 s at 12 or more**, from the resting position; the gap keeps it from flickering on and off at the limit. |
| App, each repetition (`live_session.dart`) | Sends the frame rate it was tracked at (`frame_rate`). |
| API (`session_service.record_repetition`) | A repetition tracked below 10 is refused with `tracking_too_slow`: it is not stored, judged, scored or able to pause the session, and the session's `slow_tracking_repetitions` goes up by one (migration 0021). An older app that sends no frame rate is judged as before. |
| App, on that refusal | Takes the count back to what the server holds and shows the server's message. The session carries on. |
| Summary and history | "N repetitions were not scored because your device could not follow you closely enough. The score covers the rest", and a warning pill on the session in the history, for the patient and the physiotherapist. |

The score is never made from a repetition tracked too slowly, so it is
never misleading; the mark says how much of the session it does not cover.

## Tests

- `backend/tests/test_repetitions.py`: a slow repetition is refused, not
  stored and does not pause even at a RED reading; the session is marked
  and its score covers only the judged repetitions; the app is told the
  minimum; the study's figures hold at the minimum and at 4 frames a
  second.
- `frontend/test/slow_tracking_test.dart`: the rate monitor (steady,
  turning slow, recovering, no minimum); each repetition's frame rate; a
  throttled session at 4 frames a second shows and says the message and
  records nothing, then counts again at 30; a repetition the server refuses
  is not counted and the session carries on.

## Not covered

- Real frame rates on the team's slowest laptop and phone are measured in
  SCRUM-343; a reduced mode that keeps slow devices above the minimum is
  SCRUM-344.
- A browser tab in the background is throttled by the browser itself; the
  app then reports tracking as too slow, which is the right outcome.
