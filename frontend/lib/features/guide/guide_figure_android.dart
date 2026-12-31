import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';

/// The figure in the phone's own web view:
/// android/.../GuideFigureView.kt, drawn by the same file as on the web.
class AndroidGuideFigure extends StatefulWidget {
  const AndroidGuideFigure({
    super.key,
    required this.exercise,
    required this.onReady,
    required this.onFailed,
  });

  static const viewType = 'physioai/guide-figure';

  /// Each figure on screen talks to the phone on its own channel.
  static MethodChannel channelOf(int viewId) =>
      MethodChannel('$viewType/$viewId');

  final String exercise;
  final VoidCallback onReady;
  final ValueChanged<String> onFailed;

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
          widget.onReady();
        case 'failed':
          widget.onFailed(call.arguments as String);
      }
    });
    try {
      await channel.invokeMethod<void>('start', {'exercise': widget.exercise});
    } catch (error) {
      if (mounted) widget.onFailed('$error');
    }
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
