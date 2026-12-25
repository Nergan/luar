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

Future<Map<String, String>?> pickAudio() async {
  if (!Platform.isAndroid) return null;
  try {
    final raw = await _media.invokeMethod<Map<dynamic, dynamic>>('pickAudio');
    if (raw == null) return null;
    final path = '${raw['path'] ?? ''}';
    if (path.isEmpty) return null;
    return {
      'path': path,
      'name': '${raw['name'] ?? ''}',
      'mime': '${raw['mime'] ?? ''}',
    };
  } on PlatformException {
    rethrow;
  }
}

Future<Uint8List?> lastFrame(String path) async {
  if (!Platform.isAndroid) return null;
  try {
    return await _media.invokeMethod<Uint8List>('lastFrame', {'path': path});
  } catch (_) {
    return null;
  }
}

/// Rewrites a large audio file as AAC so it fits one send. Returns the output path.
Future<String?> fitAudio(String path, String dest, int maxBytes) async {
  if (!Platform.isAndroid) return null;
  try {
    return await _media.invokeMethod<String>('fitAudio', {'path': path, 'dest': dest, 'maxBytes': maxBytes});
  } catch (_) {
    return null;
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
  if (lower.endsWith('.ogg') || lower.endsWith('.opus') || lower.endsWith('.oga')) return 'audio/ogg';
  if (lower.endsWith('.aac')) return 'audio/aac';
  if (lower.endsWith('.flac')) return 'audio/flac';
  if (lower.endsWith('.wma')) return 'audio/x-ms-wma';
  if (lower.endsWith('.aiff') || lower.endsWith('.aif')) return 'audio/aiff';
  if (lower.endsWith('.amr')) return 'audio/amr';
  if (lower.endsWith('.caf')) return 'audio/x-caf';
  if (lower.endsWith('.weba')) return 'audio/webm';
  return 'application/octet-stream';
}
