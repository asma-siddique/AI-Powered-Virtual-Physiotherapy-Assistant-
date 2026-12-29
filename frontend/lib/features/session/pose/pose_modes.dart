import 'dart:collection';

import 'pose_models.dart';

/// How the pose tracker works on this device (SCRUM-344). On a slow device
/// it detects on a smaller copy of the picture, then also handles fewer
/// frames at a steady pace, so tracking keeps up instead of falling behind.
/// The patient's picture is the same in every mode.
class PoseMode {
  const PoseMode(
    this.level,
    this.name, {
    this.detectWidth = 0,
    this.minGapMs = 0,
  });

  /// 0 full, 1 smaller frames, 2 smaller and fewer frames.
  final int level;
  final String name;

  /// The width of the copy the tracker looks at; 0 for the picture itself.
  final int detectWidth;

  /// At most one frame every this many milliseconds; 0 for every picture.
  final double minGapMs;

  bool get reduced => level > 0;
}

/// The three modes, from the most detailed down.
const poseModes = [
  PoseMode(0, 'full'),
  PoseMode(1, 'smaller frames', detectWidth: 320),
  // 15 frames a second: above the 10 below which repetitions are not scored
  // (SCRUM-345), with room to spare.
  PoseMode(
    2,
    'smaller and fewer frames',
    detectWidth: 320,
    minGapMs: 1000 / 15,
  ),
];

/// Chooses the mode from what the tracker reports with each frame: how many
/// frames a second arrive and how long detecting each one takes.
///
/// - **Down a step** when, after [settleMs] in the current mode, fewer than
///   [stepDownBelowFps] frames a second arrive over the last [windowMs]: 12,
///   above the 10 at which repetitions stop being scored and clearly below
///   the paced mode's 15, so a device that just keeps up does not flip back
///   and forth.
/// - **Up a step** when, after [stepUpAfterMs] in a reduced mode, detection
///   has averaged under [stepUpDetectMs], fast enough for the step up to
///   keep 20 frames a second. A step up that has to be taken back within
///   [stepUpAfterMs] makes the next try wait twice as long, up to 8 times.
class PoseModeController {
  PoseModeController({
    this.stepDownBelowFps = 12,
    this.stepUpDetectMs = 35,
    this.windowMs = 2000,
    this.settleMs = 3000,
    this.stepUpAfterMs = 10000,
  });

  final double stepDownBelowFps;
  final double stepUpDetectMs;
  final double windowMs;
  final double settleMs;
  final double stepUpAfterMs;

  final _frames = Queue<({double timeMs, double? detectMs})>();
  int _level = 0;
  double? _changedAt;
  bool _lastWasUp = false;
  int _backoff = 1;

  PoseMode get mode => poseModes[_level];

  /// Frames a second over the last [windowMs]; null until there is enough.
  double? get rate {
    if (_frames.length < 2) return null;
    final span = _frames.last.timeMs - _frames.first.timeMs;
    if (span < windowMs / 2) return null;
    return (_frames.length - 1) * 1000 / span;
  }

  /// Average detection time over the last [windowMs], if reported.
  double? get detectMs {
    final times = [for (final frame in _frames) ?frame.detectMs];
    if (times.isEmpty) return null;
    return times.reduce((a, b) => a + b) / times.length;
  }

  /// Takes one frame and returns the new mode when this frame changes it.
  PoseMode? add(PoseFrame frame) {
    final now = frame.timeMs;
    _frames.addLast((timeMs: now, detectMs: frame.detectMs));
    while (_frames.length > 2 && now - _frames.first.timeMs > windowMs) {
      _frames.removeFirst();
    }
    final since = now - (_changedAt ??= now);
    final fps = rate;
    final detect = detectMs;

    if (_level < poseModes.length - 1 &&
        since >= settleMs &&
        fps != null &&
        fps < stepDownBelowFps) {
      if (_lastWasUp) {
        // The last step up did not hold: wait longer before the next one.
        _backoff = (_backoff * 2).clamp(1, 8);
      }
      return _move(_level + 1, now, up: false);
    }
    if (_level > 0 &&
        since >= stepUpAfterMs * _backoff &&
        detect != null &&
        detect < stepUpDetectMs) {
      return _move(_level - 1, now, up: true);
    }
    if (_lastWasUp && since >= stepUpAfterMs) {
      // A step up that held: the next one need not wait any longer.
      _lastWasUp = false;
      _backoff = 1;
    }
    return null;
  }

  PoseMode _move(int level, double now, {required bool up}) {
    _level = level;
    _changedAt = now;
    _lastWasUp = up;
    // What was measured in the old mode says nothing about the new one.
    _frames.clear();
    return mode;
  }
}
