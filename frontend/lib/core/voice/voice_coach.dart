import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';

import 'voice_coach_stub.dart'
    if (dart.library.js_interop) 'voice_coach_web.dart'
    as platform;

/// A short sound played before a line, so the patient knows what kind of
/// thing they are about to hear without looking at the screen.
enum CoachTone {
  /// Two short beeps: something to correct, carry on.
  amber,

  /// An alarm: stop.
  red,

  /// A rising chime: a set or the session is complete.
  done,
}

/// How important a spoken line is. A more important line cuts off a less
/// important one; otherwise a line waits its turn.
enum Urgency {
  /// Instructions and where to stand.
  background,

  /// A repetition's count and correction.
  repetition,

  /// The safety stop.
  urgent,
}

/// Reads guidance aloud and sounds alert tones during a session, so a
/// patient standing back from the screen does not have to read it. It only
/// ever says what the app already shows; it decides nothing.
abstract class VoiceCoach {
  /// False where the device cannot speak; nothing is said there.
  bool get supported;

  /// Says [text], after [tone] when one is given.
  void say(
    String text, {
    Urgency urgency = Urgency.background,
    CoachTone? tone,
  });

  /// A short tick the moment a repetition is counted (SCRUM-207). It does
  /// not wait for, interrupt or delay anything being said.
  void cue();

  /// Stops talking at once and forgets anything waiting to be said.
  void stop();
}

final voiceCoachProvider = Provider<VoiceCoach>(
  (ref) => platform.createVoiceCoach(),
);

/// Where the patient's choice to switch the coach off is kept, so it is
/// remembered the next time the app is opened (SCRUM-207, SCRUM-246).
abstract class VoiceMuteStore {
  /// The saved choice; false when there is none or it cannot be read.
  Future<bool> read();

  Future<void> write(bool muted);
}

/// Keeps the choice in the device's own storage (the same storage as the
/// sign-in tokens). A device that cannot store it just forgets it.
class SecureVoiceMuteStore implements VoiceMuteStore {
  SecureVoiceMuteStore([this._storage = const FlutterSecureStorage()]);

  static const _key = 'physioai.voice_muted';
  final FlutterSecureStorage _storage;

  @override
  Future<bool> read() async {
    try {
      return await _storage.read(key: _key) == 'true';
    } catch (_) {
      return false;
    }
  }

  @override
  Future<void> write(bool muted) async {
    try {
      await _storage.write(key: _key, value: '$muted');
    } catch (_) {
      // Not remembered, but still switched for as long as the app is open.
    }
  }
}

/// Keeps the choice only while the app is open; for tests.
class InMemoryVoiceMuteStore implements VoiceMuteStore {
  InMemoryVoiceMuteStore([this.muted = false]);

  bool muted;

  @override
  Future<bool> read() async => muted;

  @override
  Future<void> write(bool muted) async => this.muted = muted;
}

final voiceMuteStoreProvider = Provider<VoiceMuteStore>(
  (ref) => SecureVoiceMuteStore(),
);

/// Whether the patient has switched the spoken coach and the repetition
/// tick off. Starts from the saved choice and saves every change.
class VoiceMuted extends StateNotifier<bool> {
  VoiceMuted(this._store) : super(false) {
    _load();
  }

  final VoiceMuteStore _store;

  /// Set once the patient has chosen in this run of the app, so a slow read
  /// of the saved choice cannot undo it.
  bool _chosen = false;

  Future<void> _load() async {
    final saved = await _store.read();
    if (mounted && !_chosen) state = saved;
  }

  void set(bool muted) {
    _chosen = true;
    state = muted;
    _store.write(muted);
  }
}

final voiceMutedProvider = StateNotifierProvider<VoiceMuted, bool>(
  (ref) => VoiceMuted(ref.watch(voiceMuteStoreProvider)),
);
