import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:http/http.dart' as http;

import 'package:flutter_foreground_task/flutter_foreground_task.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:path_provider/path_provider.dart';

import 'bridge.dart';
import 'session.dart';

@pragma('vm:entry-point')
void luarServiceCallback() {
  FlutterForegroundTask.setTaskHandler(LuarTaskHandler());
}

class LuarTaskHandler extends TaskHandler {
  @override
  Future<void> onStart(DateTime timestamp, TaskStarter starter) async {
    if (await mailboxPaused()) {
      await FlutterForegroundTask.stopService();
      return;
    }
    await _check();
  }

  @override
  void onRepeatEvent(DateTime timestamp) {
    _check();
  }

  @override
  Future<void> onDestroy(DateTime timestamp, bool isTimeout) async {}

  @override
  void onReceiveData(Object data) {}

  @override
  void onNotificationButtonPressed(String id) {
    if (id == 'stop') {
      _turnOff();
    }
  }

  Future<void> _turnOff() async {
    final file = await _pauseMarker();
    await file.writeAsString('1');
    await FlutterForegroundTask.stopService();
  }

  @override
  void onNotificationPressed() {
    FlutterForegroundTask.launchApp();
  }

  @override
  void onNotificationDismissed() {}

  Future<void> _check() async {
    Bridge? bridge;
    try {
      final stored = await const FlutterSecureStorage().read(key: 'device_key');
      if (stored == null || stored.isEmpty) return;
      final key = Uint8List.fromList(base64Decode(stored));
      final root = (await getApplicationSupportDirectory()).path;
      bridge = Bridge.open(root, key);
      bridge.command({'op': 'sync'});
      FlutterForegroundTask.updateService(notificationText: 'Luar is active', notificationButtons: const [mailboxStopButton]);
    } catch (_) {
      FlutterForegroundTask.updateService(notificationText: 'Luar is active', notificationButtons: const [mailboxStopButton]);
    } finally {
      bridge?.close();
    }
  }
}

const mailboxStopButton = NotificationButton(id: 'stop', text: 'Turn off');

Future<File> _pauseMarker() async {
  final dir = await getApplicationSupportDirectory();
  return File('${dir.path}/mailbox_paused');
}

Future<bool> mailboxPaused() async {
  return (await _pauseMarker()).exists();
}

bool _mailboxUp(String root, Uint8List key) {
  final bridge = Bridge.open(root, key);
  try {
    return bridge.command({'op': 'health'})['up'] == true;
  } finally {
    bridge.close();
  }
}

/// One health read of the mailbox this phone is using. No pad, no chat list.
Future<bool> workerUp(Session session) async {
  try {
    final reply = session.command({'op': 'server'});
    final raw = reply['url'];
    if (raw is! String || !raw.startsWith('https://')) return false;
    final base = raw.endsWith('/') ? raw.substring(0, raw.length - 1) : raw;
    final response = await http.get(Uri.parse('$base/v1/health')).timeout(const Duration(seconds: 4));
    if (response.statusCode != 200) return false;
    final body = jsonDecode(response.body);
    return body is Map && body['ok'] == true;
  } catch (_) {
    return false;
  }
}

/// Asks the mailbox without freezing the screen. The open files stay locked on this phone, so the question runs beside them and the screen opens the files again afterwards.
Future<bool> askMailbox(Session session) async {
  final root = session.root;
  final key = session.key;
  if (root.isEmpty || key.length != 32) return false;
  session.bridge?.close();
  session.bridge = null;
  try {
    return await Isolate.run(() => _mailboxUp(root, key));
  } catch (_) {
    return false;
  } finally {
    try {
      session.bridge ??= Bridge.open(root, key);
    } catch (_) {}
  }
}

Future<void> setMailboxPaused(bool paused) async {
  final file = await _pauseMarker();
  if (paused) {
    await file.writeAsString('1');
    try {
      if (await FlutterForegroundTask.isRunningService) {
        await FlutterForegroundTask.stopService();
      }
    } catch (_) {}
    return;
  }
  if (await file.exists()) await file.delete();
  await startMailboxService();
}

void _initTask() {
  FlutterForegroundTask.init(
    androidNotificationOptions: AndroidNotificationOptions(
      channelId: 'luar_active',
      channelName: 'Luar is active',
      channelDescription: 'Luar checks the mailbox while the screen is off.',
      onlyAlertOnce: true,
    ),
    iosNotificationOptions: const IOSNotificationOptions(showNotification: false, playSound: false),
    foregroundTaskOptions: ForegroundTaskOptions(
      eventAction: ForegroundTaskEventAction.repeat(20000),
      autoRunOnBoot: true,
      autoRunOnMyPackageReplaced: true,
      allowWakeLock: true,
      allowWifiLock: true,
    ),
  );
}

Future<void> startMailboxService() async {
  try {
    _initTask();
    if (await mailboxPaused()) {
      if (await FlutterForegroundTask.isRunningService) {
        await FlutterForegroundTask.stopService();
      }
      return;
    }
    await _startMailboxService();
  } catch (_) {}
}

Future<void> _startMailboxService() async {
  const buttons = [mailboxStopButton];
  if (await FlutterForegroundTask.isRunningService) {
    await FlutterForegroundTask.updateService(
      notificationTitle: 'Luar is active',
      notificationText: 'Checking the mailbox.',
      notificationButtons: buttons,
    );
    return;
  }
  await FlutterForegroundTask.startService(
    serviceId: 710,
    serviceTypes: [ForegroundServiceTypes.remoteMessaging],
    notificationTitle: 'Luar is active',
    notificationText: 'Checking the mailbox.',
    notificationButtons: buttons,
    callback: luarServiceCallback,
  );
}
