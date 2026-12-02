# Reduced mode for slow devices (SCRUM-344)

On a slow laptop or phone, the pose tracker can fall behind: frames arrive
unevenly and, below 10 a second, repetitions stop being counted and scored
(SCRUM-345, docs/slow-tracking.md). Reduced mode lets such a device keep
up instead, by giving the tracker less to do. It switches by itself, and
switches back when the device can manage. Built on 2 Dec 2026.

## The three modes

| Mode | What the tracker looks at | Frames handled |
|---|---|---|
| 0 Full | The camera picture as it is (640×480 asked for) | Every new picture, about 30 a second |
| 1 Smaller frames | A copy 320 pixels wide | Every new picture |
| 2 Smaller and fewer frames | A copy 320 pixels wide | At most 15 a second, at a steady pace |

Only the tracking changes: the picture the patient sees stays as sharp as
before, and nothing is stored or sent either way. While a reduced mode is
on, the session screen says "Tracking your movement, in reduced detail so
this device keeps up."

## When it switches

The bridge (`frontend/web/pose_bridge.js`) reports with every frame how long
detection took and which mode it ran in. The app decides
(`frontend/lib/features/session/pose/pose_modes.dart`, `PoseModeController`):

- **Down a step** after 3 s in a mode, if fewer than **12** frames a second
  arrived over the last 2 s. 12 is above the 10 at which scoring stops, and
  clearly below mode 2's pace of 15, so a device that just keeps up does not
  flip back and forth. It never jumps two steps at once.
- **Up a step** after 10 s in a reduced mode, if detection averaged under
  **35 ms**, fast enough for the step up to keep 20 frames a second.
- A step up that has to be taken back within 10 s makes the next try wait
  twice as long (20 s, 40 s, up to 80 s), so a device on the edge settles in
  the mode it can hold.

Each start of the camera begins in full mode. In the browser console,
`physioPose.status().mode` shows the current mode, and the bridge logs each
change.

## Tests

`frontend/test/reduced_mode_test.dart`:

- What each frame carries, from the new bridge and from an older one.
- A fast device stays in full mode; a slow one steps down one step at a
  time; it steps back up when detection is fast; a step up that does not
  hold makes the next try wait longer.
- A simulated device that manages 9 frames a second on full frames (110 ms
  per detection, 75 ms on smaller frames) ends in a reduced mode and holds
  13 frames every second over the last 10 s: steady and above the minimum. A
  fast device stays in full mode at 30.

## Not yet checked

- **On the real slow device (SCRUM-343, SCRUM-344's "done when").** The
  simulation assumes smaller frames cut detection time. MediaPipe resizes
  every picture to its own small input internally, so the saving may be
  smaller on some devices than on others; mode 2's steady pace does not
  depend on it. Measure on the team's slowest laptop and phone with
  `physioPose.status()`, and record the rate in each mode.
- **Whether reduced mode changes counts and tiers (SCRUM-346).** Detecting
  on a 320-pixel copy may make landmarks a little noisier. Replay recorded
  sessions in each mode and compare; if the differences are too large, raise
  the minimum frame rate or keep mode 1 at a larger width.
