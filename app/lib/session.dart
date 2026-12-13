import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:path_provider/path_provider.dart';

import 'bridge.dart';

class Session extends ChangeNotifier {
  Session();

  final _storage = const FlutterSecureStorage();
  Bridge? bridge;
  String root = '';
  Uint8List key = Uint8List(0);
  bool ready = false;
  bool meeting = false;
  bool unlocked = false;
  String? pinError;
  String bootError = '';

  Future<void> boot() async {
    try {
      final dir = await getApplicationSupportDirectory();
      root = dir.path;
      key = await _deviceKey();
      final pin = await _storage.read(key: 'pin_hash');
      unlocked = pin == null || pin.isEmpty;
      bridge = Bridge.open(root, key);
      ready = true;
    } catch (error) {
      bootError = 'Luar could not open its private files.';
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

  Future<bool> hasPin() async {
    final pin = await _storage.read(key: 'pin_hash');
    return pin != null && pin.isNotEmpty;
  }

  Future<void> setPin(String pin) async {
    final salt = base64Encode(List<int>.generate(16, (_) => Random.secure().nextInt(256)));
    await _storage.write(key: 'pin_hash', value: '$salt:${_hash(pin, salt)}');
    unlocked = true;
    notifyListeners();
  }

  Future<void> clearPin() async {
    await _storage.delete(key: 'pin_hash');
    unlocked = true;
    notifyListeners();
  }

  Future<bool> tryPin(String pin) async {
    final stored = await _storage.read(key: 'pin_hash');
    final parts = (stored ?? '').split(':');
    final matches = parts.length == 2 && parts[1] == _hash(pin, parts[0]);
    if (stored == null || matches) {
      unlocked = true;
      pinError = null;
      notifyListeners();
      return true;
    }
    pinError = 'That PIN does not match.';
    notifyListeners();
    return false;
  }

  String _hash(String pin, String salt) {
    return sha256.convert(utf8.encode('luar-pin:$salt:$pin')).toString();
  }

  Map<String, dynamic> command(Map<String, dynamic> request) {
    final current = bridge;
    if (current == null) {
      return {'ok': false, 'error': 'Luar is still opening.'};
    }
    return current.command(request);
  }

  Future<void> background() async {
    if (meeting || bridge == null) return;
    bridge?.close();
    bridge = null;
  }

  Future<void> foreground() async {
    if (bridge != null || root.isEmpty) return;
    for (var attempt = 0; attempt < 6; attempt++) {
      try {
        bridge = Bridge.open(root, key);
        notifyListeners();
        return;
      } catch (_) {
        await Future<void>.delayed(const Duration(milliseconds: 400));
      }
    }
    bootError = 'Luar is busy finishing a background check. Open it again in a moment.';
    notifyListeners();
  }

  void setMeeting(bool value) {
    meeting = value;
    notifyListeners();
  }
}
