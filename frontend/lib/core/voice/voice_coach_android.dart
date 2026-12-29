import 'package:flutter/services.dart';

import 'voice_coach.dart';

/// The phone's own speech and tones (SCRUM-246):
/// android/.../SpokenCoach.kt, the native twin of web/voice_bridge.js.
class AndroidVoiceCoach implements VoiceCoach {
  const AndroidVoiceCoach();

  static const channel = MethodChannel('physioai/voice');

  @override
  bool get supported => true;

  @override
  void say(
    String text, {
    Urgency urgency = Urgency.background,
    CoachTone? tone,
  }) => _call('say', {
    'text': text,
    'priority': urgency.index,
    'tone': tone?.name,
  });

  @override
  void cue() => _call('cue');

  @override
  void stop() => _call('stop');

  /// A phone that cannot speak must never get in the way of the session.
  void _call(String method, [Map<String, Object?>? arguments]) =>
      channel.invokeMethod<void>(method, arguments).ignore();
}
