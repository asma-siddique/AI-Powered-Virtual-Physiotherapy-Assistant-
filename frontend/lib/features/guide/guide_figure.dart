import 'package:flutter/material.dart';

import 'guide_figure_stub.dart'
    if (dart.library.js_interop) 'guide_figure_web.dart'
    as platform;

/// The dark behind the figure; the same as BACKGROUND in
/// assets/guide/figure.js, so nothing flashes while it loads.
const guideBackground = Color(0xFF04070B);

/// The see-through 3D figure doing an exercise (assets/guide/figure.js).
///
/// It is loaded when this widget appears and let go of when it is removed.
/// Whatever keeps it from being drawn ends in [onFailed]; the exercise must
/// then be explained another way.
class GuideFigure extends StatelessWidget {
  const GuideFigure({
    super.key,
    required this.exercise,
    required this.onReady,
    required this.onFailed,
  });

  /// The exercise's fixed short name, such as "push-ups".
  final String exercise;

  /// The figure is on screen.
  final VoidCallback onReady;

  /// The figure cannot be drawn, with the technical reason.
  final ValueChanged<String> onFailed;

  @override
  Widget build(BuildContext context) => platform.PlatformGuideFigure(
    // Another exercise is another figure.
    key: ValueKey(exercise),
    exercise: exercise,
    onReady: onReady,
    onFailed: onFailed,
  );
}
