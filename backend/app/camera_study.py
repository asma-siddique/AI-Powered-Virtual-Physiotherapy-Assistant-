"""How camera distance, turning and standing off-centre change the measured
joint angles (SCRUM-309).

A study, not part of the API: run it with

    python -m app.camera_study

There is no webcam footage of the same movement filmed from many setups, so
the setups are simulated. Each exercise's position at its key moment is
built in 3-D with known joint angles, filmed through a pinhole camera like a
laptop webcam, and measured by the app's own feature code
(`app/pose_features.py`). The reference is the same position filmed from the
ideal view (straight on, or exactly side-on) with no tracking noise.

Two sources of error are separated:

- **Tracking noise.** MediaPipe's landmarks jitter by a few pixels whatever
  the distance, so the smaller the body is in the picture, the larger the
  angle error. Modelled as Gaussian noise of `NOISE_PX` pixels on a 720-pixel
  high picture; an assumption, stated so it can be replaced by a measured
  figure.
- **Geometry.** A patient turned away from the ideal view, or standing far
  off to one side, foreshortens limbs that move towards or away from the
  camera. That is a systematic error no amount of averaging removes.

What the study found, and the rule it led to, are in
docs/camera-setup-study.md.
"""

from __future__ import annotations

import math
from collections.abc import Callable
from dataclasses import dataclass

import numpy as np

from app.pose_features import CHECKS, JOINT_TRIPLETS, _angle_at, _Frame

# A typical laptop webcam: 16:9, about 65 degrees across.
ASPECT = 16 / 9
H_FOV = math.radians(65)
V_FOV = 2 * math.atan(math.tan(H_FOV / 2) / ASPECT)
HEIGHT_PX = 720
CAMERA_HEIGHT = 0.9  # metres: a laptop on a table
NOISE_PX = 3.0
DRAWS = 400

Vec = np.ndarray
Body = dict[str, Vec]


def _v(x: float, y: float, z: float) -> Vec:
    return np.array([x, y, z], dtype=float)


def _rotate_yz(direction: Vec, degrees: float) -> Vec:
    """Rotates a direction in the body's side (y-z) plane."""
    a = math.radians(degrees)
    _, y, z = direction
    return _v(0, y * math.cos(a) - z * math.sin(a), y * math.sin(a) + z * math.cos(a))


# --- The positions, in metres: x to the body's left, y up, z forwards ----------
# Segment lengths of an adult of about 1.7 m.
UPPER_ARM, FOREARM, THIGH, SHIN, FOOT = 0.30, 0.27, 0.45, 0.43, 0.15


def _standing() -> Body:
    body = {"nose": _v(0, 1.62, 0.08)}
    for sign, side in ((1, "left"), (-1, "right")):
        body[f"{side}_shoulder"] = _v(0.20 * sign, 1.45, 0)
        body[f"{side}_hip"] = _v(0.15 * sign, 0.95, 0)
        body[f"{side}_knee"] = _v(0.15 * sign, 0.50, 0)
        body[f"{side}_ankle"] = _v(0.15 * sign, 0.07, 0)
        body[f"{side}_foot_index"] = _v(0.15 * sign, 0.02, FOOT)
        body[f"{side}_elbow"] = _v(0.22 * sign, 1.15, 0)
        body[f"{side}_wrist"] = _v(0.23 * sign, 0.88, 0)
    return body


def arm_abduction(angle: float = 80) -> Body:
    body = _standing()
    a = math.radians(angle)
    for sign, side in ((1, "left"), (-1, "right")):
        arm = _v(sign * math.sin(a), -math.cos(a), 0)
        body[f"{side}_elbow"] = body[f"{side}_shoulder"] + UPPER_ARM * arm
        body[f"{side}_wrist"] = body[f"{side}_elbow"] + FOREARM * arm
    return body


def leg_abduction(angle: float = 25) -> Body:
    body = _standing()
    a = math.radians(angle)
    leg = _v(math.sin(a), -math.cos(a), 0)
    body["left_knee"] = body["left_hip"] + THIGH * leg
    body["left_ankle"] = body["left_knee"] + SHIN * leg
    body["left_foot_index"] = body["left_ankle"] + _v(0, -0.05, FOOT)
    return body


def _leg(body: Body, side: str, ankle: Vec, shin_from_vertical: float, knee_angle: float) -> None:
    """Places a leg from its ankle up: the shin leaning forwards, the thigh
    at `knee_angle` to it, both in the side plane, the hip above the knee."""
    shin = _rotate_yz(_v(0, 1, 0), shin_from_vertical)
    knee = ankle + SHIN * shin
    thigh = max((_rotate_yz(-shin, sign * knee_angle) for sign in (1, -1)), key=lambda d: d[1])
    body[f"{side}_ankle"] = ankle
    body[f"{side}_knee"] = knee
    body[f"{side}_hip"] = knee + THIGH * thigh
    body[f"{side}_foot_index"] = ankle + _v(0, -0.05, FOOT)


def squat(knee_angle: float = 100) -> Body:
    body = _standing()
    for sign, side in ((1, "left"), (-1, "right")):
        _leg(body, side, _v(0.17 * sign, 0.07, 0), 25, knee_angle)
    hip_mid = (body["left_hip"] + body["right_hip"]) / 2
    # The trunk leaning forwards 35 degrees, arms held out in front.
    lean = _v(0, math.cos(math.radians(35)), math.sin(math.radians(35)))
    for sign, side in ((1, "left"), (-1, "right")):
        body[f"{side}_shoulder"] = hip_mid + 0.50 * lean + _v(0.20 * sign, 0, 0)
        body[f"{side}_elbow"] = body[f"{side}_shoulder"] + _v(0.02 * sign, -0.05, 0.29)
        body[f"{side}_wrist"] = body[f"{side}_elbow"] + _v(0, 0, 0.27)
    body["nose"] = hip_mid + 0.70 * lean
    return body


def lunge(front_knee: float = 90) -> Body:
    body = _standing()
    _leg(body, "left", _v(0.15, 0.07, 0.45), 5, front_knee)
    hip = body["left_hip"]
    body["right_hip"] = hip + _v(-0.30, 0, 0)
    # The back knee near the floor, the back foot behind.
    body["right_knee"] = _v(-0.15, 0.12, hip[2] - 0.30)
    body["right_ankle"] = _v(-0.15, 0.10, hip[2] - 0.72)
    body["right_foot_index"] = body["right_ankle"] + _v(0, -0.05, 0.05)
    for sign, side in ((1, "left"), (-1, "right")):
        body[f"{side}_shoulder"] = _v(0.20 * sign, hip[1] + 0.50, hip[2] + 0.03)
        body[f"{side}_elbow"] = body[f"{side}_shoulder"] + _v(0.02 * sign, -0.30, 0)
        body[f"{side}_wrist"] = body[f"{side}_elbow"] + _v(0, -0.27, 0)
    body["nose"] = _v(0, hip[1] + 0.68, hip[2] + 0.1)
    return body


def push_up(elbow_angle: float = 90) -> Body:
    """Face down, head towards +z, hands under the shoulders, the body a
    straight plank from the shoulders to the feet."""
    reach = math.sqrt(
        UPPER_ARM**2 + FOREARM**2 - 2 * UPPER_ARM * FOREARM * math.cos(math.radians(elbow_angle))
    )
    # The angle at the shoulder between the straight-down line and the upper arm.
    at_shoulder = math.acos((UPPER_ARM**2 + reach**2 - FOREARM**2) / (2 * UPPER_ARM * reach))
    height = reach + 0.02
    feet = _v(0, 0.05, -1.45)
    body: Body = {}
    for sign, side in ((1, "left"), (-1, "right")):
        shoulder = _v(0.20 * sign, height, 0)
        body[f"{side}_shoulder"] = shoulder
        body[f"{side}_wrist"] = _v(0.20 * sign, 0.02, 0)
        # Elbows back, along the body.
        body[f"{side}_elbow"] = shoulder + UPPER_ARM * _v(0, -math.cos(at_shoulder), -math.sin(at_shoulder))
        for name, along in (("hip", 0.38), ("knee", 0.69), ("ankle", 1.0)):
            point = shoulder + along * (feet + _v(0.15 * sign, 0, 0) - shoulder)
            body[f"{side}_{name}"] = point
        body[f"{side}_foot_index"] = body[f"{side}_ankle"] + _v(0, -0.04, -0.05)
    body["nose"] = _v(0, height + 0.05, 0.22)
    return body


@dataclass(frozen=True)
class Exercise:
    slug: str
    pose: Callable[[], Body]
    # The camera's direction from the body in the ideal view, in degrees
    # around the vertical: 0 in front, 90 at the body's left side.
    ideal_yaw: float
    # (label, measure) of what is compared: the working joint and a check.
    measures: tuple[tuple[str, Callable[[_Frame], float | None]], ...]


def _joint(side: str, joint: str) -> Callable[[_Frame], float | None]:
    names = [f"{side}_{part}" for part in JOINT_TRIPLETS[joint]]

    def measure(frame: _Frame) -> float | None:
        points = frame.points(*names)
        return None if points is None else _angle_at(*points)

    return measure


def _check(key: str, slug: str) -> Callable[[_Frame], float | None]:
    return lambda frame: CHECKS[key](frame, slug)


EXERCISES = (
    Exercise(
        "arm-abduction",
        arm_abduction,
        0,
        (
            ("left shoulder angle", _joint("left", "shoulder")),
            ("trunk lean", _check("trunk_lean", "arm-abduction")),
        ),
    ),
    Exercise(
        "leg-abduction",
        leg_abduction,
        0,
        (("left hip angle", _joint("left", "hip")), ("trunk lean", _check("trunk_lean", "leg-abduction"))),
    ),
    Exercise(
        "squats",
        squat,
        0,
        (("left knee angle", _joint("left", "knee")), ("knee valgus", _check("knee_valgus", "squats"))),
    ),
    Exercise(
        "leg-lunge",
        lunge,
        90,
        (("front knee angle", _joint("left", "knee")), ("knee forward", _check("knee_forward", "leg-lunge"))),
    ),
    Exercise(
        "push-ups",
        push_up,
        90,
        (("left elbow angle", _joint("left", "elbow")), ("hip sag", _check("hip_sag", "push-ups"))),
    ),
)


# --- The camera -----------------------------------------------------------------


@dataclass(frozen=True)
class Setup:
    distance: float = 3.0  # metres from the body's centre
    turned: float = 0.0  # degrees the patient is turned away from the ideal view
    off_centre: float = 0.0  # metres the patient stands to one side of the camera's axis


def film(body: Body, yaw_degrees: float, setup: Setup) -> tuple[dict[str, tuple[float, float, float]], float]:
    """The landmarks as MediaPipe would report them (x, y as fractions of the
    picture, visibility 1), and the trunk's length as a fraction of the
    picture's height."""
    points = np.array(list(body.values()))
    centre = (points.min(axis=0) + points.max(axis=0)) / 2
    yaw = math.radians(yaw_degrees)
    # The camera looks horizontally at the body's centre height...
    forward = -_v(math.sin(yaw), 0, math.cos(yaw))
    position = _v(centre[0], CAMERA_HEIGHT, centre[2]) - forward * setup.distance
    position[1] = CAMERA_HEIGHT
    # ...tilted to keep the body's centre in the middle of the picture.
    target = centre.copy()
    forward = target - position
    forward /= np.linalg.norm(forward)
    right = np.cross(forward, _v(0, 1, 0))
    right /= np.linalg.norm(right)
    up = np.cross(right, forward)
    # Standing off to one side: the camera stays put, the body moves sideways.
    shift = right * setup.off_centre
    fx = 0.5 / math.tan(H_FOV / 2)
    fy = 0.5 / math.tan(V_FOV / 2)
    out = {}
    for name, point in body.items():
        rel = point + shift - position
        depth = rel @ forward
        x = 0.5 + fx * (rel @ right) / depth
        y = 0.5 - fy * (rel @ up) / depth
        out[name] = (float(x), float(y), 1.0)
    trunk = _trunk_fraction(out)
    return out, trunk


def _trunk_fraction(landmarks: dict[str, tuple[float, float, float]]) -> float:
    ls, rs, lh, rh = (landmarks[n] for n in ("left_shoulder", "right_shoulder", "left_hip", "right_hip"))
    dx = ((ls[0] + rs[0]) - (lh[0] + rh[0])) / 2 * ASPECT
    dy = ((ls[1] + rs[1]) - (lh[1] + rh[1])) / 2
    return math.hypot(dx, dy)


def shoulder_ratio(landmarks: dict[str, tuple[float, float, float]]) -> float:
    """Shoulder width against trunk length, as the camera check measures it."""
    ls, rs = landmarks["left_shoulder"], landmarks["right_shoulder"]
    return abs(ls[0] - rs[0]) * ASPECT / _trunk_fraction(landmarks)


def centre_offset(landmarks: dict[str, tuple[float, float, float]]) -> float:
    """How far the middle of the hips is from the middle of the picture,
    as a fraction of its width."""
    return abs((landmarks["left_hip"][0] + landmarks["right_hip"][0]) / 2 - 0.5)


def _in_picture(landmarks: dict[str, tuple[float, float, float]]) -> bool:
    return all(0 <= x <= 1 and 0 <= y <= 1 for x, y, _ in landmarks.values())


def _measure(landmarks, measure) -> float | None:
    return measure(_Frame(landmarks, ASPECT, 0.5))


@dataclass(frozen=True)
class Result:
    exercise: str
    measure: str
    setup: Setup
    trunk: float
    shoulder_ratio: float
    centre_offset: float
    in_picture: bool
    # Measured minus the ideal view's value with no noise, in degrees.
    bias: float
    # Median and 95th percentile of the absolute error, with tracking noise.
    median_error: float
    p95_error: float


def study(exercise: Exercise, setup: Setup, seed: int = 309) -> list[Result]:
    body = exercise.pose()
    ideal, _ = film(body, exercise.ideal_yaw, Setup())
    seen, trunk = film(body, exercise.ideal_yaw + setup.turned, setup)
    rng = np.random.default_rng(seed)
    sigma = (NOISE_PX / (HEIGHT_PX * ASPECT), NOISE_PX / HEIGHT_PX)
    results = []
    for label, measure in exercise.measures:
        reference = _measure(ideal, measure)
        clean = _measure(seen, measure)
        errors = []
        for _ in range(DRAWS):
            noisy = {
                name: (x + rng.normal(0, sigma[0]), y + rng.normal(0, sigma[1]), v)
                for name, (x, y, v) in seen.items()
            }
            value = _measure(noisy, measure)
            if value is not None and reference is not None:
                errors.append(abs(value - reference))
        results.append(
            Result(
                exercise=exercise.slug,
                measure=label,
                setup=setup,
                trunk=trunk,
                shoulder_ratio=shoulder_ratio(seen),
                centre_offset=centre_offset(seen),
                in_picture=_in_picture(seen),
                bias=(clean - reference) if clean is not None and reference is not None else float("nan"),
                median_error=float(np.median(errors)) if errors else float("nan"),
                p95_error=float(np.percentile(errors, 95)) if errors else float("nan"),
            )
        )
    return results


DISTANCES = (1.5, 2.0, 2.5, 3.0, 3.5, 4.0, 5.0, 6.0)
TURNS = (0, 10, 20, 30, 40, 50)
OFF_CENTRE = (0.0, 0.5, 1.0, 1.5)


def main() -> None:
    print(
        f"Webcam {H_FOV * 180 / math.pi:.0f} degrees across, 16:9, "
        f"tracking noise {NOISE_PX} px of {HEIGHT_PX}\n"
    )
    print("Distance (ideal view): 95th percentile error, degrees; trunk as a share of the picture's height")
    for exercise in EXERCISES:
        for distance in DISTANCES:
            for r in study(exercise, Setup(distance=distance)):
                flag = "" if r.in_picture else "  (body out of the picture)"
                print(
                    f"  {r.exercise:<14}{r.measure:<20}{distance:>4.1f} m  "
                    f"trunk {r.trunk:.3f}  p95 {r.p95_error:5.1f}{flag}"
                )
    print("\nTurned away from the ideal view, at 3 m: systematic error (bias), degrees")
    for exercise in EXERCISES:
        for turned in TURNS:
            for r in study(exercise, Setup(turned=turned)):
                print(
                    f"  {r.exercise:<14}{r.measure:<20}{turned:>3} deg  bias {r.bias:+6.1f}"
                    f"  shoulder ratio {r.shoulder_ratio:.2f}"
                )
    print("\nOff to one side, at 3 m: systematic error (bias), degrees")
    for exercise in EXERCISES:
        for off in OFF_CENTRE:
            for r in study(exercise, Setup(off_centre=off)):
                flag = "" if r.in_picture else "  (out of the picture)"
                print(
                    f"  {r.exercise:<14}{r.measure:<20}{off:>4.1f} m  bias {r.bias:+6.1f}"
                    f"  centre offset {r.centre_offset:.2f}{flag}"
                )


# --- Frame rate (SCRUM-345) ------------------------------------------------------

FRAME_RATES = (30, 20, 15, 12, 10, 8, 6, 5, 4, 3)


def _middle_of_three(values: np.ndarray) -> np.ndarray:
    """What the app holds at each frame: the middle of the last three, as
    the counter and every check do (rep_counter.dart, live_session.dart)."""
    out = []
    recent: list[float] = []
    for value in values:
        recent = [*recent[-2:], float(value)]
        out.append(value if len(recent) < 3 else sorted(recent)[1])
    return np.array(out)


def frame_rate_study(fps: float, draws: int = 2000, seed: int = 345) -> tuple[float, float]:
    """95th percentile, in degrees, of how much a repetition's highest joint
    angle and a short deviation (a check peaking at 15 degrees for about
    0.3 s) are under-read at this frame rate. Repetitions last 1.5 to 3 s,
    the joint goes from 20 to 100 degrees and back, and the first frame falls
    anywhere in the first frame interval."""
    rng = np.random.default_rng(seed)
    angle_errors, check_errors = [], []
    for _ in range(draws):
        length = rng.uniform(1.5, 3.0)
        t = np.arange(rng.uniform(0, 1 / fps), length, 1 / fps)
        if len(t) < 3:
            angle_errors.append(80.0)
            check_errors.append(15.0)
            continue
        angle = 20 + 80 * np.sin(np.pi * t / length) ** 2
        check = 15 * np.exp(-0.5 * ((t - length / 2) / 0.15) ** 2)
        angle_errors.append(100 - _middle_of_three(angle).max())
        check_errors.append(15 - _middle_of_three(check).max())
    return float(np.percentile(angle_errors, 95)), float(np.percentile(check_errors, 95))


def print_frame_rates() -> None:
    print()
    print("Frame rate: how much a peak is under-read (95th percentile, degrees)")
    for fps in FRAME_RATES:
        angle, check = frame_rate_study(fps)
        print(f"  {fps:>3} frames a second  highest angle {angle:5.1f}  short deviation {check:5.1f}")


if __name__ == "__main__":
    main()
    print_frame_rates()
