import 'dart:io';

import 'package:path_provider/path_provider.dart';

Future<File> _uiMarker() async {
  final dir = await getApplicationSupportDirectory();
  return File('${dir.path}/ui_foreground');
}

/// The open screen owns the chat files. The background check leaves them alone.
Future<void> markUiForeground(bool on) async {
  final file = await _uiMarker();
  if (on) {
    await file.writeAsString('1');
    return;
  }
  if (await file.exists()) await file.delete();
}

Future<bool> uiHoldsMailbox() async {
  return (await _uiMarker()).exists();
}
