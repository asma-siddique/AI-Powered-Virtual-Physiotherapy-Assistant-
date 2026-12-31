// A bare screen with only the guide's 3D figure, for trying it by itself:
//
//   flutter run -d chrome -t tool/guide_test_screen.dart
//
// It is not part of the app: nothing in lib/ leads here.
import 'package:flutter/material.dart';
import 'package:physioai/features/guide/guide_figure.dart';

void main() => runApp(
  const MaterialApp(
    debugShowCheckedModeBanner: false,
    title: 'Guide figure test',
    home: GuideTestScreen(),
  ),
);

class GuideTestScreen extends StatefulWidget {
  const GuideTestScreen({super.key});

  @override
  State<GuideTestScreen> createState() => _GuideTestScreenState();
}

class _GuideTestScreenState extends State<GuideTestScreen> {
  final _clock = Stopwatch()..start();
  bool _shown = true;
  String _status = 'Loading the figure…';

  @override
  Widget build(BuildContext context) => Scaffold(
    backgroundColor: guideBackground,
    body: SafeArea(
      child: Column(
        children: [
          Expanded(
            child: _shown
                ? GuideFigure(
                    exercise: 'push-ups',
                    onReady: () => setState(
                      () =>
                          _status = 'Ready in ${_clock.elapsedMilliseconds} ms',
                    ),
                    onFailed: (reason) =>
                        setState(() => _status = 'No figure: $reason'),
                  )
                : const SizedBox.expand(),
          ),
          // Closing and opening again must work every time.
          TextButton(
            onPressed: () => setState(() {
              _shown = !_shown;
              _clock.reset();
              _status = _shown ? 'Loading the figure…' : 'Closed';
            }),
            child: Text('$_status  ·  ${_shown ? 'Close' : 'Open'}'),
          ),
        ],
      ),
    ),
  );
}
