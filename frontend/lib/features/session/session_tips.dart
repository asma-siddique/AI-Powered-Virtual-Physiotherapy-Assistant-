import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:go_router/go_router.dart';

import '../../core/theme/app_colors.dart';
import '../../core/theme/app_theme.dart';
import '../../core/widgets/ui_components.dart';
import '../../core/widgets/back_to.dart';
import '../auth/auth_controller.dart';
import 'session_screen.dart';

/// Remembers which patients have seen the first-session tips on this device,
/// so a returning patient goes straight to the camera check (SCRUM-175).
abstract class SessionTipsStore {
  /// A plain answer when it is already known, so the screen does not wait a
  /// frame for it; a future only when the device has to be asked.
  FutureOr<bool> seen(String userId);

  Future<void> markSeen(String userId);
}

/// Keeps the choice in the device's own storage, one entry for each patient
/// who signs in on it. Each answer is kept while the app is open, so the
/// device is asked at most once a visit, and a choice that could not be
/// stored still holds until the app is closed.
class SecureSessionTipsStore implements SessionTipsStore {
  SecureSessionTipsStore([this._storage = const FlutterSecureStorage()]);

  final FlutterSecureStorage _storage;
  final _known = <String, bool>{};

  static String _key(String userId) => 'physioai.session_tips_seen.$userId';

  @override
  FutureOr<bool> seen(String userId) => _known[userId] ?? _read(userId);

  Future<bool> _read(String userId) async {
    bool seen;
    try {
      seen = await _storage.read(key: _key(userId)) == 'true';
    } catch (_) {
      // Shown again rather than never: they can always be skipped.
      seen = false;
    }
    return _known[userId] ??= seen;
  }

  @override
  Future<void> markSeen(String userId) async {
    _known[userId] = true;
    try {
      await _storage.write(key: _key(userId), value: 'true');
    } catch (_) {
      // Remembered until the app is closed.
    }
  }
}

/// Keeps the choice only while the app is open; for tests. With
/// [everyoneHasSeen], every patient counts as a returning one.
class InMemorySessionTipsStore implements SessionTipsStore {
  InMemorySessionTipsStore({this.everyoneHasSeen = false});

  final bool everyoneHasSeen;
  final seenBy = <String>{};

  @override
  bool seen(String userId) => everyoneHasSeen || seenBy.contains(userId);

  @override
  Future<void> markSeen(String userId) async => seenBy.add(userId);
}

final sessionTipsStoreProvider = Provider<SessionTipsStore>(
  (ref) => SecureSessionTipsStore(),
);

/// One tip: a picture, a heading and what to do.
class SessionTip {
  const SessionTip({
    required this.icon,
    required this.title,
    required this.body,
    this.showsColours = false,
  });

  final IconData icon;
  final String title;
  final String body;

  /// Followed by what each feedback colour means.
  final bool showsColours;
}

/// What a patient needs before their first session: how to set the device
/// up (SCRUM-175), what the feedback colours mean and what a pause is
/// (SCRUM-248), and how to end.
const sessionTips = <SessionTip>[
  SessionTip(
    icon: Icons.stay_current_portrait_rounded,
    title: 'Prop your device up',
    body:
        'Stand your phone or laptop on a steady surface at about waist '
        'height, with the camera facing the space where you will exercise. '
        'Do not hold it: you will need both hands free.',
  ),
  SessionTip(
    icon: Icons.directions_walk_rounded,
    title: 'Step back',
    body:
        'Step back until the parts of your body the exercise needs are in '
        'the picture, usually 2 to 3 metres from the camera. A bright room, '
        'with the light in front of you, works best.',
  ),
  SessionTip(
    icon: Icons.play_circle_outline_rounded,
    title: 'The session starts by itself',
    body:
        'The camera check tells you what to fix. Once everything is right '
        'and you hold still for a moment, the session starts on its own and '
        'your repetitions are counted. You do not need to touch the screen; '
        'the coach reads the guidance aloud.',
  ),
  SessionTip(
    icon: Icons.palette_outlined,
    title: 'What the colours mean',
    body: 'After each repetition you see one of these:',
    showsColours: true,
  ),
  SessionTip(
    icon: Icons.pause_circle_outline_rounded,
    title: 'What a pause is',
    body:
        'If a repetition could hurt you, the session pauses and nothing is '
        'counted. Read the message, tick "I understand" and confirm. After '
        'a short countdown, step back into view and carry on. You can also '
        'pause yourself at any time with the Pause button.',
  ),
  SessionTip(
    icon: Icons.flag_outlined,
    title: 'How to end',
    body:
        'Press End Session whenever you want to stop. After your last set, '
        'press Finish Session to see your summary.',
  ),
];

/// The tips, one at a time. [onSkip] is offered until the last tip; leave
/// it out where skipping makes no sense (read again from Help).
class SessionTips extends StatefulWidget {
  const SessionTips({
    super.key,
    required this.onDone,
    required this.doneLabel,
    this.onSkip,
  });

  final VoidCallback onDone;
  final String doneLabel;
  final VoidCallback? onSkip;

  @override
  State<SessionTips> createState() => _SessionTipsState();
}

class _SessionTipsState extends State<SessionTips> {
  int _index = 0;

  @override
  Widget build(BuildContext context) {
    final tip = sessionTips[_index];
    final last = _index == sessionTips.length - 1;
    return Column(
      key: const Key('session-tips'),
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          children: [
            Expanded(
              child: Text(
                'Tip ${_index + 1} of ${sessionTips.length}',
                key: const Key('tips-step'),
                style: AppTheme.labelBold.copyWith(color: AppColors.textMuted),
              ),
            ),
            if (widget.onSkip != null && !last)
              TextButton(
                key: const Key('tips-skip'),
                onPressed: widget.onSkip,
                child: const Text('Skip tips'),
              ),
          ],
        ),
        const SizedBox(height: 16),
        Semantics(
          liveRegion: true,
          child: Column(
            key: ValueKey('tip-$_index'),
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Container(
                width: 56,
                height: 56,
                decoration: BoxDecoration(
                  color: AppColors.primaryTint,
                  borderRadius: BorderRadius.circular(16),
                ),
                child: Icon(tip.icon, color: AppColors.primary, size: 30),
              ),
              const SizedBox(height: 16),
              Text(
                tip.title,
                key: const Key('tip-title'),
                style: AppTheme.headingMedium,
              ),
              const SizedBox(height: 8),
              Text(tip.body, style: AppTheme.bodyMedium),
              if (tip.showsColours) ...[
                const SizedBox(height: 12),
                const _Colour(
                  colour: AppColors.severityGreen,
                  name: 'Green',
                  meaning: 'a good repetition.',
                ),
                const _Colour(
                  colour: AppColors.severityInfo,
                  name: 'Blue',
                  meaning: 'a small thing to refine. Keep going.',
                ),
                const _Colour(
                  colour: AppColors.severityAmber,
                  name: 'Amber',
                  meaning: 'something to correct on the next repetition.',
                ),
                const _Colour(
                  colour: AppColors.severityRed,
                  name: 'Red',
                  meaning: 'stop. The session pauses for your safety.',
                ),
              ],
            ],
          ),
        ),
        const SizedBox(height: 20),
        _Dots(count: sessionTips.length, current: _index),
        const SizedBox(height: 20),
        Wrap(
          alignment: WrapAlignment.end,
          spacing: 12,
          runSpacing: 12,
          children: [
            if (_index > 0)
              SecondaryButton(
                key: const Key('tips-back'),
                label: 'Back',
                onPressed: () => setState(() => _index--),
              ),
            if (last)
              PrimaryButton(
                buttonKey: const Key('tips-done'),
                label: widget.doneLabel,
                onPressed: widget.onDone,
              )
            else
              PrimaryButton(
                buttonKey: const Key('tips-next'),
                label: 'Next',
                trailingIcon: Icons.arrow_forward_rounded,
                onPressed: () => setState(() => _index++),
              ),
          ],
        ),
      ],
    );
  }
}

class _Colour extends StatelessWidget {
  const _Colour({
    required this.colour,
    required this.name,
    required this.meaning,
  });

  final Color colour;
  final String name;
  final String meaning;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.only(top: 8),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Container(
            margin: const EdgeInsets.only(top: 3),
            width: 14,
            height: 14,
            decoration: BoxDecoration(color: colour, shape: BoxShape.circle),
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Text.rich(
              TextSpan(
                children: [
                  TextSpan(
                    text: '$name: ',
                    style: const TextStyle(fontWeight: FontWeight.w700),
                  ),
                  TextSpan(text: meaning),
                ],
              ),
              style: AppTheme.bodyMedium,
            ),
          ),
        ],
      ),
    );
  }
}

class _Dots extends StatelessWidget {
  const _Dots({required this.count, required this.current});

  final int count;
  final int current;

  @override
  Widget build(BuildContext context) {
    return ExcludeSemantics(
      child: Row(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          for (var i = 0; i < count; i++)
            AnimatedContainer(
              duration: const Duration(milliseconds: 200),
              margin: const EdgeInsets.symmetric(horizontal: 3),
              width: i == current ? 18 : 7,
              height: 7,
              decoration: BoxDecoration(
                color: i == current ? AppColors.primary : AppColors.border,
                borderRadius: BorderRadius.circular(4),
              ),
            ),
        ],
      ),
    );
  }
}

/// Opens a session: the first time a patient does so on this device they
/// see the tips first, and the camera does not start until they have read
/// or skipped them. Every later time they go straight to the camera check.
class SessionEntry extends ConsumerStatefulWidget {
  const SessionEntry({super.key, required this.itemId});

  final String itemId;

  @override
  ConsumerState<SessionEntry> createState() => _SessionEntryState();
}

class _SessionEntryState extends ConsumerState<SessionEntry> {
  /// Null while it is being looked up.
  bool? _showTips;
  String? _userId;

  @override
  void initState() {
    super.initState();
    _userId = ref.read(currentUserProvider)?.account.id;
    final userId = _userId;
    if (userId == null) {
      _showTips = false;
      return;
    }
    final seen = ref.read(sessionTipsStoreProvider).seen(userId);
    if (seen is bool) {
      _showTips = !seen;
    } else {
      seen.then((seen) {
        if (mounted) setState(() => _showTips = !seen);
      });
    }
  }

  void _done() {
    final userId = _userId;
    if (userId != null) ref.read(sessionTipsStoreProvider).markSeen(userId);
    setState(() => _showTips = false);
  }

  @override
  Widget build(BuildContext context) {
    return switch (_showTips) {
      false => SessionScreen(itemId: widget.itemId),
      null => const Scaffold(
        backgroundColor: AppColors.background,
        body: Center(child: CircularProgressIndicator()),
      ),
      true => Scaffold(
        backgroundColor: AppColors.background,
        body: BackTo(
          onBack: () => context.go('/patient/plan'),
          child: SafeArea(
            child: Center(
              child: SingleChildScrollView(
                padding: const EdgeInsets.all(20),
                child: ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 560),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Align(
                        alignment: Alignment.centerLeft,
                        child: TextButton.icon(
                          key: const Key('tips-leave'),
                          onPressed: () => context.go('/patient/plan'),
                          icon: const Icon(Icons.arrow_back_rounded, size: 18),
                          label: const Text('Back to my plan'),
                        ),
                      ),
                      const SizedBox(height: 8),
                      Text(
                        'Getting ready for your first session',
                        style: AppTheme.headingLarge,
                      ),
                      const SizedBox(height: 16),
                      Container(
                        padding: const EdgeInsets.all(24),
                        decoration: BoxDecoration(
                          color: AppColors.surface,
                          borderRadius: BorderRadius.circular(20),
                          border: Border.all(color: AppColors.border),
                        ),
                        child: SessionTips(
                          doneLabel: 'Start camera check',
                          onDone: _done,
                          onSkip: _done,
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    };
  }
}

/// The same tips, read again from Help.
Future<void> showSessionTips(BuildContext context) => showDialog<void>(
  context: context,
  builder: (context) => Dialog(
    insetPadding: const EdgeInsets.all(16),
    child: ConstrainedBox(
      constraints: const BoxConstraints(maxWidth: 560),
      child: SingleChildScrollView(
        padding: const EdgeInsets.all(24),
        child: SessionTips(
          doneLabel: 'Close',
          onDone: () => Navigator.of(context).pop(),
        ),
      ),
    ),
  ),
);
