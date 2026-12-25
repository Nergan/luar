import 'dart:io';

import 'package:path_provider/path_provider.dart';

/// Drops temporary copies the app no longer needs: picked audio, probes,
/// circle clips, fitted audio, and downloaded update packages.
Future<void> sweepScratch() async {
  final dirs = <Directory>[];
  try {
    dirs.add(await getTemporaryDirectory());
  } catch (_) {}
  try {
    final external = await getExternalStorageDirectory();
    if (external != null) {
      dirs.add(Directory('${external.path}/video_compress_next'));
    }
  } catch (_) {}
  for (final dir in dirs) {
    if (!await dir.exists()) continue;
    await for (final entity in dir.list(followLinks: false)) {
      if (entity is! File) continue;
      final name = entity.uri.pathSegments.isEmpty ? '' : entity.uri.pathSegments.last.toLowerCase();
      final drop = name.endsWith('.apk') ||
          name.startsWith('picked-') ||
          name.startsWith('probe-') ||
          name.startsWith('circle-') ||
          name.startsWith('audio-in-') ||
          name.startsWith('audio-fit-') ||
          name.startsWith('vid_') ||
          RegExp(r'^[0-9a-f]{16,}\.').hasMatch(name) ||
          dir.path.endsWith('video_compress_next');
      if (!drop) continue;
      try {
        await entity.delete();
      } catch (_) {}
    }
  }
}
