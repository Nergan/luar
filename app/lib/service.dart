import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_foreground_task/flutter_foreground_task.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:path_provider/path_provider.dart';

import 'bridge.dart';

@pragma('vm:entry-point')
void luarServiceCallback() {
  FlutterForegroundTask.setTaskHandler(LuarTaskHandler());
}

class LuarTaskHandler extends TaskHandler {
  @override
  Future<void> onStart(DateTime timestamp, TaskStarter starter) async {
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
  void onNotificationButtonPressed(String id) {}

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
      FlutterForegroundTask.updateService(notificationText: 'Luar is active');
    } catch (_) {
      FlutterForegroundTask.updateService(notificationText: 'Luar is active');
    } finally {
      bridge?.close();
    }
  }
}

Future<void> startMailboxService() async {
  try {
    await _startMailboxService();
  } catch (_) {}
}

Future<void> _startMailboxService() async {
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
  if (await FlutterForegroundTask.isRunningService) return;
  await FlutterForegroundTask.startService(
    serviceId: 710,
    serviceTypes: [ForegroundServiceTypes.remoteMessaging],
    notificationTitle: 'Luar is active',
    notificationText: 'Checking the mailbox.',
    callback: luarServiceCallback,
  );
}
