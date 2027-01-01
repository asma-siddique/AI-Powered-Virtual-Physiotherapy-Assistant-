// The exercise guide by itself, without signing in:
//
//   flutter run -d chrome -t tool/guide_test_screen.dart
//
// Closing one guide offers the others.
//
// It is not part of the app: nothing in lib/ leads here.
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:physioai/core/theme/app_theme.dart';
import 'package:physioai/features/guide/guide_screen.dart';
import 'package:physioai/features/guide/guide_text.dart';

void main() => runApp(
  ProviderScope(
    child: MaterialApp(
      debugShowCheckedModeBanner: false,
      title: 'Guide test',
      theme: buildAppTheme(),
      home: const GuideTestScreen(),
    ),
  ),
);

class GuideTestScreen extends StatefulWidget {
  const GuideTestScreen({super.key});

  @override
  State<GuideTestScreen> createState() => _GuideTestScreenState();
}

class _GuideTestScreenState extends State<GuideTestScreen> {
  String? _closed;
  String _exercise = guideExercises.first;

  void _close(String how) => setState(() => _closed = how);

  @override
  Widget build(BuildContext context) => _closed == null
      ? GuideScreen(
          exercise: _exercise,
          onLeave: () => _close('Skipped'),
          leaveLabel: 'Skip guide',
          onDone: () => _close('Finished'),
          doneLabel: 'Start camera check',
          onBack: () => _close('Back'),
        )
      : Scaffold(
          body: Center(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              spacing: 16,
              children: [
                Text('$_closed. Open a guide:'),
                for (final exercise in guideExercises)
                  FilledButton(
                    onPressed: () => setState(() {
                      _exercise = exercise;
                      _closed = null;
                    }),
                    child: Text(exercise),
                  ),
              ],
            ),
          ),
        );
}
