import 'package:flutter/widgets.dart';

import '../../../core/device/android_app.dart';
import 'pose_models.dart';
import 'pose_source.dart';
import 'pose_source_android.dart';

/// Used where the browser camera bridge does not exist: the phone's own
/// camera on Android. iOS is not built yet, and tests bring their own.
PoseSource createPoseSource() =>
    isAndroidApp ? AndroidPoseSource() : _UnsupportedPoseSource();

class _UnsupportedPoseSource implements PoseSource {
  @override
  double get aspectRatio => 4 / 3;

  @override
  Stream<PoseFrame> get frames => const Stream.empty();

  @override
  Widget preview() => const SizedBox.shrink();

  @override
  Future<void> start() async =>
      throw const CameraException(CameraProblem.unsupported);

  @override
  Future<void> stop() async {}
}
