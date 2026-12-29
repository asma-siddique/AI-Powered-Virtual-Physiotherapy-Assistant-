import 'dart:collection';

/// Follows how many frames a second the camera is being tracked at, and says
/// when it has stayed too low to trust the counting and the measurements
/// (SCRUM-345).
///
/// Every check and the counter take the middle of the last three frames, so a
/// single bad frame cannot pause a session. At a low frame rate those three
/// frames span so long that peaks are smoothed away: at 10 frames a second
/// the highest angle reached is under-read by about 2 degrees, at 4 by about
/// 13 (backend app/pose.py, docs/slow-tracking.md).
///
/// To keep it from flickering on and off around the limit it reports
/// [slow] only after the rate has stayed below [minRate] for [slowAfterMs],
/// and clears it only after the rate has stayed at or above [resumeRate] for
/// [recoverAfterMs].
class TrackingRate {
  TrackingRate({
    required this.minRate,
    double? resumeRate,
    this.windowMs = 2000,
    this.slowAfterMs = 1000,
    this.recoverAfterMs = 2000,
  }) : resumeRate = resumeRate ?? minRate + 2;

  /// Below this many frames a second, tracking is too slow. 0 never is.
  final double minRate;

  /// At or above this, tracking is good again.
  final double resumeRate;

  /// How much of the recent past the rate is measured over.
  final double windowMs;
  final double slowAfterMs;
  final double recoverAfterMs;

  final _times = Queue<double>();
  double? _belowSince;
  double? _aboveSince;
  bool _slow = false;

  /// True while tracking has been too slow to trust.
  bool get slow => _slow;

  /// Frames a second over the last [windowMs]; null until there is enough
  /// to say.
  double? get rate {
    if (_times.length < 2) return null;
    final span = _times.last - _times.first;
    if (span < windowMs / 2) return null;
    return (_times.length - 1) * 1000 / span;
  }

  /// Takes the time of one camera frame, on the camera's clock, and returns
  /// true when this frame changed [slow].
  bool add(double timeMs) {
    _times.addLast(timeMs);
    while (_times.length > 2 && timeMs - _times.first > windowMs) {
      _times.removeFirst();
    }
    final now = rate;
    if (now == null || minRate <= 0) return false;
    if (!_slow) {
      if (now < minRate) {
        _belowSince ??= timeMs;
        if (timeMs - _belowSince! >= slowAfterMs) {
          _slow = true;
          _aboveSince = null;
          return true;
        }
      } else {
        _belowSince = null;
      }
    } else {
      if (now >= resumeRate) {
        _aboveSince ??= timeMs;
        if (timeMs - _aboveSince! >= recoverAfterMs) {
          _slow = false;
          _belowSince = null;
          return true;
        }
      } else {
        _aboveSince = null;
      }
    }
    return false;
  }

  /// Forgets everything seen, for a new session.
  void reset() {
    _times.clear();
    _belowSince = null;
    _aboveSince = null;
    _slow = false;
  }
}

/// What the patient is told while tracking is too slow.
const trackingSlowMessage =
    'Your device cannot follow you closely enough right now, so repetitions '
    'are not being counted. Close other apps and browser tabs, or use a '
    'faster device.';
