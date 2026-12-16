"""The body landmarks the app tracks and what a camera pre-check must establish
before a session may start. This is the single source for both: the app asks
the API what to look for, and the API judges the result against the same rules."""

from collections.abc import Iterable

# MediaPipe Pose Landmarker (BlazePose) output order: 33 landmarks.
LANDMARKS = (
    "nose",
    "left_eye_inner",
    "left_eye",
    "left_eye_outer",
    "right_eye_inner",
    "right_eye",
    "right_eye_outer",
    "left_ear",
    "right_ear",
    "mouth_left",
    "mouth_right",
    "left_shoulder",
    "right_shoulder",
    "left_elbow",
    "right_elbow",
    "left_wrist",
    "right_wrist",
    "left_pinky",
    "right_pinky",
    "left_index",
    "right_index",
    "left_thumb",
    "right_thumb",
    "left_hip",
    "right_hip",
    "left_knee",
    "right_knee",
    "left_ankle",
    "right_ankle",
    "left_heel",
    "right_heel",
    "left_foot_index",
    "right_foot_index",
)

# The joints an exercise template can name, and the landmarks each one needs.
JOINT_LANDMARKS = {
    "shoulder": ("left_shoulder", "right_shoulder"),
    "elbow": ("left_elbow", "right_elbow"),
    "wrist": ("left_wrist", "right_wrist"),
    "hip": ("left_hip", "right_hip"),
    "knee": ("left_knee", "right_knee"),
    "ankle": ("left_ankle", "right_ankle"),
}
KNOWN_JOINTS = tuple(JOINT_LANDMARKS)

# Asked for only when nothing else is: an exercise this version cannot count
# and has no validated check for still needs someone in the picture.
_TRUNK = ("left_shoulder", "right_shoulder", "left_hip", "right_hip")

# The three points an angle at each joint is measured from, without the side
# (the same as app.pose_features.JOINT_TRIPLETS; a test holds them equal).
ANGLE_PARTS = {
    "shoulder": ("hip", "shoulder", "elbow"),
    "elbow": ("shoulder", "elbow", "wrist"),
    "hip": ("shoulder", "hip", "knee"),
    "knee": ("hip", "knee", "ankle"),
    "ankle": ("knee", "ankle", "foot_index"),
}

# The joint whose angle the app counts each exercise's repetitions by
# (frontend rep_counter.dart, repProfiles; a test holds them equal).
COUNTING_JOINT = {
    "arm-abduction": "shoulder",
    # Not a joint: the angle between the two thighs (rep_counter.dart
    # thighsJoint, pose_features.dart thighSpread), from both hips and knees.
    "leg-abduction": "thighs",
    "leg-lunge": "knee",
    "push-ups": "elbow",
    "squats": "knee",
}

# What each counted measure is taken from: a joint's angle, or both thighs.
_COUNTED_PARTS = {**ANGLE_PARTS, "thighs": ("hip", "knee")}

# How confident the pose model must be that a landmark is in view (0 to 1).
MIN_VISIBILITY = 0.6
# Average brightness of the camera picture (0 black, 1 white). Below this the
# pose model's landmarks become unreliable.
MIN_BRIGHTNESS = 0.25
# The setup has to stay good for this long, so a passing glance does not count.
HOLD_MS = 1500

# Which way the patient faces, from the width of the shoulders against the
# height of the trunk (x scaled by the picture's aspect ratio). Measured on
# REHAB24-6's labelled views: from the front 0.59 to 0.80 (5th to 95th
# percentile), at an angle 0.28 to 0.60, from the side 0.02 to 0.22 (push-ups
# up to 0.31).
FRONT_MIN_RATIO = 0.55
SIDE_MAX_RATIO = 0.35
VIEWS = ("front", "side")

# How big and how central the body must be for its angles to be trusted
# (SCRUM-309/310; docs/camera-setup-study.md). Tracking noise is a few pixels
# whatever the distance, so a small body gives noisy angles. Judged on the
# standing trunk (shoulders to hips) during the check: at 20% of the
# picture's height or more, within about 3.4 m of a laptop camera, the working
# joint's error stays within about 7 degrees (95th percentile).
MIN_TRUNK_SIZE = 0.20
# Standing off to one side films the body at a slant. Most exercises barely
# notice, but a squat's knees bend towards the camera, so a slant of a few
# degrees already shows as knee valgus: 0.5 m off-centre at 3 m added 10
# degrees. The middle of the hips must be this close to the middle of the
# picture, as a fraction of its width.
MAX_CENTRE_OFFSET = 0.15
# Frames a second the camera must be tracked at for a repetition to be judged
# (SCRUM-345). Each check and the counter take the middle of the last three
# frames, so one bad frame cannot pause a session; at a low frame rate those
# three frames span so long that peaks are smoothed away. Simulated over
# 2,000 repetitions of 1.5 to 3 s: at 10 frames a second the highest angle
# reached is under-read by 2.2 degrees (95th percentile) and a short
# deviation by 2.9; at 6, by 5.9 and 6.7; at 4, by 13.2 and 11.0
# (app/camera_study.py, frame_rate_study; docs/slow-tracking.md). Below this
# the app stops counting and the API refuses to judge.
#
# 6, not 10 (team decision, 3 Dec 2026): at 10 a laptop that tracks 6 to 10
# frames a second (the team's own) counted nothing at all. At 6 the peak is
# under-read by about 6 degrees, the same size as the camera's own tracking
# noise (5 to 7 degrees, docs/camera-setup-study.md), so it adds no error of a
# new size; below 6 the error grows fast (13 degrees at 4).
MIN_FRAME_RATE = 6.0
CENTRE_OFFSET_BY_EXERCISE = {"squats": 0.06}


def max_centre_offset(exercise_slug: str) -> float:
    return CENTRE_OFFSET_BY_EXERCISE.get(exercise_slug, MAX_CENTRE_OFFSET)


def facing_ok(view: str, shoulder_ratio: float | None) -> bool:
    """Whether the patient faces the camera the way the exercise needs. Not
    measurable (both shoulders and both hips are needed) is not a reason to
    refuse: what is not in view is reported by the landmark check, and a
    "turn round" message would not help anyone whose hips are out of shot."""
    if shoulder_ratio is None:
        return True
    if view == "side":
        return shoulder_ratio <= SIDE_MAX_RATIO
    return shoulder_ratio >= FRONT_MIN_RATIO


def _other_side(name: str) -> str | None:
    if name.startswith("left_"):
        return "right_" + name[5:]
    if name.startswith("right_"):
        return "left_" + name[6:]
    return None


# The joints a check has to see to be measured (see app/pose_features.py). An
# elbow's bend, for example, cannot be measured without the wrist.
CHECK_JOINTS = {
    "trunk_lean": ("shoulder", "hip"),
    "elbow_bend": ("shoulder", "elbow", "wrist"),
    "knee_bend": ("hip", "knee", "ankle"),
    "knee_valgus": ("hip", "knee", "ankle"),
    "knee_forward": ("hip", "knee", "ankle"),
    "hip_sag": ("shoulder", "hip", "ankle"),
}

# Depth is measured on each exercise's working joint (DEPTH_JOINT in
# app/pose_features.py), so what it has to see depends on the exercise: a
# push-up's elbow angle cannot be measured without the wrist.
DEPTH_CHECK_JOINTS = {
    "push-ups": ("shoulder", "elbow", "wrist"),
    "squats": ("hip", "knee", "ankle"),
}


def required_landmarks(
    target_joints: list[str], check_keys: Iterable[str] = (), exercise_slug: str = ""
) -> list[str]:
    """The landmarks an exercise cannot do without, in the pose model's own
    order: the three points of the angle its repetitions are counted by, and
    what each of the given checks measures. Pass only the checks that speak
    to the patient (the validated ones, app.severity): a review-only check is
    measured whenever its landmarks happen to be in view, but never stops
    anyone starting. Nothing else is asked for: not the face, not the hands,
    not the legs of an arm exercise, not the whole body.

    An exercise this version cannot count (one an admin added) needs its
    target joints instead; one that would need nothing at all still needs
    someone in the picture, so the trunk."""
    needed: set[str] = set()
    counting = COUNTING_JOINT.get(exercise_slug)
    parts = list(_COUNTED_PARTS[counting]) if counting else []
    if counting is None:
        for joint in target_joints:
            parts += [joint] if joint in JOINT_LANDMARKS else []
    for key in check_keys:
        if key == "depth":
            parts += DEPTH_CHECK_JOINTS.get(exercise_slug, ())
        else:
            parts += CHECK_JOINTS.get(key, ())
    for part in parts:
        needed.update((f"left_{part}", f"right_{part}") if part != "nose" else ("nose",))
    needed &= set(LANDMARKS)
    if not needed:
        needed = set(_TRUNK)
    return [name for name in LANDMARKS if name in needed]


def precheck_problems(
    required: list[str],
    *,
    brightness: float,
    visibility: dict[str, float],
    held_ms: int,
    view: str = "front",
    shoulder_ratio: float | None = None,
    check_facing: bool = True,
    trunk_size: float | None = None,
    centre_offset: float | None = None,
    exercise_slug: str = "",
) -> list[str]:
    """Why the submitted camera check does not pass; empty when it does.
    "lighting", "steady", "facing", "too_far", or
    "landmark:<name>" for each one not
    clearly in view. From the side the far half of the body is hidden, so a
    joint passes when either side of it is clearly in view."""
    problems = []
    if brightness < MIN_BRIGHTNESS:
        problems.append("lighting")
    for name in required:
        seen = visibility.get(name, 0.0)
        other = _other_side(name)
        if view == "side" and other is not None:
            seen = max(seen, visibility.get(other, 0.0))
        if seen < MIN_VISIBILITY:
            problems.append(f"landmark:{name}")
    if check_facing and not facing_ok(view, shoulder_ratio):
        problems.append("facing")
    # Judged when the app measured them; an app that predates them is not
    # refused for leaving them out.
    if trunk_size is not None and trunk_size < MIN_TRUNK_SIZE:
        problems.append("too_far")
    # How far off the middle the patient stands is recorded, not refused
    # (team decision, 3 Dec 2026): it mattered because a squat filmed at a
    # slant reads as knee valgus, and knee valgus no longer pauses a session
    # (migration 0020), so refusing it only stopped people exercising.
    if held_ms < HOLD_MS:
        problems.append("steady")
    return problems
