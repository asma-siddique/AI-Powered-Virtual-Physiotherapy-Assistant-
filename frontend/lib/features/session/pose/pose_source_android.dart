import 'dart:async';
import 'dart:typed_data';

import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';

import 'pose_models.dart';
import 'pose_modes.dart';
import 'pose_source.dart';

/// The phone's own camera and pose tracker (SCRUM-169, SCRUM-170):
/// android/.../PoseCamera.kt, the native twin of web/pose_bridge.js. Both
/// run the same pose model and send the same numbers.
class AndroidPoseSource implements PoseSource {
  static const viewType = 'physioai/camera';
  static const methods = MethodChannel('physioai/pose');
  static const events = EventChannel('physioai/pose/frames');

  final _frames = StreamController<PoseFrame>.broadcast();
  StreamSubscription<dynamic>? _arriving;
  double _aspect = 4 / 3;

  /// Goes up with every start and stop, so a start that was overtaken knows
  /// not to carry on.
  int _generation = 0;

  /// Steps the tracker down on a slow phone and back up when it can
  /// (SCRUM-344). A new one for every start.
  var _modes = PoseModeController();

  /// Changes when the phone is turned; it always belongs to the newest frame.
  @override
  double get aspectRatio => _aspect;

  @override
  Stream<PoseFrame> get frames => _frames.stream;

  @override
  Future<void> start() async {
    final mine = ++_generation;
    _modes = PoseModeController();
    await _arriving?.cancel();
    if (mine != _generation) return;
    _arriving = events.receiveBroadcastStream().listen(
      _onFrame,
      onError: (_) {},
    );
    final Map<String, Object?>? answer;
    try {
      answer = await methods.invokeMapMethod<String, Object?>('start');
    } on PlatformException {
      throw const CameraException(CameraProblem.failed);
    } on MissingPluginException {
      throw const CameraException(CameraProblem.failed);
    }
    // Switched off, or started again, while the camera was still opening.
    if (mine != _generation) return;
    switch (answer?['outcome']) {
      case 'ok':
        _setAspect(answer?['aspect']);
      case 'cancelled':
        break;
      case 'permission_denied':
        throw const CameraException(CameraProblem.permissionDenied);
      case 'no_camera':
        throw const CameraException(CameraProblem.noCamera);
      default:
        throw const CameraException(CameraProblem.failed);
    }
  }

  void _setAspect(Object? aspect) {
    if (aspect is double && aspect.isFinite && aspect > 0) _aspect = aspect;
  }

  /// One frame: the packed numbers, and the shape of the picture they are of.
  void _onFrame(dynamic event) {
    if (_frames.isClosed || event is! List || event.length != 2) return;
    final packed = event[0];
    if (packed is! Float32List) return;
    _setAspect(event[1]);
    final frame = PoseFrame.fromPacked(packed);
    final changed = _modes.add(frame);
    if (changed != null) {
      methods.invokeMethod<void>('setMode', {
        'level': changed.level,
        'detectWidth': changed.detectWidth,
        'minGapMs': changed.minGapMs,
      }).ignore();
    }
    _frames.add(frame);
  }

  @override
  Widget preview() => const AndroidView(
    viewType: viewType,
    creationParamsCodec: StandardMessageCodec(),
  );

  @override
  Future<void> stop() async {
    _generation++;
    final arriving = _arriving;
    _arriving = null;
    // The camera first and at once: nothing may come between.
    final stopping = methods.invokeMethod<void>('stop');
    try {
      await stopping;
    } on PlatformException catch (_) {
    } on MissingPluginException catch (_) {}
    await arriving?.cancel();
  }
}
