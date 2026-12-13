import 'dart:convert';
import 'dart:ffi';
import 'dart:io';
import 'dart:typed_data';

import 'package:ffi/ffi.dart';

class QrFrame {
  const QrFrame({required this.width, required this.modules, required this.segment, required this.total, required this.round});
  final int width;
  final Uint8List modules;
  final int segment;
  final int total;
  final int round;
}

class Bridge {
  Bridge._(this._core, this._lib);
  final Pointer<Void> _core;
  final DynamicLibrary _lib;
  static const _cap = 1024 * 1024;

  static Bridge open(String root, Uint8List key) {
    final lib = _load();
    final openNative = lib.lookupFunction<_OpenC, _OpenD>('luar_open');
    final rootPtr = root.toNativeUtf8();
    final keyPtr = calloc<Uint8>(key.length);
    keyPtr.asTypedList(key.length).setAll(0, key);
    try {
      final core = openNative(rootPtr, keyPtr, key.length);
      if (core == nullptr) {
        throw StateError('Luar could not open its files on this phone.');
      }
      return Bridge._(core, lib);
    } finally {
      calloc.free(rootPtr);
      calloc.free(keyPtr);
    }
  }

  void close() {
    _lib.lookupFunction<_CloseC, _CloseD>('luar_close')(_core);
  }

  Map<String, dynamic> command(Map<String, dynamic> request) {
    final command = _lib.lookupFunction<_CmdC, _CmdD>('luar_command');
    final text = jsonEncode(request);
    final req = text.toNativeUtf8();
    final out = calloc<Uint8>(_cap);
    try {
      final wrote = command(_core, req.cast(), text.length, out, _cap);
      if (wrote < 0) {
        throw StateError('Luar could not pack a reply.');
      }
      final decoded = jsonDecode(utf8.decode(out.asTypedList(wrote)));
      return Map<String, dynamic>.from(decoded as Map);
    } finally {
      calloc.free(req);
      calloc.free(out);
    }
  }

  QrFrame? nextFrame() {
    final next = _lib.lookupFunction<_FrameC, _FrameD>('luar_next_frame');
    const cap = 200 * 200;
    final modules = calloc<Uint8>(cap);
    final width = calloc<Int32>();
    final segment = calloc<Int32>();
    final total = calloc<Int32>();
    final round = calloc<Int32>();
    try {
      final count = next(_core, modules, cap, width, segment, total, round);
      if (count <= 0) return null;
      return QrFrame(
        width: width.value,
        modules: Uint8List.fromList(modules.asTypedList(count)),
        segment: segment.value,
        total: total.value,
        round: round.value,
      );
    } finally {
      calloc.free(modules);
      calloc.free(width);
      calloc.free(segment);
      calloc.free(total);
      calloc.free(round);
    }
  }

  ({int done, int total, bool complete}) ingest(Uint8List luma, int width, int height, int stride) {
    final fn = _lib.lookupFunction<_IngestC, _IngestD>('luar_ingest');
    final buf = calloc<Uint8>(luma.length);
    final done = calloc<Int32>();
    final total = calloc<Int32>();
    buf.asTypedList(luma.length).setAll(0, luma);
    try {
      final code = fn(_core, buf, width, height, stride, done, total);
      if (code < 0) {
        return (done: -1, total: -1, complete: false);
      }
      return (done: done.value, total: total.value, complete: code == 1);
    } finally {
      calloc.free(buf);
      calloc.free(done);
      calloc.free(total);
    }
  }

  Uint8List? readQr(Uint8List luma, int width, int height, int stride) {
    final fn = _lib.lookupFunction<_ReadC, _ReadD>('luar_read_qr');
    final buf = calloc<Uint8>(luma.length);
    final out = calloc<Uint8>(4096);
    buf.asTypedList(luma.length).setAll(0, luma);
    try {
      final count = fn(buf, width, height, stride, out, 4096);
      if (count <= 0) return null;
      return Uint8List.fromList(out.asTypedList(count));
    } finally {
      calloc.free(buf);
      calloc.free(out);
    }
  }
}

DynamicLibrary _load() {
  if (Platform.isAndroid) return DynamicLibrary.open('libluar_core.so');
  if (Platform.isWindows) return DynamicLibrary.open('luar_core.dll');
  return DynamicLibrary.open('libluar_core.so');
}

typedef _OpenC = Pointer<Void> Function(Pointer<Utf8>, Pointer<Uint8>, IntPtr);
typedef _OpenD = Pointer<Void> Function(Pointer<Utf8>, Pointer<Uint8>, int);
typedef _CloseC = Void Function(Pointer<Void>);
typedef _CloseD = void Function(Pointer<Void>);
typedef _CmdC = Int32 Function(Pointer<Void>, Pointer<Uint8>, IntPtr, Pointer<Uint8>, IntPtr);
typedef _CmdD = int Function(Pointer<Void>, Pointer<Uint8>, int, Pointer<Uint8>, int);
typedef _FrameC = Int32 Function(Pointer<Void>, Pointer<Uint8>, IntPtr, Pointer<Int32>, Pointer<Int32>, Pointer<Int32>, Pointer<Int32>);
typedef _FrameD = int Function(Pointer<Void>, Pointer<Uint8>, int, Pointer<Int32>, Pointer<Int32>, Pointer<Int32>, Pointer<Int32>);
typedef _IngestC = Int32 Function(Pointer<Void>, Pointer<Uint8>, Int32, Int32, Int32, Pointer<Int32>, Pointer<Int32>);
typedef _IngestD = int Function(Pointer<Void>, Pointer<Uint8>, int, int, int, Pointer<Int32>, Pointer<Int32>);
typedef _ReadC = Int32 Function(Pointer<Uint8>, Int32, Int32, Int32, Pointer<Uint8>, IntPtr);
typedef _ReadD = int Function(Pointer<Uint8>, int, int, int, Pointer<Uint8>, int);
