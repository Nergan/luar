import 'dart:async';
import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';

import 'package:flutter/widgets.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:path_provider/path_provider.dart';

import 'bridge.dart';
import 'mailbox_mark.dart';
import 'update.dart';

class Session extends ChangeNotifier {
  Session();

  final _storage = const FlutterSecureStorage();
  Bridge? bridge;
  String root = '';
  Uint8List key = Uint8List(0);
  bool ready = false;
  bool meeting = false;
  String bootError = '';
  Future<Map<String, dynamic>>? _syncing;

  Future<void> boot() async {
    try {
      final dir = await getApplicationSupportDirectory().timeout(const Duration(seconds: 8));
      root = dir.path;
      key = await _deviceKey().timeout(const Duration(seconds: 8));
      try {
        await _storage.delete(key: 'pin_hash').timeout(const Duration(seconds: 8));
      } catch (_) {}
      await markUiForeground(true);
      final last = await _takeLock();
      if (last.isEmpty || last == 'window') return;
      await _stuck(last);
    } on TimeoutException {
      bootError = 'luar could not open its private files.';
    } catch (_) {
      bootError = 'luar could not open its private files.';
    }
    notifyListeners();
  }

  Future<Uint8List> _deviceKey() async {
    final existing = await _storage.read(key: 'device_key');
    if (existing != null && existing.isNotEmpty) {
      final bytes = base64Decode(existing);
      if (bytes.length == 32) return Uint8List.fromList(bytes);
    }
    final fresh = Uint8List.fromList(List<int>.generate(32, (_) => Random.secure().nextInt(256)));
    await _storage.write(key: 'device_key', value: base64Encode(fresh));
    return fresh;
  }

  Future<Map<String, dynamic>> command(Map<String, dynamic> request) {
    if (request['op'] == 'sync' && meeting) {
      return Future.value({'ok': true, 'sent': 0, 'got': 0, 'error': ''});
    }
    final current = bridge;
    if (current == null) {
      return Future.value({'ok': false, 'error': 'luar is still opening.'});
    }
    if (request['op'] == 'sync') {
      return _syncing ??= _invoke(current, request).whenComplete(() => _syncing = null);
    }
    if (request['op'] == 'recall') {
      final pending = _syncing;
      if (pending != null) {
        return pending.then((_) => _invoke(current, request));
      }
    }
    return _invoke(current, request);
  }

  Future<Map<String, dynamic>> _invoke(Bridge current, Map<String, dynamic> request) async {
    try {
      return await current.command(request);
    } catch (_) {
      return {'ok': false, 'error': 'luar could not finish that step.'};
    }
  }

  Future<void> background() async {
    if (meeting || bridge == null) return;
    final current = bridge;
    bridge = null;
    notifyListeners();
    await current?.release();
    await markUiForeground(false);
  }

  Future<void> foreground() async {
    if (bridge != null || root.isEmpty) return;
    await markUiForeground(true);
    final last = await _takeLock();
    if (last.isEmpty || last == 'window') return;
    await _stuck(last);
  }

  /// Empty when the files are open. `window` when another Luar window has them.
  Future<String> _takeLock() async {
    var last = '';
    var attempt = 0;
    while (attempt < 40) {
      attempt += 1;
      Bridge? opened;
      try {
        opened = Bridge.open(root, key);
        await opened.startWorker();
        bridge = opened;
        ready = true;
        bootError = '';
        notifyListeners();
        return '';
      } catch (error) {
        last = '$error';
        opened?.close();
        if (last.contains('already running') && await anotherLuarWindow()) {
          bootError = 'luar is already open.';
          notifyListeners();
          await closeThisWindow();
          return 'window';
        }
        await Future<void>.delayed(const Duration(milliseconds: 400));
      }
    }
    return last;
  }

  Future<void> _stuck(String last) async {
    if (last.contains('already running') && !await lockResetRecently(root)) {
      await markLockReset(root);
      await restartToDropLock();
      await Future<void>.delayed(const Duration(milliseconds: 800));
    }
    if (bridge != null) return;
    bootError = openFailure(last);
    notifyListeners();
  }

  String openFailure(String detail) {
    if (detail.contains('already running')) {
      return 'luar is busy finishing a background check.';
    }
    return 'luar could not open its private files.';
  }

  void setMeeting(bool value) {
    meeting = value;
    notifyListeners();
  }
}
