import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/voice/voice_coach.dart';
import '../../core/widgets/back_to.dart';
import 'guide_figure.dart';
import 'guide_text.dart';

/// The words of an exercise's guide, by its fixed short name.
final guideTextProvider = FutureProvider.autoDispose.family<GuideText, String>(
  (ref, exercise) async => GuideText.fromJson(
    jsonDecode(await rootBundle.loadString('assets/guide/$exercise.json'))
        as Map<String, dynamic>,
  ),
);

const _ink = Color(0xFFEEF6FA);
const _soft = Color(0xFFA9BDC9);
const _line = Color(0xFF3A5266);
const _panel = Color(0xFF0B141D);
const _blue = Color(0xFF5FD0FF);
const _red = Color(0xFFFF7A6E);
const _green = Color(0xFF5FE0B0);
const _teal = Color(0xFF0A7D7D);

/// Shows how an exercise is done: its steps one by one, each from the angle
/// that shows it best, and then the common mistakes with how to fix them.
///
/// Where the figure cannot be drawn, the same steps are shown in words only.
class GuideScreen extends ConsumerWidget {
  const GuideScreen({
    super.key,
    required this.exercise,
    required this.onLeave,
    required this.leaveLabel,
    required this.onDone,
    required this.doneLabel,
    required this.onBack,
  });

  /// One of [guideExercises].
  final String exercise;

  /// The button at the top: "Skip guide" before a session, or "Close".
  final VoidCallback onLeave;
  final String leaveLabel;

  /// The button at the very end.
  final VoidCallback onDone;
  final String doneLabel;

  /// The phone's Back button.
  final VoidCallback onBack;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final text = ref.watch(guideTextProvider(exercise));
    return Scaffold(
      backgroundColor: guideBackground,
      body: BackTo(
        onBack: onBack,
        child: AnnotatedRegion(
          value: SystemUiOverlayStyle.light,
          child: SafeArea(
            child: text.when(
              data: (text) => _Guide(text: text, screen: this),
              loading: () => const Center(child: CircularProgressIndicator()),
              // It is packed in the app, so this should never be seen; but
              // it must not keep anyone from their exercise.
              error: (_, _) => Center(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    const Text(
                      'This guide could not be opened.',
                      style: TextStyle(color: _ink, fontSize: 17),
                    ),
                    const SizedBox(height: 16),
                    _Button(
                      key: const Key('guide-leave'),
                      label: leaveLabel,
                      onPressed: onLeave,
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _Guide extends ConsumerStatefulWidget {
  const _Guide({required this.text, required this.screen});

  final GuideText text;
  final GuideScreen screen;

  @override
  ConsumerState<_Guide> createState() => _GuideState();
}

enum _Figure { loading, shown, missing }

class _GuideState extends ConsumerState<_Guide> {
  /// A figure that takes longer than this is given up on. The words can be
  /// read all the while.
  static const _patience = Duration(seconds: 15);

  late final List<GuidePart> _parts = [
    ...widget.text.steps,
    ...widget.text.mistakes,
  ];
  late final VoiceCoach _coach = ref.read(voiceCoachProvider);
  late final AppLifecycleListener _lifecycle;
  Timer? _waiting;

  /// Which part is shown; [_parts]' length once it is finished.
  int _index = 0;
  _Figure _figure = _Figure.loading;
  bool _playing = true;
  bool _reading = false;

  /// How often the figure has shown the present part from start to end.
  int _rounds = 0;

  /// Runs while the present part is probably still being read aloud.
  Timer? _speaking;

  bool get _finished => _index == _parts.length;

  /// A phone on its side: the figure stands beside the words.
  bool get _beside {
    final size = MediaQuery.sizeOf(context);
    return _figure != _Figure.missing &&
        size.height < 540 &&
        size.width > size.height;
  }

  /// Little room for words: what may scroll away does.
  bool get _tight =>
      _beside || _largeText || MediaQuery.sizeOf(context).height < 640;

  bool get _largeText => MediaQuery.textScalerOf(context).scale(10) > 12;

  @override
  void initState() {
    super.initState();
    _waiting = Timer(_patience, () => _noFigure('it took too long'));
    // Nobody wants to hear a guide from an app they have put away.
    _lifecycle = AppLifecycleListener(onHide: _hush);
  }

  @override
  void dispose() {
    _waiting?.cancel();
    _lifecycle.dispose();
    _hush();
    super.dispose();
  }

  void _noFigure(String reason) {
    if (!mounted || _figure == _Figure.missing) return;
    debugPrint('Guide without its figure: $reason');
    _waiting?.cancel();
    setState(() => _figure = _Figure.missing);
  }

  void _ready(bool moving) {
    _waiting?.cancel();
    setState(() {
      _figure = _Figure.shown;
      if (!moving) _playing = false;
    });
  }

  /// Goes on by itself once a step has been shown twice, or a mistake once,
  /// and has been read to the end.
  void _roundOver(String id) {
    if (_finished || !_playing || id != _parts[_index].id) return;
    _rounds++;
    final enough = _parts[_index] is GuideMistake ? 1 : 2;
    if (_rounds >= enough && _speaking == null) _show(_index + 1);
  }

  void _show(int index) {
    setState(() {
      _index = index;
      _rounds = 0;
    });
    _say();
  }

  void _hush() {
    _speaking?.cancel();
    _speaking = null;
    if (_reading) _coach.stop();
  }

  void _say() {
    _hush();
    if (!_reading) return;
    final words = _finished
        ? '${widget.text.finishTitle}. ${widget.text.finishText}'
        : _parts[_index].spoken;
    _coach.say(words);
    // The coach does not tell when it is done, so a slow reader's time is
    // allowed for.
    final time = Duration(milliseconds: 2000 + words.split(' ').length * 600);
    _speaking = Timer(time, () => _speaking = null);
  }

  /// Goes quiet before what comes next starts: a session has its own voice,
  /// which must not be cut off when this screen is removed.
  void _leave(VoidCallback then) {
    _hush();
    _reading = false;
    then();
  }

  void _toggleReading() {
    // Hushed while it still counts as reading, or it would talk on.
    _hush();
    setState(() => _reading = !_reading);
    _say();
  }

  void _togglePlaying() {
    setState(() => _playing = !_playing);
    if (_playing) {
      _say();
    } else {
      _hush();
    }
  }

  @override
  Widget build(BuildContext context) {
    // At the end the last step goes on, without words.
    final scene = _finished
        ? GuideScene(widget.text.steps.last.id)
        : GuideScene(_parts[_index].id, _parts[_index].labels);
    final stage = _figure == _Figure.missing
        ? null
        : Stack(
            // Kept when the screen is turned, so it need not load again.
            key: _stageKey,
            fit: StackFit.expand,
            children: [
              GuideFigure(
                exercise: widget.text.exercise,
                scene: scene,
                playing: _playing,
                onReady: _ready,
                onRound: _roundOver,
                onFailed: _noFigure,
              ),
              if (_figure == _Figure.loading)
                const IgnorePointer(
                  child: Center(
                    child: Text(
                      'Loading the 3D figure…',
                      key: Key('guide-loading'),
                      style: TextStyle(color: _soft, fontSize: 16),
                    ),
                  ),
                ),
            ],
          );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _top(),
        Expanded(
          child: LayoutBuilder(
            builder: (context, space) {
              if (stage == null) {
                return Align(
                  alignment: Alignment.topCenter,
                  child: _words(space.maxHeight),
                );
              }
              if (_beside) {
                return Row(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Expanded(child: stage),
                    Expanded(
                      child: ColoredBox(
                        color: _panel,
                        child: _words(space.maxHeight),
                      ),
                    ),
                  ],
                );
              }
              return Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Expanded(child: stage),
                  ColoredBox(
                    color: _panel,
                    child: _words(space.maxHeight * (_largeText ? 0.78 : 0.62)),
                  ),
                ],
              );
            },
          ),
        ),
      ],
    );
  }

  final _stageKey = GlobalKey();

  Widget _top() => Padding(
    padding: const EdgeInsets.fromLTRB(16, 8, 16, 4),
    child: Row(
      children: [
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                widget.text.title,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(
                  color: _ink,
                  fontSize: 19,
                  fontWeight: FontWeight.w600,
                ),
              ),
              if (_figure != _Figure.missing)
                Text(
                  _finished ? '' : _parts[_index].view,
                  key: const Key('guide-view'),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(color: _soft, fontSize: 14),
                ),
            ],
          ),
        ),
        if (_beside && _coach.supported) ...[
          _readButton(),
          const SizedBox(width: 10),
        ],
        if (!_finished)
          _Button(
            key: const Key('guide-leave'),
            label: widget.screen.leaveLabel,
            onPressed: () => _leave(widget.screen.onLeave),
          ),
      ],
    ),
  );

  /// Everything but the figure, no higher than [height].
  Widget _words(double height) => ConstrainedBox(
    constraints: BoxConstraints(maxHeight: height),
    child: Center(
      heightFactor: 1,
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 860),
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 8, 16, 12),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              _bars(),
              // Only the words scroll: the buttons are always in reach.
              Flexible(
                child: SingleChildScrollView(
                  key: ValueKey('guide-part-$_index'),
                  child: ConstrainedBox(
                    // So that the figure does not jump from step to step.
                    constraints: BoxConstraints(minHeight: _tight ? 0 : 148),
                    child: _tight && !widget.text.approval.approved
                        ? Column(
                            crossAxisAlignment: CrossAxisAlignment.stretch,
                            children: [_part(), _unapproved],
                          )
                        : _part(),
                  ),
                ),
              ),
              const SizedBox(height: 10),
              _controls(),
              if (!_tight && !widget.text.approval.approved) _unapproved,
            ],
          ),
        ),
      ),
    ),
  );

  static const _unapproved = Padding(
    padding: EdgeInsets.only(top: 10),
    child: Text(
      awaitingApprovalNotice,
      key: Key('guide-unapproved'),
      style: TextStyle(color: _soft, fontSize: 13),
    ),
  );

  Widget _readButton() => _Button(
    key: const Key('guide-read'),
    label: _reading ? 'Stop reading' : 'Read aloud',
    onPressed: _toggleReading,
  );

  /// One bar for each part, red for the mistakes; each leads to its part.
  Widget _bars() => Row(
    children: [
      for (final (i, part) in _parts.indexed)
        Expanded(
          child: Semantics(
            button: true,
            selected: i == _index,
            label: 'Part ${i + 1} of ${_parts.length}: ${part.title}',
            child: GestureDetector(
              key: Key('guide-bar-$i'),
              behavior: HitTestBehavior.opaque,
              onTap: () => _show(i),
              child: Container(
                height: 32,
                alignment: Alignment.center,
                padding: const EdgeInsets.symmetric(horizontal: 3),
                child: Container(
                  height: i == _index ? 6 : 4,
                  decoration: BoxDecoration(
                    color: i > _index
                        ? const Color(0xFF24384A)
                        : part is GuideMistake
                        ? _red
                        : _blue,
                    borderRadius: BorderRadius.circular(3),
                  ),
                ),
              ),
            ),
          ),
        ),
    ],
  );

  Widget _part() {
    final part = _finished ? null : _parts[_index];
    final mistake = part is GuideMistake;
    final hint = part?.hint;
    return Semantics(
      liveRegion: true,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (_figure == _Figure.missing)
            const Padding(
              padding: EdgeInsets.only(bottom: 10),
              child: Text(
                'The 3D figure cannot be shown on this device. '
                'You can follow the steps in words.',
                key: Key('guide-words-only'),
                style: TextStyle(color: _soft, fontSize: 15, height: 1.4),
              ),
            ),
          Text(
            switch (part) {
              null => widget.text.finishTitle,
              GuideMistake() => 'Mistake: ${part.title}',
              GuideStep() => 'Step ${_index + 1}: ${part.title}',
            },
            key: const Key('guide-title'),
            style: TextStyle(
              color: mistake ? _red : _ink,
              fontSize: 22,
              height: 1.25,
              fontWeight: FontWeight.w600,
            ),
          ),
          const SizedBox(height: 6),
          Text(
            part?.text ?? widget.text.finishText,
            style: const TextStyle(color: _ink, fontSize: 17, height: 1.45),
          ),
          if (hint != null) ...[
            const SizedBox(height: 6),
            Text(
              hint,
              style: TextStyle(
                color: mistake ? _green : _blue,
                fontSize: 17,
                height: 1.45,
                fontWeight: FontWeight.w500,
              ),
            ),
          ],
        ],
      ),
    );
  }

  Widget _controls() => Wrap(
    alignment: WrapAlignment.spaceBetween,
    spacing: 10,
    runSpacing: 10,
    children: [
      Wrap(
        spacing: 10,
        runSpacing: 10,
        children: [
          _Button(
            key: const Key('guide-back'),
            label: 'Back',
            onPressed: _index == 0 ? null : () => _show(_index - 1),
          ),
          if (_figure != _Figure.missing && !_finished)
            _Button(
              key: const Key('guide-pause'),
              label: _playing ? 'Pause' : 'Play',
              onPressed: _togglePlaying,
            ),
          if (_coach.supported && !_beside) _readButton(),
        ],
      ),
      if (_finished)
        Wrap(
          spacing: 10,
          runSpacing: 10,
          children: [
            _Button(
              key: const Key('guide-again'),
              label: 'Watch again',
              onPressed: () => _show(0),
            ),
            _Button(
              key: const Key('guide-done'),
              label: widget.screen.doneLabel,
              main: true,
              onPressed: () => _leave(widget.screen.onDone),
            ),
          ],
        )
      else
        SizedBox(
          // On an upright phone it has a row to itself.
          width:
              MediaQuery.sizeOf(context).width < 430 &&
                  _figure != _Figure.missing
              ? double.infinity
              : null,
          child: _Button(
            key: const Key('guide-next'),
            label: _index == _parts.length - 1 ? 'Finish' : 'Next',
            main: true,
            onPressed: () => _show(_index + 1),
          ),
        ),
    ],
  );
}

class _Button extends StatelessWidget {
  const _Button({
    super.key,
    required this.label,
    required this.onPressed,
    this.main = false,
  });

  final String label;
  final VoidCallback? onPressed;

  /// The one that leads on.
  final bool main;

  @override
  Widget build(BuildContext context) => OutlinedButton(
    onPressed: onPressed,
    style: OutlinedButton.styleFrom(
      minimumSize: const Size(0, 48),
      padding: const EdgeInsets.symmetric(horizontal: 16),
      foregroundColor: _ink,
      disabledForegroundColor: _ink.withValues(alpha: 0.4),
      backgroundColor: main ? _teal : null,
      side: BorderSide(color: main ? _teal : _line),
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
      textStyle: TextStyle(
        fontFamily: 'Inter',
        fontSize: 16,
        fontWeight: main ? FontWeight.w600 : FontWeight.w500,
      ),
    ),
    child: Text(
      label,
      // Large text makes them larger too, but never too large to fit.
      textScaler: MediaQuery.textScalerOf(context).clamp(maxScaleFactor: 1.5),
    ),
  );
}
