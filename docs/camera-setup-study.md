# How the camera setup changes the measured angles (SCRUM-309, SCRUM-310)

How far the patient stands, how they are turned, and whether they stand in
the middle of the picture all change the joint angles the app measures. This
page says by how much, which setups can be trusted, and what the camera
check now refuses. Studied on 1 Dec 2026.

## How it was measured

There is no footage of the same movement filmed from many setups, so the
setups are simulated (`backend/app/camera_study.py`, run with
`python -m app.camera_study` from `backend/`):

- Each exercise's position at its key moment is built in 3-D with known
  joint angles: arms raised 80° (arm abduction), a leg out 25° (leg
  abduction), knees at 100° (squat), the front knee at 90° (lunge), the
  elbows at 90° (push-up).
- It is filmed through a pinhole camera like a laptop webcam (65° across,
  16:9, 0.9 m high, aimed at the body), and measured by **the app's own
  angle code** (`backend/app/pose_features.py`, the twin of the app's).
- The reference is the same position filmed from the ideal view (straight
  on, or exactly side-on) with no noise.
- **Tracking noise** is modelled as 3 pixels (on a 720-pixel-high picture)
  of random error on every landmark, whatever the distance. This figure is
  an assumption: it should be replaced by one measured with MediaPipe on a
  still person (SCRUM-343).

What the simulation cannot tell: how well MediaPipe itself finds joints in
real clothes and light, and real people's own sway. It isolates the
geometry, which is what a camera rule can control.

## What it found

### 1. Distance: the body must be big enough in the picture

The same 3 pixels of noise is a bigger share of a smaller body.
95th-percentile error of the working joint's angle, in degrees, by distance
from the camera (the standing trunk's share of the picture's height in
brackets):

| Exercise (joint) | 2.5 m (0.27) | 3 m (0.23) | 3.5 m (0.20) | 4 m (0.17) | 5 m (0.14) | 6 m (0.12) |
|---|---|---|---|---|---|---|
| Arm abduction (shoulder) | 4.8 | 5.8 | 6.7 | 7.7 | 9.7 | 11.5 |
| Leg abduction (hip) | 4.2 | 5.0 | 5.8 | 6.7 | 8.4 | 10.1 |
| Squats (knee valgus) | 0.6 | 2.8 | 4.8 | 6.7 | 10.1 | 13.5 |
| Leg lunge (front knee) | 3.9 | 4.5 | 5.4 | 6.2 | 7.8 | 9.4 |
| Push-ups (elbow) | 6.0 | 7.0 | 8.1 | 9.1 | 11.1 | 13.2 |

Below 2.5 m the standing body no longer fits in a laptop's picture; that is
already refused, because the landmarks out of the picture are not visible.

### 2. Turning away from the ideal view

The systematic error (the same every frame, so averaging does not remove
it), in degrees, with the shoulder ratio the camera check sees:

| Turned by | Arm abduction | Leg abduction | Squats: knee valgus | Lunge: front knee | Push-ups: elbow |
|---|---|---|---|---|---|
| 10° | +1.7 (ratio 0.79) | +0.4 | **+11.2** (ratio 1.00) | −0.9 (ratio 0.17) | +2.2 (ratio 0.26) |
| 20° | +3.1 (0.75) | +1.5 | **+27.1** (0.94) | −1.6 (0.30) | +6.3 (0.38) |
| 30° | +4.1 (0.70) | +3.5 | **+41.3** (0.85) | −2.1 (0.42) | +12.3 (0.50) |

- Arm and leg abduction and the lunge tolerate turning well. The existing
  facing rule (shoulder ratio at least 0.55 facing the camera, at most 0.35
  side-on) keeps them within a few degrees.
- **Push-ups:** at the side-on limit of 0.35 (about 18° turned) the elbow
  reads about 5° high. Acceptable; tightening it would refuse real push-up
  setups (REHAB24-6's push-ups reach 0.31).
- **Squats are the problem.** Filmed from the front, the knees bend towards
  the camera, so a turn of only 10° shows as 11° of knee valgus that is not
  there. The shoulder ratio barely changes over that turn (1.02 to 1.00),
  so **no rule based on it can catch it**.

### 3. Standing off to one side

At 3 m, standing 0.5 m to one side (the hips 11% of the picture's width from
its middle) changes the arm, leg, lunge and push-up angles by under 1°, but
films a squat at a slant: **+10.5° of knee valgus**. At 1 m aside, +25.9°.

## What the camera check now refuses (SCRUM-310)

In both the API (`backend/app/pose.py`) and the app
(`frontend/lib/features/session/precheck.dart`), judged during the 1.5 s
hold while the patient stands still:

| Rule | Limit | Refused as | What the patient is told |
|---|---|---|---|
| Too far | The standing trunk (shoulders to hips) under **20%** of the picture's height, about 3.4 m from a laptop camera | `too_far` | "Come a little closer to the camera." |
| Off to one side | The middle of the hips more than **15%** of the picture's width from its middle; **6%** for squats | ~~`off_centre`~~ recorded only, since 3 Dec 2026 (below) | "Move a little to your left (or right), to the middle of the picture." |

The app sends the smallest trunk and the furthest offset seen during the
hold (`trunk_size`, `centre_offset`), and the API judges them against the
same limits it sends the app (`min_trunk_size`, `max_centre_offset`). An
older app that sends neither is not refused for leaving them out.

Tests: `backend/tests/test_sessions.py` (each rule, both exercises, and
that the setups this study found unreliable do not pass) and
`frontend/test/camera_setup_test.dart` (measurements, guidance, evidence).

## What is still open

- **Squats from the front: decided 1 Dec 2026.** Even centred and close, a
  squat turned by 10° to 20° reads as false knee valgus, and the camera check
  cannot see that turn. The team chose to make squat knee valgus **advisory
  only** (migration 0020): it still gives INFO and AMBER warnings ("keep your
  knees in line with your toes"), but it no longer has a RED level, so it
  never pauses a session. Since squat trunk lean and depth had no RED level
  either, **squats now have no automatic safety pause**, like arm abduction
  and the lunge. To be confirmed by the physiotherapist with the threshold
  review sheet. The alternatives, for later: film squats side-on (knee angle
  and depth measured correctly, valgus not at all), or send MediaPipe's depth
  estimate (z) so the API can detect turning.
- **The noise figure.** Replace the assumed 3 px with MediaPipe's measured
  jitter on a still person on the demo laptop and a phone (SCRUM-343), and
  re-run the study; the 20% limit scales with it.
- **Real footage.** Recording one person near, far and turned (the task's
  original wording) would confirm the simulation; worth doing with the
  frame-rate measurements of SCRUM-343.

## Off to one side: recorded, no longer refused (team decision, 3 Dec 2026)

Standing off the middle of the picture no longer holds a session back: the
camera check still measures it (`centre_offset`) and the session keeps it
with the setup it started from, but there is no `off_centre` refusal and no
"move to the middle" message. The limit mattered mainly because a squat
filmed at a slant reads as knee valgus, and squat knee valgus no longer
pauses a session (migration 0020); otherwise off-centre changes the angles
by under 1 degree (above). Refusing it only stopped people exercising.
