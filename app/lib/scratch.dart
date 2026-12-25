import 'dart:io';

import 'package:path_provider/path_provider.dart';

/// Drops temporary copies the app no longer needs. Runs once when the app
/// opens, before a chat or an attachment is read back from cache.
///
/// One listing per cache folder. The number of leftovers is the files and
/// folders those folders already hold, not a scan of the phone.
Future<void> sweepScratch() async {
  final dirs = <Directory>[];
  try {
    dirs.add(await getTemporaryDirectory());
  } catch (_) {}
  try {
    dirs.add(await getApplicationCacheDirectory());
  } catch (_) {}
  try {
    final external = await getExternalCacheDirectories();
    if (external != null) dirs.addAll(external);
  } catch (_) {}
  try {
    final external = await getExternalStorageDirectory();
    if (external != null) {
      dirs.add(Directory('${external.path}/video_compress_next'));
    }
  } catch (_) {}
  await dropChildren(dirs);
}

/// Removes every file and folder directly inside [dirs]. The directories
/// themselves stay, because the system owns the cache folders.
Future<void> dropChildren(Iterable<Directory> dirs) async {
  final seen = <String>{};
  for (final dir in dirs) {
    final path = dir.absolute.path;
    if (!seen.add(path)) continue;
    if (!await dir.exists()) continue;
    await for (final entity in dir.list(followLinks: false)) {
      try {
        await entity.delete(recursive: true);
      } catch (_) {}
    }
  }
}
