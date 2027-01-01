import 'package:flutter/widgets.dart';

import '../../core/device/android_app.dart';
import 'guide_figure.dart';
import 'guide_figure_android.dart';

/// Outside the browser: the phone's web view on Android, no figure elsewhere.
class PlatformGuideFigure extends StatelessWidget {
  const PlatformGuideFigure({super.key, required this.figure});

  final GuideFigure figure;

  @override
  Widget build(BuildContext context) =>
      isAndroidApp ? AndroidGuideFigure(figure: figure) : _NoFigure(figure);
}

class _NoFigure extends StatefulWidget {
  const _NoFigure(this.figure);

  final GuideFigure figure;

  @override
  State<_NoFigure> createState() => _NoFigureState();
}

class _NoFigureState extends State<_NoFigure> {
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) widget.figure.onFailed('not available on this platform');
    });
  }

  @override
  Widget build(BuildContext context) => const SizedBox.expand();
}
