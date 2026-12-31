import 'package:flutter/widgets.dart';

import '../../core/device/android_app.dart';
import 'guide_figure_android.dart';

/// Outside the browser: the phone's web view on Android, no figure elsewhere.
class PlatformGuideFigure extends StatelessWidget {
  const PlatformGuideFigure({
    super.key,
    required this.exercise,
    required this.onReady,
    required this.onFailed,
  });

  final String exercise;
  final VoidCallback onReady;
  final ValueChanged<String> onFailed;

  @override
  Widget build(BuildContext context) => isAndroidApp
      ? AndroidGuideFigure(
          exercise: exercise,
          onReady: onReady,
          onFailed: onFailed,
        )
      : _NoFigure(onFailed: onFailed);
}

class _NoFigure extends StatefulWidget {
  const _NoFigure({required this.onFailed});

  final ValueChanged<String> onFailed;

  @override
  State<_NoFigure> createState() => _NoFigureState();
}

class _NoFigureState extends State<_NoFigure> {
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) widget.onFailed('not available on this platform');
    });
  }

  @override
  Widget build(BuildContext context) => const SizedBox.expand();
}
