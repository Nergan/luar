import 'dart:convert';
import 'dart:typed_data';

/// Two marker bytes plus four that differ per phone. Six bytes fit beside the
/// service UUID in one advertising packet.
const luarMagic = [0x4c, 0x52];

/// Pad bytes that fit in one ATT write after the longer frame header.
/// Epoch 0 uses five bytes. A later epoch adds one byte, so the room leaves six.
/// Android also caps a characteristic value at 512 bytes.
int padPieceRoom(int mtu) {
  final att = mtu - 3;
  final cap = att < 512 ? att : 512;
  final room = cap - 6;
  if (room < 8) return 8;
  return room;
}

Uint8List luarMark(List<int> session) {
  final out = Uint8List(6);
  out[0] = luarMagic[0];
  out[1] = luarMagic[1];
  for (var i = 0; i < 4 && i < session.length; i++) {
    out[2 + i] = session[i];
  }
  return out;
}

/// True for another phone that is on Luar's nearby screen. This phone's own advert is false.
bool otherLuarMark(List<int>? data, List<int> self) {
  if (data == null || data.length < 6 || self.length < 4) return false;
  if (data[0] != luarMagic[0] || data[1] != luarMagic[1]) return false;
  for (var i = 0; i < 4; i++) {
    if (data[2 + i] != self[i]) return true;
  }
  return false;
}

/// What a scan response said. Some phones deliver only that packet, and it carries the name.
class LuarHeard {
  const LuarHeard(this.token, this.nick, this.self);
  final String token;
  final String nick;
  final bool self;
}

/// The name goes out in the scan response: `Lu:` plus eight hex digits, then the nick.
String luarAdvertName(String nick, List<int> session) {
  final hex = [for (var i = 0; i < 4; i++) (i < session.length ? session[i] : 0).toRadixString(16).padLeft(2, '0')].join();
  final shown = nick.trim();
  final body = shown.isEmpty ? '' : ' ${shown.length > 12 ? shown.substring(0, 12) : shown}';
  return 'Lu:$hex$body';
}

LuarHeard? readLuarName(String? raw, List<int> self) {
  if (raw == null) return null;
  final name = raw.trim();
  if (!name.startsWith('Lu:') || name.length < 11) return null;
  final hex = name.substring(3, 11);
  final bytes = <int>[];
  for (var i = 0; i < 8; i += 2) {
    final byte = int.tryParse(hex.substring(i, i + 2), radix: 16);
    if (byte == null) return null;
    bytes.add(byte);
  }
  var mine = self.length >= 4;
  if (mine) {
    for (var i = 0; i < 4; i++) {
      if (bytes[i] != (self[i] & 0xff)) {
        mine = false;
        break;
      }
    }
  }
  final nick = name.length > 12 ? name.substring(12).trim() : '';
  return LuarHeard(hex, nick.isEmpty ? 'luar' : nick, mine);
}

/// A row on the nearby screen. The name is the signal a scan response actually
/// carries. The service UUID and the manufacturer mark still count when a phone
/// returns them. This phone's own advert is left out.
bool listedLuar({required bool service, required List<int>? mark, required List<int> self, String? name}) {
  final heard = readLuarName(name, self);
  if (heard != null) return !heard.self;
  if (otherLuarMark(mark, self)) return true;
  if (mark != null && mark.length >= 6 && mark[0] == luarMagic[0] && mark[1] == luarMagic[1]) return false;
  return service;
}

sealed class NearMsg {}

class HelloMsg extends NearMsg {
  HelloMsg(this.nick, this.ceiling, this.conv, this.node);
  final String nick;
  final int ceiling;
  final Uint8List conv;
  final Uint8List node;
}

class AcceptMsg extends NearMsg {
  AcceptMsg(this.nick, this.ceiling);
  final String nick;
  final int ceiling;
}

class DeclineMsg extends NearMsg {}

class SizeMsg extends NearMsg {
  SizeMsg(this.bytes);
  final int bytes;
}

class LockMsg extends NearMsg {
  LockMsg(this.bytes);
  final int bytes;
}

class UnlockMsg extends NearMsg {}

class CommitMsg extends NearMsg {}

class HashMsg extends NearMsg {
  HashMsg(this.hash);
  final Uint8List hash;
}

class EntropyMsg extends NearMsg {
  EntropyMsg(this.bytes);
  final Uint8List bytes;
}

class PadMsg extends NearMsg {
  PadMsg(this.offset, this.bytes, {this.epoch = 0});
  final int offset;
  final Uint8List bytes;
  final int epoch;
}

class PadAck extends NearMsg {
  PadAck(this.got, {this.epoch = 0});
  final int got;
  final int epoch;
}

class BusyMsg extends NearMsg {}

class EnoughMsg extends NearMsg {}

class KeptMsg extends NearMsg {
  KeptMsg(this.bytes);
  final int bytes;
}

Uint8List helloFrame(String nick, int ceiling, List<int> conv, List<int> node) {
  final name = _name(nick);
  final out = BytesBuilder();
  out.addByte(1);
  out.addByte(name.length);
  out.add(name);
  out.add(_u32(ceiling));
  out.add(_fixed(conv, 16));
  out.add(_fixed(node, 16));
  return out.toBytes();
}

Uint8List acceptFrame(String nick, int ceiling) {
  final name = _name(nick);
  final out = BytesBuilder();
  out.addByte(2);
  out.addByte(name.length);
  out.add(name);
  out.add(_u32(ceiling));
  return out.toBytes();
}

Uint8List declineFrame() => Uint8List.fromList([3]);

Uint8List sizeFrame(int bytes) => _typed(4, _u32(bytes));

Uint8List lockFrame(int bytes) => _typed(5, _u32(bytes));

Uint8List unlockFrame() => Uint8List.fromList([6]);

Uint8List commitFrame() => Uint8List.fromList([7]);

Uint8List hashFrame(List<int> hash) => _typed(8, _fixed(hash, 32));

Uint8List entropyFrame(List<int> bytes) => _typed(9, _fixed(bytes, 32));

Uint8List busyFrame() => Uint8List.fromList([10]);

Uint8List padFrame(int offset, List<int> bytes, {int epoch = 0}) {
  if (epoch <= 0) return _typed(11, <int>[..._u32(offset), ...bytes]);
  return _typed(15, <int>[epoch & 0xff, ..._u32(offset), ...bytes]);
}

Uint8List padAckFrame(int got, {int epoch = 0}) {
  if (epoch <= 0) return _typed(12, _u32(got));
  return _typed(16, <int>[epoch & 0xff, ..._u32(got)]);
}

Uint8List enoughFrame() => Uint8List.fromList([13]);

Uint8List keptFrame(int bytes) => _typed(14, _u32(bytes));

NearMsg? decodeNear(Uint8List bytes) {
  if (bytes.isEmpty) return null;
  switch (bytes[0]) {
    case 1:
      final nick = _nick(bytes);
      if (nick == null || bytes.length < nick.end + 4 + 32) return null;
      return HelloMsg(
        nick.text,
        _u32at(bytes, nick.end),
        Uint8List.fromList(bytes.sublist(nick.end + 4, nick.end + 20)),
        Uint8List.fromList(bytes.sublist(nick.end + 20, nick.end + 36)),
      );
    case 2:
      final nick = _nick(bytes);
      if (nick == null || bytes.length < nick.end + 4) return null;
      return AcceptMsg(nick.text, _u32at(bytes, nick.end));
    case 3:
      return DeclineMsg();
    case 4:
      if (bytes.length < 5) return null;
      return SizeMsg(_u32at(bytes, 1));
    case 5:
      if (bytes.length < 5) return null;
      return LockMsg(_u32at(bytes, 1));
    case 6:
      return UnlockMsg();
    case 7:
      return CommitMsg();
    case 8:
      if (bytes.length < 33) return null;
      return HashMsg(Uint8List.fromList(bytes.sublist(1, 33)));
    case 9:
      if (bytes.length < 33) return null;
      return EntropyMsg(Uint8List.fromList(bytes.sublist(1, 33)));
    case 10:
      return BusyMsg();
    case 11:
      if (bytes.length < 5) return null;
      return PadMsg(_u32at(bytes, 1), Uint8List.fromList(bytes.sublist(5)));
    case 15:
      if (bytes.length < 6) return null;
      return PadMsg(_u32at(bytes, 2), Uint8List.fromList(bytes.sublist(6)), epoch: bytes[1]);
    case 12:
      if (bytes.length < 5) return null;
      return PadAck(_u32at(bytes, 1));
    case 16:
      if (bytes.length < 6) return null;
      return PadAck(_u32at(bytes, 2), epoch: bytes[1]);
    case 13:
      return EnoughMsg();
    case 14:
      if (bytes.length < 5) return null;
      return KeptMsg(_u32at(bytes, 1));
    default:
      return null;
  }
}

enum HelloGate { invite, ignore, busy, yieldToThem }

/// What a repeated or crossed hello means. A second hello from the phone we
/// already asked is the same request, not a new one.
HelloGate classifyHello({required bool busy, required bool leading, required bool sameGuest, required int nodeOrder}) {
  if (busy && !leading && sameGuest) return HelloGate.ignore;
  if (busy && leading) return nodeOrder <= 0 ? HelloGate.ignore : HelloGate.yieldToThem;
  if (busy) return HelloGate.busy;
  return HelloGate.invite;
}

int compareNodes(List<int> a, List<int> b) {
  final n = a.length < b.length ? a.length : b.length;
  for (var i = 0; i < n; i++) {
    if (a[i] != b[i]) return a[i] - b[i];
  }
  return a.length - b.length;
}

Uint8List _u32(int value) {
  final data = ByteData(4)..setUint32(0, value, Endian.little);
  return data.buffer.asUint8List();
}

int _u32at(Uint8List bytes, int offset) {
  return ByteData.sublistView(bytes, offset, offset + 4).getUint32(0, Endian.little);
}

Uint8List _typed(int type, List<int> rest) {
  final out = BytesBuilder()
    ..addByte(type)
    ..add(rest);
  return out.toBytes();
}

List<int> _name(String nick) {
  final bytes = utf8.encode(nick);
  if (bytes.length <= 40) return bytes;
  return bytes.sublist(0, 40);
}

List<int> _fixed(List<int> bytes, int length) {
  final out = List<int>.filled(length, 0);
  final n = bytes.length < length ? bytes.length : length;
  for (var i = 0; i < n; i++) {
    out[i] = bytes[i];
  }
  return out;
}

class _Nick {
  _Nick(this.text, this.end);
  final String text;
  final int end;
}

_Nick? _nick(Uint8List bytes) {
  if (bytes.length < 2) return null;
  final n = bytes[1];
  final end = 2 + n;
  if (bytes.length < end) return null;
  return _Nick(utf8.decode(bytes.sublist(2, end), allowMalformed: true), end);
}
