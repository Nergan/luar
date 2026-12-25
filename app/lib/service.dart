import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:http/http.dart' as http;

import 'package:flutter_foreground_task/flutter_foreground_task.dart';
import 'package:path_provider/path_provider.dart';

import 'bridge.dart';
import 'mailbox_mark.dart';
import 'session.dart';

@pragma('vm:entry-point')
void luarServiceCallback() {
  FlutterForegroundTask.setTaskHandler(LuarTaskHandler());
}

class LuarTaskHandler extends TaskHandler {
  String? _keyB64;
  bool _checking = false;

  @override
  Future<void> onStart(DateTime timestamp, TaskStarter starter) async {
    if (await mailboxPaused()) {
      await FlutterForegroundTask.stopService();
    }
  }

  @override
  void onRepeatEvent(DateTime timestamp) {
    unawaited(_check());
  }

  @override
  Future<void> onDestroy(DateTime timestamp, bool isTimeout) async {}

  @override
  void onReceiveData(Object data) {
    if (data is String && data.isNotEmpty) {
      _keyB64 = data;
      unawaited(_check());
    }
  }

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
    if (_checking) return;
    final encoded = _keyB64;
    if (encoded == null) return;
    _checking = true;
    Bridge? bridge;
    try {
      if (await mailboxPaused()) {
        await FlutterForegroundTask.stopService();
        return;
      }
      if (await uiHoldsMailbox()) return;
      final key = Uint8List.fromList(base64Decode(encoded));
      if (key.length != 32) return;
      final root = (await getApplicationSupportDirectory()).path;
      bridge = Bridge.open(root, key);
      bridge.commandSync({'op': 'sync', 'wait_ms': 6000});
      FlutterForegroundTask.updateService(notificationText: 'luar is active', notificationButtons: const [mailboxStopButton]);
    } catch (_) {
      FlutterForegroundTask.updateService(notificationText: 'luar is active', notificationButtons: const [mailboxStopButton]);
    } finally {
      bridge?.close();
      _checking = false;
    }
  }
}

const mailboxStopButton = NotificationButton(id: 'stop', text: 'turn off');

Future<File> _pauseMarker() async {
  final dir = await getApplicationSupportDirectory();
  return File('${dir.path}/mailbox_paused');
}

Future<bool> mailboxPaused() async {
  return (await _pauseMarker()).exists();
}

/// One health read of the mailbox this phone is using. No pad, no chat list.
Future<bool> workerUp(Session session) async {
  try {
    final reply = await session.command({'op': 'server'});
    final raw = reply['url'];
    if (raw is! String || !raw.startsWith('https://')) return false;
    final base = raw.endsWith('/') ? raw.substring(0, raw.length - 1) : raw;
    final response = await http.get(Uri.parse('$base/v1/health')).timeout(const Duration(seconds: 10));
    if (response.statusCode != 200) return false;
    final body = jsonDecode(response.body);
    return body is Map && body['ok'] == true;
  } catch (_) {
    return false;
  }
}

/// One mailbox check through the files this phone already has open.
Future<bool> askMailbox(Session session) async {
  try {
    final reply = await session.command({'op': 'health'});
    return reply['up'] == true;
  } catch (_) {
    return false;
  }
}

Future<void> shareMailboxKey(Uint8List key) async {
  if (key.length != 32) return;
  final encoded = base64Encode(key);
  for (var attempt = 0; attempt < 3; attempt++) {
    try {
      if (await FlutterForegroundTask.isRunningService) {
        FlutterForegroundTask.sendDataToTask(encoded);
      }
    } catch (_) {}
    if (attempt < 2) await Future<void>.delayed(const Duration(milliseconds: 400));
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
      channelName: 'luar is active',
      channelDescription: 'luar checks the mailbox while the screen is off.',
      onlyAlertOnce: true,
    ),
    iosNotificationOptions: const IOSNotificationOptions(showNotification: false, playSound: false),
    foregroundTaskOptions: ForegroundTaskOptions(
      eventAction: ForegroundTaskEventAction.repeat(2000),
      autoRunOnBoot: true,
      autoRunOnMyPackageReplaced: true,
      allowWakeLock: true,
      allowWifiLock: true,
    ),
  );
}

Future<void> stopMailboxService() async {
  try {
    if (await FlutterForegroundTask.isRunningService) {
      await FlutterForegroundTask.stopService();
    }
  } catch (_) {}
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
      notificationTitle: 'luar is active',
      notificationText: 'checking the mailbox.',
      notificationButtons: buttons,
    );
    return;
  }
  await FlutterForegroundTask.startService(
    serviceId: 710,
    serviceTypes: [ForegroundServiceTypes.remoteMessaging],
    notificationTitle: 'luar is active',
    notificationText: 'checking the mailbox.',
    notificationButtons: buttons,
    callback: luarServiceCallback,
  );
}
