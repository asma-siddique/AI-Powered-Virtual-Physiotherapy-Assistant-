import '../device/android_app.dart';
import 'device_files_android.dart';
import 'file_picker.dart';

/// Outside the browser: Android's own file screen; nothing elsewhere yet.
Future<PickedTextFile?> pickTextFile(String accept) =>
    isAndroidApp ? pickOnAndroid() : throw const FilePickingUnsupported();
