import 'dart:convert';
import 'dart:ffi';
import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:ffi/ffi.dart';

class QrFrame {
  const QrFrame({required this.width, required this.modules, required this.segment, required this.total, required this.round, required this.part});
  final int width;
  final Uint8List modules;
  final int segment;
  final int total;
  final int round;
  final int part;
}

class ScanPoll {
  const ScanPoll({
    required this.done,
    required this.total,
    required this.symbols,
    required this.complete,
    required this.failed,
    this.payload,
  });
  final int done;
  final int total;
  final int symbols;
  final bool complete;
  final bool failed;
  final Uint8List? payload;

  String get error {
    if (!failed || payload == null) return '';
    return utf8.decode(payload!, allowMalformed: true);
  }
}

class Bridge {
  Bridge._(this._core, this._lib);
  final Pointer<Void> _core;
  final DynamicLibrary _lib;
  final _CommandLane _lane = _CommandLane();
  final _CommandLane _sync = _CommandLane();

  static Bridge open(String root, Uint8List key) {
    final lib = _load();
    final openNative = lib.lookupFunction<_OpenC, _OpenD>('luar_open');
    final rootPtr = root.toNativeUtf8();
    final keyPtr = calloc<Uint8>(key.length);
    keyPtr.asTypedList(key.length).setAll(0, key);
    try {
      final core = openNative(rootPtr, keyPtr, key.length);
      if (core == nullptr) {
        throw StateError(_nativeError(lib));
      }
      return Bridge._(core, lib);
    } finally {
      calloc.free(rootPtr);
      calloc.free(keyPtr);
    }
  }

  /// Notes and the moving code share one lane. The mailbox poll has its own,
  /// so sealing a note does not wait behind a slow request.
  Future<void> startWorker() async {
    await _lane.start(_core.address);
    try {
      await _sync.start(_core.address);
    } catch (_) {
      await _lane.stop();
      rethrow;
    }
  }

  void close() {
    _lib.lookupFunction<_CloseC, _CloseD>('luar_close')(_core);
  }

  Future<void> release() async {
    await _sync.stop();
    await _lane.stop();
    close();
  }

  Map<String, dynamic> commandSync(Map<String, dynamic> request) {
    final decoded = jsonDecode(commandJson(_lib, _core.address, jsonEncode(request)));
    return Map<String, dynamic>.from(decoded as Map);
  }

  Future<Map<String, dynamic>> command(Map<String, dynamic> request) async {
    final lane = request['op'] == 'sync' ? _sync : _lane;
    final text = await lane.send('command', jsonEncode(request));
    if (text is! String) {
      return {'ok': false, 'error': 'Luar could not pack a reply.'};
    }
    final decoded = jsonDecode(text);
    return Map<String, dynamic>.from(decoded as Map);
  }

  Future<QrFrame?> nextFrame() async {
    final value = await _lane.send('frame');
    if (value is! List || value.length < 6) return null;
    final modules = value[5];
    if (modules is! Uint8List || modules.isEmpty) return null;
    return QrFrame(
      width: (value[0] as num).toInt(),
      segment: (value[1] as num).toInt(),
      total: (value[2] as num).toInt(),
      round: (value[3] as num).toInt(),
      part: (value[4] as num).toInt(),
      modules: modules,
    );
  }

  void submitFrame(Uint8List luma, int width, int height, int stride, int pixel, bool ingest) {
    final fn = _lib.lookupFunction<_SubmitC, _SubmitD>('luar_submit_frame');
    final buf = calloc<Uint8>(luma.length);
    buf.asTypedList(luma.length).setAll(0, luma);
    try {
      fn(_core, buf, luma.length, width, height, stride, pixel, ingest ? 1 : 0);
    } finally {
      calloc.free(buf);
    }
  }

  ScanPoll pollScan() {
    final fn = _lib.lookupFunction<_PollC, _PollD>('luar_poll_scan');
    final done = calloc<Int32>();
    final total = calloc<Int32>();
    final complete = calloc<Int32>();
    final symbols = calloc<Int32>();
    final out = calloc<Uint8>(4096);
    try {
      final count = fn(_core, done, total, complete, symbols, out, 4096);
      final code = complete.value;
      return ScanPoll(
        done: done.value,
        total: total.value,
        symbols: symbols.value,
        complete: code == 1,
        failed: code < 0,
        payload: count > 0 ? Uint8List.fromList(out.asTypedList(count)) : null,
      );
    } finally {
      calloc.free(done);
      calloc.free(total);
      calloc.free(complete);
      calloc.free(symbols);
      calloc.free(out);
    }
  }

  Future<void> resetScan() async {
    await _lane.send('reset');
  }
}

class _CommandLane {
  SendPort? _port;
  Isolate? _isolate;
  Future<void> _tail = Future<void>.value();

  Future<void> start(int core) {
    return _run(() async {
      if (_port != null) return;
      final incoming = ReceivePort();
      Isolate? spawned;
      try {
        spawned = await Isolate.spawn(luarCommandWorker, incoming.sendPort);
        _isolate = spawned;
        _port = await incoming.first as SendPort;
        incoming.close();
        await _send('bind', core);
      } catch (_) {
        incoming.close();
        spawned?.kill(priority: Isolate.immediate);
        _isolate = null;
        _port = null;
        rethrow;
      }
    });
  }

  Future<Object?> send(String op, [Object? extra]) {
    return _run(() => _send(op, extra));
  }

  Future<void> stop() {
    return _run(() async {
      if (_port == null) return;
      await _send('stop');
      _isolate?.kill(priority: Isolate.immediate);
      _isolate = null;
      _port = null;
    });
  }

  Future<T> _run<T>(Future<T> Function() body) {
    final next = _tail.then((_) => body());
    _tail = next.then((_) {}, onError: (_) {});
    return next;
  }

  Future<Object?> _send(String op, [Object? extra]) async {
    final port = _port;
    if (port == null) {
      throw StateError('Luar is still opening.');
    }
    final reply = ReceivePort();
    port.send(extra == null ? <Object?>[reply.sendPort, op] : <Object?>[reply.sendPort, op, extra]);
    final value = await reply.first;
    reply.close();
    return value;
  }
}

@pragma('vm:entry-point')
void luarCommandWorker(SendPort owner) {
  final incoming = ReceivePort();
  owner.send(incoming.sendPort);
  final lib = _load();
  var core = 0;
  incoming.listen((message) {
    final packet = message as List;
    final reply = packet[0] as SendPort;
    final op = packet[1] as String;
    try {
      if (op == 'bind') {
        core = packet[2] as int;
        reply.send('ok');
      } else if (op == 'stop') {
        reply.send('ok');
      } else if (op == 'reset') {
        lib.lookupFunction<_ResetC, _ResetD>('luar_scan_reset')(Pointer<Void>.fromAddress(core));
        reply.send('ok');
      } else if (op == 'command') {
        reply.send(commandJson(lib, core, packet[2] as String));
      } else if (op == 'frame') {
        reply.send(frameMessage(lib, core));
      } else {
        reply.send('{"ok":false,"error":"Unknown worker call."}');
      }
    } catch (_) {
      reply.send('{"ok":false,"error":"Luar could not finish that step."}');
    }
  });
}

String commandJson(DynamicLibrary lib, int core, String requestJson) {
  final command = lib.lookupFunction<_CmdC, _CmdD>('luar_command');
  final bytes = utf8.encode(requestJson);
  final req = calloc<Uint8>(bytes.length);
  final out = calloc<Uint8>(1024 * 1024);
  try {
    req.asTypedList(bytes.length).setAll(0, bytes);
    final wrote = command(Pointer<Void>.fromAddress(core), req, bytes.length, out, 1024 * 1024);
    if (wrote < 0) {
      return '{"ok":false,"error":"Luar could not pack a reply."}';
    }
    return utf8.decode(out.asTypedList(wrote));
  } finally {
    calloc.free(req);
    calloc.free(out);
  }
}

Object frameMessage(DynamicLibrary lib, int core) {
  final next = lib.lookupFunction<_FrameC, _FrameD>('luar_next_frame');
  const cap = 200 * 200;
  final modules = calloc<Uint8>(cap);
  final width = calloc<Int32>();
  final segment = calloc<Int32>();
  final total = calloc<Int32>();
  final round = calloc<Int32>();
  final part = calloc<Int32>();
  try {
    final count = next(Pointer<Void>.fromAddress(core), modules, cap, width, segment, total, round, part);
    if (count <= 0) return 'null';
    return <Object?>[width.value, segment.value, total.value, round.value, part.value, Uint8List.fromList(modules.asTypedList(count))];
  } finally {
    calloc.free(modules);
    calloc.free(width);
    calloc.free(segment);
    calloc.free(total);
    calloc.free(round);
    calloc.free(part);
  }
}

String _nativeError(DynamicLibrary lib) {
  final read = lib.lookupFunction<_ErrC, _ErrD>('luar_last_error');
  final ptr = read();
  if (ptr == nullptr) return 'Luar could not open its files on this phone.';
  final text = ptr.toDartString();
  if (text.isEmpty) return 'Luar could not open its files on this phone.';
  return text;
}

DynamicLibrary _load() {
  if (Platform.isAndroid) return DynamicLibrary.open('libluar_core.so');
  if (Platform.isWindows) return DynamicLibrary.open('luar_core.dll');
  return DynamicLibrary.open('libluar_core.so');
}

typedef _ErrC = Pointer<Utf8> Function();
typedef _ErrD = Pointer<Utf8> Function();
typedef _OpenC = Pointer<Void> Function(Pointer<Utf8>, Pointer<Uint8>, IntPtr);
typedef _OpenD = Pointer<Void> Function(Pointer<Utf8>, Pointer<Uint8>, int);
typedef _CloseC = Void Function(Pointer<Void>);
typedef _CloseD = void Function(Pointer<Void>);
typedef _CmdC = Int32 Function(Pointer<Void>, Pointer<Uint8>, IntPtr, Pointer<Uint8>, IntPtr);
typedef _CmdD = int Function(Pointer<Void>, Pointer<Uint8>, int, Pointer<Uint8>, int);
typedef _FrameC = Int32 Function(Pointer<Void>, Pointer<Uint8>, IntPtr, Pointer<Int32>, Pointer<Int32>, Pointer<Int32>, Pointer<Int32>, Pointer<Int32>);
typedef _FrameD = int Function(Pointer<Void>, Pointer<Uint8>, int, Pointer<Int32>, Pointer<Int32>, Pointer<Int32>, Pointer<Int32>, Pointer<Int32>);
typedef _SubmitC = Int32 Function(Pointer<Void>, Pointer<Uint8>, IntPtr, Int32, Int32, Int32, Int32, Int32);
typedef _SubmitD = int Function(Pointer<Void>, Pointer<Uint8>, int, int, int, int, int, int);
typedef _PollC = Int32 Function(Pointer<Void>, Pointer<Int32>, Pointer<Int32>, Pointer<Int32>, Pointer<Int32>, Pointer<Uint8>, IntPtr);
typedef _PollD = int Function(Pointer<Void>, Pointer<Int32>, Pointer<Int32>, Pointer<Int32>, Pointer<Int32>, Pointer<Uint8>, int);
typedef _ResetC = Int32 Function(Pointer<Void>);
typedef _ResetD = int Function(Pointer<Void>);
