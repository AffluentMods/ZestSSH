import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/foundation.dart';
import 'package:zestssh/utils/platform_utils.dart' show isMobilePlatform;

/// A test's stand-in for [isMobilePlatform] in [savePickedBytes]: true saves
/// as an Android tablet or an iPad does.
@visibleForTesting
bool? debugSavePickedBytesMobile;

/// Asks where to save [bytes] (the OS save dialog) and saves them there.
/// On a computer the dialog answers with a path and the file is written to
/// it; on Android and iOS the picker takes the bytes and writes the file
/// itself (it refuses to open without them), so nothing is written again.
/// The saved path, or null when the person cancelled. Throws when it could
/// not be saved.
Future<String?> savePickedBytes(
  Uint8List bytes, {
  required String dialogTitle,
  required String fileName,
  String? initialDirectory,
  FileType type = FileType.any,
  List<String>? allowedExtensions,
}) async {
  final mobile = debugSavePickedBytesMobile ?? isMobilePlatform;
  final path = await FilePicker.platform.saveFile(
    dialogTitle: dialogTitle,
    fileName: fileName,
    initialDirectory: mobile ? null : initialDirectory,
    type: type,
    allowedExtensions: allowedExtensions,
    bytes: mobile ? bytes : null,
    lockParentWindow: true,
  );
  if (path == null) return null;
  if (!mobile) await File(path).writeAsBytes(bytes, flush: true);
  return path;
}
