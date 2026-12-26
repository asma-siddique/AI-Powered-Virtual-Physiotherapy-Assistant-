// The out-of-view pause: how long the patient has been out of the camera's
// view, and when the app asks the server to pause the session.
import 'package:flutter_test/flutter_test.dart';
import 'package:physioai/features/session/out_of_view_watch.dart';

/// Feeds [watch] a frame every 100 ms from [fromMs] for [forMs], and returns
/// each time it said to ask, with how long it said the patient was gone.
List<(double, int)> run(
  OutOfViewWatch watch, {
  required double fromMs,
  required double forMs,
  bool inView = false,
  bool watching = true,
}) {
  final asks = <(double, int)>[];
  for (var t = fromMs; t < fromMs + forMs; t += 100) {
    final outMs = watch.add(t, inView: inView, watching: watching);
    if (outMs != null) asks.add((t, outMs));
  }
  return asks;
}

/// The server's limit: 10 seconds out of view.
OutOfViewWatch tenSeconds() => OutOfViewWatch(limitMs: 10000);

void main() {
  test('in view, it never asks', () {
    expect(run(tenSeconds(), fromMs: 0, forMs: 60000, inView: true), isEmpty);
  });

  test('out of view, it asks once the limit is reached, not before', () {
    final watch = tenSeconds();

    expect(run(watch, fromMs: 0, forMs: 10000), isEmpty);
    expect(run(watch, fromMs: 10000, forMs: 100), [(10000, 10000)]);
  });

  test('still out of view, it asks again every 5 seconds, not every '
      'frame', () {
    expect(run(tenSeconds(), fromMs: 0, forMs: 20100), [
      (10000, 10000),
      (15000, 15000),
      (20000, 20000),
    ]);
  });

  test('a glimpse of the patient does not start the count again', () {
    final watch = tenSeconds();

    run(watch, fromMs: 0, forMs: 6000);
    run(watch, fromMs: 6000, forMs: 500, inView: true);

    expect(run(watch, fromMs: 6500, forMs: 3600), [(10000, 10000)]);
  });

  test('back in view for a second, the count starts again from zero', () {
    final watch = tenSeconds();

    run(watch, fromMs: 0, forMs: 6000);
    run(watch, fromMs: 6000, forMs: 1100, inView: true);

    expect(run(watch, fromMs: 7100, forMs: 10000), isEmpty);
    expect(run(watch, fromMs: 17100, forMs: 100), [(17100, 10000)]);
  });

  test('nothing counts while the session is not watched: resting, paused '
      'by hand, after the last set or already paused', () {
    final watch = tenSeconds();

    expect(run(watch, fromMs: 0, forMs: 30000, watching: false), isEmpty);
    // Watched again, the count starts from then.
    expect(run(watch, fromMs: 30000, forMs: 10000), isEmpty);
    expect(run(watch, fromMs: 40000, forMs: 100), [(40000, 10000)]);
  });

  test('a moment not watched starts the count again', () {
    final watch = tenSeconds();

    run(watch, fromMs: 0, forMs: 8000);
    run(watch, fromMs: 8000, forMs: 100, watching: false);

    expect(run(watch, fromMs: 8100, forMs: 10000), isEmpty);
    expect(run(watch, fromMs: 18100, forMs: 100), [(18100, 10000)]);
  });

  test('a server that sets no limit never pauses a session', () {
    expect(run(OutOfViewWatch(limitMs: 0), fromMs: 0, forMs: 60000), isEmpty);
  });

  test('reset forgets how long the patient has been gone', () {
    final watch = tenSeconds();

    run(watch, fromMs: 0, forMs: 9000);
    watch.reset();

    expect(run(watch, fromMs: 9000, forMs: 10000), isEmpty);
    expect(run(watch, fromMs: 19000, forMs: 100), [(19000, 10000)]);
  });
}
