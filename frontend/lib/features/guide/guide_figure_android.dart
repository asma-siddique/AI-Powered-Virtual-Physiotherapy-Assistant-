import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';

import 'guide_figure.dart';

/// The figure in the phone's own web view:
/// android/.../GuideFigureView.kt, drawn by the same file as on the web.
class AndroidGuideFigure extends StatefulWidget {
  const AndroidGuideFigure({super.key, required this.figure});

  static const viewType = 'physioai/guide-figure';

  /// Each figure on screen talks to the phone on its own channel.
  static MethodChannel channelOf(int viewId) =>
      MethodChannel('$viewType/$viewId');

  final GuideFigure figure;

  @override
  State<AndroidGuideFigure> createState() => _AndroidGuideFigureState();
}

class _AndroidGuideFigureState extends State<AndroidGuideFigure> {
  MethodChannel? _channel;

  Future<void> _start(int viewId) async {
    if (!mounted) return;
    final channel = _channel = AndroidGuideFigure.channelOf(viewId);
    channel.setMethodCallHandler((call) async {
      if (!mounted) return;
      switch (call.method) {
        case 'ready':
          widget.figure.onReady(call.arguments as bool);
        case 'round':
          widget.figure.onRound(call.arguments as String);
        case 'failed':
          widget.figure.onFailed(call.arguments as String);
      }
    });
    try {
      await channel.invokeMethod<void>('start', {
        'exercise': widget.figure.exercise,
        'scene': widget.figure.scene.toJson(),
      });
      if (mounted && !widget.figure.playing) _tell('play', false);
    } catch (error) {
      if (mounted) widget.figure.onFailed('$error');
    }
  }

  void _tell(String method, Object what) =>
      _channel?.invokeMethod<void>(method, what).ignore();

  @override
  void didUpdateWidget(AndroidGuideFigure old) {
    super.didUpdateWidget(old);
    final (now, before) = (widget.figure, old.figure);
    // Playing first: a figure that holds still shows a new scene's clearest
    // moment, a playing one starts it from the beginning.
    if (now.playing != before.playing) _tell('play', now.playing);
    if (now.scene != before.scene) _tell('show', now.scene.toJson());
  }

  @override
  void dispose() {
    _channel?.setMethodCallHandler(null);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => AndroidView(
    viewType: AndroidGuideFigure.viewType,
    onPlatformViewCreated: _start,
    // Every drag on the figure turns it.
    gestureRecognizers: const {
      Factory<OneSequenceGestureRecognizer>(EagerGestureRecognizer.new),
    },
  );
}
