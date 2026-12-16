"""SCRUM-192 - where the correctness classifier runs, and how fast.

Decision: in the API, with NumPy only (app/classifier.py), not on the
device. The reasons are in ml/README.md ("Where the classifier runs"); this
file measures the cost of that decision on a network the size of the one in
production (hidden 64, kernel 5, 17 channels, 32 steps, five exercises),
with random weights, since the cost depends on the shape and not the values.

Run with -s to see the figures:

    pytest -s tests/test_classifier_speed.py
"""

import io
import json
import statistics
import time

import numpy as np

from app import classifier, personal

HIDDEN = 64
KERNEL = 5
EXERCISES = ["arm-abduction", "leg-abduction", "leg-lunge", "push-ups", "squats"]
# A repetition of about three seconds at 30 frames a second.
FRAMES = 90
RUNS = 300
# The budget the user stories give for feedback on a repetition is 300 ms
# for the whole request; the model may take a small part of it.
BUDGET_MS = 20.0


def production_sized_model(seed: int = 2026) -> classifier.Classifier:
    rng = np.random.default_rng(seed)
    channels = list(personal.CHANNELS)

    def random(*shape: int) -> np.ndarray:
        return rng.normal(0, 0.1, shape).astype(np.float32)

    arrays = {
        "conv1_weight": random(HIDDEN, 2 * len(channels), KERNEL),
        "conv1_bias": random(HIDDEN),
        "bn1_scale": np.ones(HIDDEN, dtype=np.float32),
        "bn1_shift": random(HIDDEN),
        "conv2_weight": random(HIDDEN, HIDDEN, KERNEL),
        "conv2_bias": random(HIDDEN),
        "bn2_scale": np.ones(HIDDEN, dtype=np.float32),
        "bn2_shift": random(HIDDEN),
        "fc1_weight": random(HIDDEN, 2 * HIDDEN + len(EXERCISES)),
        "fc1_bias": random(HIDDEN),
        "fc2_weight": random(1, HIDDEN),
        "fc2_bias": random(1),
    }
    meta = {"channels": channels, "exercises": EXERCISES, "steps": personal.STEPS}
    out = io.BytesIO()
    np.savez(out, meta=np.array(json.dumps(meta)), **arrays)
    return classifier.load(out.getvalue())


def repetition(seed: int = 7) -> list[list[float | None]]:
    """Joint angles of one repetition, with some frames not measured."""
    rng = np.random.default_rng(seed)
    frames = rng.uniform(10, 170, (FRAMES, len(personal.CHANNELS)))
    return [[None if rng.random() < 0.05 else float(value) for value in frame] for frame in frames]


def test_judging_one_repetition_takes_a_small_part_of_the_feedback_budget():
    model = production_sized_model()
    frames = repetition()
    for _ in range(20):  # warm up
        model.judge(frames, "squats")

    times = []
    for _ in range(RUNS):
        started = time.perf_counter()
        probability = model.judge(frames, "squats")
        times.append((time.perf_counter() - started) * 1000)

    assert probability is not None and 0 <= probability <= 1
    middle, slowest = statistics.median(times), sorted(times)[int(RUNS * 0.95)]
    print(f"\nclassifier.judge, {FRAMES} frames: median {middle:.2f} ms, 95th percentile {slowest:.2f} ms")
    assert middle < BUDGET_MS


def test_loading_the_model_is_paid_once_not_per_repetition():
    model = production_sized_model()
    out = io.BytesIO()
    np.savez(
        out,
        meta=np.array(
            json.dumps(
                {"channels": list(model.channels), "exercises": list(model.exercises), "steps": model.steps}
            )
        ),
        **model.arrays,
    )
    weights = out.getvalue()
    digest = classifier.sha256(weights)
    fetched = []

    def fetch() -> bytes:
        fetched.append(1)
        return weights

    started = time.perf_counter()
    first = classifier.cached(digest, fetch)
    load_ms = (time.perf_counter() - started) * 1000
    assert classifier.cached(digest, fetch) is first
    print(f"\nloading the weights ({len(weights) / 1024:.0f} KB): {load_ms:.1f} ms, once per API process")
    assert fetched == [1]
