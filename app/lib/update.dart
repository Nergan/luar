import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:http/http.dart' as http;
import 'package:package_info_plus/package_info_plus.dart';
import 'package:path_provider/path_provider.dart';

import 'format.dart';

class ReleaseUpdate {
  const ReleaseUpdate({required this.version, required this.url, required this.name});
  final String version;
  final String url;
  final String name;
}

const _install = MethodChannel('net.nargan.luar/install');

Future<ReleaseUpdate?> lookForUpdate() async {
  final info = await PackageInfo.fromPlatform();
  final response = await http.get(
    Uri.parse('https://api.github.com/repos/Nergan/luar/releases/latest'),
    headers: const {'User-Agent': 'luar', 'Accept': 'application/vnd.github+json'},
  );
  if (response.statusCode != 200) return null;
  final body = jsonDecode(response.body);
  if (body is! Map) return null;
  final tag = body['tag_name'] as String? ?? '';
  if (!newerVersion(info.version, tag)) return null;
  final assets = body['assets'];
  if (assets is! List) return null;
  for (final asset in assets) {
    if (asset is! Map) continue;
    final name = asset['name'] as String? ?? '';
    final url = asset['browser_download_url'] as String? ?? '';
    if (name.endsWith('.apk') && url.isNotEmpty) {
      return ReleaseUpdate(version: tag, url: url, name: name);
    }
  }
  return null;
}

Future<void> downloadAndInstall(ReleaseUpdate update, void Function(double) onProgress) async {
  final dir = await getTemporaryDirectory();
  final file = File('${dir.path}/${update.name}');
  final client = http.Client();
  try {
    final request = http.Request('GET', Uri.parse(update.url));
    request.headers['User-Agent'] = 'luar';
    final response = await client.send(request);
    if (response.statusCode != 200) {
      throw StateError('GitHub did not hand over the new Luar package.');
    }
    final sink = file.openWrite();
    var got = 0;
    final total = response.contentLength ?? 0;
    await for (final chunk in response.stream) {
      sink.add(chunk);
      got += chunk.length;
      if (total > 0) onProgress(got / total);
    }
    await sink.close();
  } finally {
    client.close();
  }
  // The installer reads this file after the intent returns. Deleting it here
  // makes Android report that the package file is missing.
  await _install.invokeMethod<void>('install', {'path': file.path});
}

Future<bool> anotherLuarWindow() async {
  if (!Platform.isAndroid) return false;
  try {
    final value = await _install.invokeMethod<bool>('otherWindow');
    return value == true;
  } catch (_) {
    return false;
  }
}

Future<void> closeThisWindow() async {
  if (!Platform.isAndroid) return;
  try {
    await _install.invokeMethod<void>('close');
  } catch (_) {}
}

Future<int> androidSdk() async {
  if (!Platform.isAndroid) return 0;
  try {
    final value = await _install.invokeMethod<int>('sdk');
    return value ?? 0;
  } catch (_) {
    return 0;
  }
}

Future<int> deviceFreeBytes() async {
  if (!Platform.isAndroid) return 0;
  try {
    final value = await _install.invokeMethod<int>('freeBytes');
    return value ?? 0;
  } catch (_) {
    return 0;
  }
}

/// A previous process restart is recent enough that another one would loop.
Future<bool> lockResetRecently(String root) async {
  try {
    final file = File('$root/lock_reset');
    if (!await file.exists()) return false;
    final stamp = int.tryParse((await file.readAsString()).trim()) ?? 0;
    final age = DateTime.now().millisecondsSinceEpoch - stamp;
    return age >= 0 && age < 90000;
  } catch (_) {
    return false;
  }
}

Future<void> markLockReset(String root) async {
  try {
    await File('$root/lock_reset').writeAsString('${DateTime.now().millisecondsSinceEpoch}');
  } catch (_) {}
}

/// The adapter name, without changing it. Null when this is not Android.
Future<String?> currentBluetoothName() async {
  if (!Platform.isAndroid) return null;
  try {
    return await _install.invokeMethod<String>('bluetoothName');
  } catch (_) {
    return null;
  }
}

/// Put the phone's own Bluetooth name back after the nearby screen closes.
Future<void> restoreBluetoothName(String name) async {
  if (!Platform.isAndroid || name.isEmpty) return;
  try {
    await _install.invokeMethod<String>('bluetoothName', {'name': name});
  } catch (_) {}
}

/// Drop a file lock left behind by a stuck check. Chats stay on disk.
Future<void> restartToDropLock() async {
  if (!Platform.isAndroid) return;
  try {
    await _install.invokeMethod<void>('restart');
  } catch (_) {}
}
