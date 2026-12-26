/// Follows how long the patient has been out of the camera's view during a
/// session, and says when it is time to ask the server to pause it.
///
/// Out of view means the camera cannot see the parts of the body this
/// exercise needs (the camera check's `bodyOk`). Too dark, too far away or
/// off to one side only get spoken guidance: they never pause a session.
///
/// Time counts only while the session is being watched: not during the rest
/// between sets, the patient's own pause, after the last set, or while the
/// session is already paused. Any of those starts the count again from zero.
///
/// The app measures; the server decides. This only says when to ask, and
/// how long the patient has been gone.
class OutOfViewWatch {
  OutOfViewWatch({
    required this.limitMs,
    this.backAfterMs = 1000,
    this.askAgainMs = 5000,
  });

  /// Out of view this long, it is time to ask for a pause. 0 never is.
  final int limitMs;

  /// Back in view this long, the count starts again from zero. A glimpse
  /// shorter than this, a single frame for example, does not restart it.
  final int backAfterMs;

  /// Still out of view after asking, it asks again after this long: the
  /// server may have said the pause was not due yet, for example while it
  /// still counts a rest the patient skipped.
  final int askAgainMs;

  double? _outSince;
  double? _backSince;
  double? _askedAt;

  /// Takes one camera frame: its time on the camera's clock, whether the
  /// patient is in view, and whether the session is being watched now.
  /// Returns how many milliseconds they have been out of view when it is
  /// time to ask the server to pause, and null otherwise.
  int? add(double timeMs, {required bool inView, required bool watching}) {
    if (limitMs <= 0 || !watching) {
      reset();
      return null;
    }
    if (inView) {
      if (_outSince == null) return null;
      final back = _backSince ??= timeMs;
      if (timeMs - back >= backAfterMs) reset();
      return null;
    }
    _backSince = null;
    final since = _outSince ??= timeMs;
    final outMs = (timeMs - since).round();
    if (outMs < limitMs) return null;
    final asked = _askedAt;
    if (asked != null && timeMs - asked < askAgainMs) return null;
    _askedAt = timeMs;
    return outMs;
  }

  /// Forgets everything seen, for a new session or after a pause.
  void reset() {
    _outSince = null;
    _backSince = null;
    _askedAt = null;
  }
}
