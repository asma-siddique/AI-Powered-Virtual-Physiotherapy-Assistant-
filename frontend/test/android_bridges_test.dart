// What the app says to Android and makes of its answers. The other side is
// the Kotlin code in android/app; integration_test/ runs the two together.
import 'dart:async';
import 'dart:typed_data';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:physioai/core/alerts/desktop_alerts.dart';
import 'package:physioai/core/alerts/phone_alerts_android.dart';
import 'package:physioai/core/files/device_files_android.dart';
import 'package:physioai/core/files/file_picker.dart';
import 'package:physioai/core/files/file_saver.dart';
import 'package:physioai/core/voice/voice_coach.dart';
import 'package:physioai/core/voice/voice_coach_android.dart';
import 'package:physioai/features/session/pose/pose_models.dart';
import 'package:physioai/features/session/pose/pose_source.dart';
import 'package:physioai/features/session/pose/pose_source_android.dart';

final _messenger =
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;

/// Answers a channel's calls and keeps them.
List<MethodCall> answer(
  MethodChannel channel,
  FutureOr<Object?> Function(MethodCall call) reply,
) {
  final calls = <MethodCall>[];
  _messenger.setMockMethodCallHandler(channel, (call) async {
    calls.add(call);
    return reply(call);
  });
  addTearDown(() => _messenger.setMockMethodCallHandler(channel, null));
  return calls;
}

/// One frame with nobody in it, as PoseCamera.kt packs it.
Float32List emptyFrame(double timeMs, {double detectMs = 20}) =>
    Float32List.fromList([0.5, timeMs, detectMs, 0]);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('The camera', () {
    late MockStreamHandlerEventSink phone;

    void listenForFrames() {
      _messenger.setMockStreamHandler(
        AndroidPoseSource.events,
        MockStreamHandler.inline(onListen: (_, events) => phone = events),
      );
      addTearDown(
        () => _messenger.setMockStreamHandler(AndroidPoseSource.events, null),
      );
    }

    test('gives frames and the shape of the picture', () async {
      listenForFrames();
      answer(
        AndroidPoseSource.methods,
        (call) =>
            call.method == 'start' ? {'outcome': 'ok', 'aspect': 0.75} : null,
      );
      final source = AndroidPoseSource();
      await source.start();
      expect(source.aspectRatio, 0.75);

      final frames = <PoseFrame>[];
      source.frames.listen(frames.add);
      phone.success([emptyFrame(40), 0.75]);
      // The phone is turned on its side.
      phone.success([emptyFrame(80), 4 / 3]);
      await pumpEventQueue();

      expect(frames.map((frame) => frame.timeMs), [40, 80]);
      expect(source.aspectRatio, closeTo(4 / 3, 1e-9));
      await source.stop();
    });

    test('can be started again after it was stopped', () async {
      listenForFrames();
      final calls = answer(
        AndroidPoseSource.methods,
        (call) =>
            call.method == 'start' ? {'outcome': 'ok', 'aspect': 0.75} : null,
      );
      final source = AndroidPoseSource();
      final frames = <PoseFrame>[];
      source.frames.listen(frames.add);
      await source.start();
      await source.stop();
      await source.start();
      phone.success([emptyFrame(40), 0.75]);
      await pumpEventQueue();

      expect(calls.map((call) => call.method), ['start', 'stop', 'start']);
      expect(frames, hasLength(1));
      await source.stop();
    });

    for (final (outcome, problem) in [
      ('permission_denied', CameraProblem.permissionDenied),
      ('no_camera', CameraProblem.noCamera),
      ('failed', CameraProblem.failed),
    ]) {
      test('says why it could not start: $outcome', () async {
        listenForFrames();
        answer(AndroidPoseSource.methods, (_) => {'outcome': outcome});
        await expectLater(
          AndroidPoseSource().start(),
          throwsA(
            isA<CameraException>().having((e) => e.problem, 'problem', problem),
          ),
        );
      });
    }

    test('tracks in a lighter mode on a slow phone', () async {
      listenForFrames();
      final calls = answer(
        AndroidPoseSource.methods,
        (call) =>
            call.method == 'start' ? {'outcome': 'ok', 'aspect': 0.75} : null,
      );
      final source = AndroidPoseSource();
      await source.start();
      // 5 frames a second.
      for (var t = 0.0; t < 6000; t += 200) {
        phone.success([emptyFrame(t, detectMs: 190), 0.75]);
      }
      await pumpEventQueue();

      final mode = calls.firstWhere((call) => call.method == 'setMode');
      expect(mode.arguments, {'level': 1, 'detectWidth': 320, 'minGapMs': 0});
      // Kotlin reads it as a Double; an Int would be refused.
      expect((mode.arguments as Map)['minGapMs'], isA<double>());
      await source.stop();
    });

    test('a refusal is explained in the words of a phone', () {
      const refused = CameraException(CameraProblem.permissionDenied);
      expect(refused.helpOn(androidApp: true), contains('Permissions'));
      expect(refused.helpOn(androidApp: true), isNot(contains('browser')));
      expect(refused.helpOn(androidApp: false), contains('browser'));
    });
  });

  test('the spoken coach passes on the line, its urgency and tone', () async {
    final calls = answer(AndroidVoiceCoach.channel, (_) => null);
    const AndroidVoiceCoach()
      ..say('Stop.', urgency: Urgency.values.last, tone: CoachTone.red)
      ..cue()
      ..stop();
    await pumpEventQueue();

    expect(calls.map((call) => call.method), ['say', 'cue', 'stop']);
    expect(calls.first.arguments, {
      'text': 'Stop.',
      'priority': Urgency.values.length - 1,
      'tone': 'red',
    });
  });

  group('Files', () {
    final bytes = Uint8List.fromList([1, 2, 3]);
    Future<void> save() =>
        saveOnAndroid(bytes, 'report.pdf', 'application/pdf');

    test('are saved where the person chooses', () async {
      final calls = answer(deviceFilesChannel, (_) => true);
      await save();
      expect(calls.single.arguments, {
        'bytes': bytes,
        'filename': 'report.pdf',
        'mimeType': 'application/pdf',
      });
    });

    test('closing the file screen is not a save', () async {
      answer(deviceFilesChannel, (_) => false);
      await expectLater(save(), throwsA(isA<FileSavingCancelled>()));
    });

    test('a place that cannot be written to is reported', () async {
      answer(
        deviceFilesChannel,
        (_) => throw PlatformException(code: 'failed'),
      );
      await expectLater(save(), throwsA(isA<FileSavingFailed>()));
    });

    test('are read as text, unless too large or none was picked', () async {
      Object? picked = {'name': 'model.json', 'text': '{}'};
      answer(deviceFilesChannel, (_) => picked);
      final file = await pickOnAndroid();
      expect((file!.name, file.text), ('model.json', '{}'));

      picked = {'name': 'huge.json', 'text': null};
      await expectLater(pickOnAndroid(), throwsA(isA<PickedFileTooLarge>()));

      picked = null;
      expect(await pickOnAndroid(), isNull);
    });
  });

  group('Phone alerts', () {
    test('ask for permission and remember the answer', () async {
      answer(
        AndroidAlerts.channel,
        (call) => switch (call.method) {
          'permission' => 'default',
          'request' => 'granted',
          _ => null,
        },
      );
      final alerts = AndroidAlerts();
      await pumpEventQueue();
      expect(alerts.permission, AlertPermission.undecided);

      expect(await alerts.request(), AlertPermission.granted);
      expect(alerts.permission, AlertPermission.granted);
    });

    test('a tap opens its page, also when it started the app', () async {
      String? waiting = '/patient/plan';
      answer(AndroidAlerts.channel, (call) {
        if (call.method != 'takeLink') return 'granted';
        final link = waiting;
        waiting = null;
        return link;
      });
      final opened = <String?>[];
      AndroidAlerts().onOpen = opened.add;
      await pumpEventQueue();
      expect(opened, ['/patient/plan']);

      waiting = '/patient/progress';
      await _messenger.handlePlatformMessage(
        AndroidAlerts.channel.name,
        AndroidAlerts.channel.codec.encodeMethodCall(
          const MethodCall('opened'),
        ),
        (_) {},
      );
      await pumpEventQueue();
      expect(opened, ['/patient/plan', '/patient/progress']);
    });
  });
}
