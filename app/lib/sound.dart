import 'dart:io';

import 'package:flutter/services.dart';

const _media = MethodChannel('net.nargan.luar/media');

final _peaks = <String, Future<List<int>>>{};

/// Loudness bars for one file. Computed once and reused while the chat is open.
Future<List<int>> soundPeaks(String path, {int buckets = 48}) {
  return _peaks.putIfAbsent(path, () async {
    if (!Platform.isAndroid) return List<int>.filled(buckets, 28);
    try {
      final raw = await _media.invokeMethod<List<dynamic>>('peaks', {'path': path, 'buckets': buckets});
      if (raw == null || raw.isEmpty) return List<int>.filled(buckets, 28);
      return raw.map((item) => (item as num).toInt().clamp(8, 100)).toList();
    } catch (_) {
      return List<int>.filled(buckets, 28);
    }
  });
}

Future<int> soundMillis(String path) async {
  if (!Platform.isAndroid) return 0;
  try {
    return await _media.invokeMethod<int>('duration', {'path': path}) ?? 0;
  } catch (_) {
    return 0;
  }
}

Future<String?> saveDownload(String path, String name, String mime) async {
  if (!Platform.isAndroid) return null;
  try {
    return await _media.invokeMethod<String>('save', {'path': path, 'name': name, 'mime': mime});
  } catch (_) {
    return null;
  }
}

Future<bool> joinClips(String first, String second, String dest) async {
  if (!Platform.isAndroid) return false;
  try {
    return await _media.invokeMethod<bool>('join', {'first': first, 'second': second, 'dest': dest}) == true;
  } catch (_) {
    return false;
  }
}

String mimeOf(String name) {
  final lower = name.toLowerCase();
  if (lower.endsWith('.jpg') || lower.endsWith('.jpeg')) return 'image/jpeg';
  if (lower.endsWith('.png')) return 'image/png';
  if (lower.endsWith('.mp4')) return 'video/mp4';
  if (lower.endsWith('.m4a')) return 'audio/mp4';
  if (lower.endsWith('.mp3')) return 'audio/mpeg';
  if (lower.endsWith('.wav')) return 'audio/wav';
  if (lower.endsWith('.ogg') || lower.endsWith('.opus')) return 'audio/ogg';
  return 'application/octet-stream';
}
