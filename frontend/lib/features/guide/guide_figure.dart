import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';

import 'guide_figure_stub.dart'
    if (dart.library.js_interop) 'guide_figure_web.dart'
    as platform;

/// The dark behind the figure; the same as BACKGROUND in
/// assets/guide/figure.js, so nothing flashes while it loads.
const guideBackground = Color(0xFF04070B);

/// What the figure shows: a step or a mistake of the exercise's text file,
/// and the words that point at the body.
@immutable
class GuideScene {
  const GuideScene(this.id, [this.labels = const {}]);

  final String id;
  final Map<String, String> labels;

  /// As assets/guide/figure.js reads it.
  String toJson() => jsonEncode({'id': id, 'labels': labels});

  @override
  bool operator ==(Object other) =>
      other is GuideScene && other.id == id && mapEquals(other.labels, labels);

  @override
  int get hashCode => id.hashCode;
}

/// The see-through 3D figure doing an exercise (assets/guide/figure.js).
///
/// It is loaded when this widget appears and let go of when it is removed.
/// Whatever keeps it from being drawn ends in [onFailed]; the exercise must
/// then be explained another way.
class GuideFigure extends StatelessWidget {
  const GuideFigure({
    super.key,
    required this.exercise,
    required this.scene,
    this.playing = true,
    required this.onReady,
    required this.onRound,
    required this.onFailed,
  });

  /// The exercise's fixed short name, such as "push-ups".
  final String exercise;
  final GuideScene scene;
  final bool playing;

  /// The figure is on screen. False when it holds still by itself, because
  /// the person has asked their device for less motion.
  final ValueChanged<bool> onReady;

  /// The scene with this id has been shown once more from start to end.
  final ValueChanged<String> onRound;

  /// The figure cannot be drawn, with the technical reason.
  final ValueChanged<String> onFailed;

  @override
  Widget build(BuildContext context) => figureBuilder(this);

  /// Puts the real figure on screen; replaced in tests, which cannot draw.
  @visibleForTesting
  static Widget Function(GuideFigure figure) figureBuilder = platformFigure;

  static Widget platformFigure(GuideFigure figure) =>
      platform.PlatformGuideFigure(
        // Another exercise is another figure.
        key: ValueKey(figure.exercise),
        figure: figure,
      );
}
