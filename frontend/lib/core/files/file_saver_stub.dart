import 'dart:typed_data';

import '../device/android_app.dart';
import 'device_files_android.dart';
import 'file_saver.dart';

/// Outside the browser: Android's own file screen; nothing elsewhere yet.
Future<void> saveFile(Uint8List bytes, String filename, String mimeType) =>
    isAndroidApp
    ? saveOnAndroid(bytes, filename, mimeType)
    : throw const FileSavingUnsupported();
