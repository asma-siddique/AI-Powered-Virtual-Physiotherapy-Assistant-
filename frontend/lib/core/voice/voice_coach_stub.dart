import '../device/android_app.dart';
import 'voice_coach.dart';
import 'voice_coach_android.dart';

/// Outside the browser: the phone's own speech on Android, silent elsewhere.
VoiceCoach createVoiceCoach() =>
    isAndroidApp ? const AndroidVoiceCoach() : const _SilentCoach();

class _SilentCoach implements VoiceCoach {
  const _SilentCoach();

  @override
  bool get supported => false;

  @override
  void say(
    String text, {
    Urgency urgency = Urgency.background,
    CoachTone? tone,
  }) {}

  @override
  void cue() {}

  @override
  void stop() {}
}
