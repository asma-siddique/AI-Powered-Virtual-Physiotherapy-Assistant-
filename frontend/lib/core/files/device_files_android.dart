import 'package:flutter/services.dart';

import 'file_picker.dart';
import 'file_saver.dart';

/// android/.../DeviceFiles.kt, the native twin of web/file_bridge.js: the
/// person chooses where a file goes, or which one to open, on Android's own
/// file screen.
const deviceFilesChannel = MethodChannel('physioai/files');

Future<void> saveOnAndroid(
  Uint8List bytes,
  String filename,
  String mimeType,
) async {
  final bool? saved;
  try {
    saved = await deviceFilesChannel.invokeMethod<bool>('save', {
      'bytes': bytes,
      'filename': filename,
      'mimeType': mimeType,
    });
  } on PlatformException catch (error) {
    if (error.code == 'unsupported') throw const FileSavingUnsupported();
    throw const FileSavingFailed();
  }
  if (saved != true) throw const FileSavingCancelled();
}

Future<PickedTextFile?> pickOnAndroid() async {
  final Map<String, Object?>? picked;
  try {
    picked = await deviceFilesChannel.invokeMapMethod<String, Object?>('pick');
  } on PlatformException {
    throw const FilePickingUnsupported();
  }
  if (picked == null) return null;
  final name = picked['name'] as String? ?? 'file';
  final text = picked['text'] as String?;
  if (text == null) throw PickedFileTooLarge(name);
  return PickedTextFile(name: name, text: text);
}
