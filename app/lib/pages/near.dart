import 'dart:async';
import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';

import 'package:flutter/material.dart';

import '../format.dart';
import '../near_agree.dart';
import '../near_link.dart';
import '../near_wire.dart';
import '../session.dart';
import '../theme.dart';
import '../update.dart';
import '../widgets.dart';
import 'chat.dart';

enum _Phase { opening, radio, browse, waiting, incoming, sizing, generating, notice }

class NearPage extends StatefulWidget {
  const NearPage({super.key, required this.session, this.conv = '', this.peer = '', this.floor = 0});
  final Session session;
  final String conv;
  final String peer;
  final int floor;

  @override
  State<NearPage> createState() => _NearPageState();
}

class _NearPageState extends State<NearPage> {
  final link = NearLink();
  final convBytes = Uint8List(16);
  late final StreamSubscription<NearEvent> _events;
  Timer? _pulse;
  Timer? _sizeSend;
  int? _queuedSize;
  DateTime _sentSize = DateTime.fromMillisecondsSinceEpoch(0);

  _Phase phase = _Phase.opening;
  List<NearPeer> peers = const [];
  String nick = '';
  String peerName = '';
  String note = '';
  String radioNote = '';
  String hint = '';
  String savedConv = '';
  String savedName = '';
  int free = 0;
  int localCeiling = 0;
  int peerCeiling = 0;
  int role = 0;
  double meter = 0;
  bool denied = false;
  bool filling = false;
  bool sending = false;
  bool padOpen = false;
  int gotStream = 0;
  int sentStream = 0;
  int span = 0;
  DateTime _lastHeal = DateTime.fromMillisecondsSinceEpoch(0);
  DateTime _ackAt = DateTime.fromMillisecondsSinceEpoch(0);
  final List<(int, Uint8List)> _earlyPad = [];
  final BytesBuilder _padInbox = BytesBuilder(copy: false);
  int? _padInboxAt;
  Timer? _padFlush;
  Future<void> _padFlushing = Future<void>.value();
  Future<void> _padChain = Future<void>.value();
  bool committing = false;
  bool saved = false;
  bool opened = false;
  bool _swept = false;
  bool sweepDone = false;
  bool _declined = false;
  bool _returning = false;
  Uint8List? mine;
  Uint8List? localHash;
  Uint8List? remoteHash;
  Uint8List? repeat;
  NearAgree agree = const NearAgree(size: meetingPair, maxBytes: meetingPair);
  bool localEnough = false;
  bool remoteEnough = false;
  bool cutting = false;
  bool holdPump = false;
  bool toldKeep = false;
  bool cutApplied = false;
  bool shortened = false;
  int padEpoch = 0;
  int generated = 0;
  int ready = 0;
  int carried = 0;
  int headerLen = 0;

  @override
  void initState() {
    super.initState();
    _copyConv();
    _events = link.events.listen(_onEvent);
    _pulse = Timer.periodic(const Duration(milliseconds: 450), (_) {
      if (phase == _Phase.waiting) {
        unawaited(link.nudge());
        return;
      }
      if (role == 1 && phase == _Phase.generating) {
        unawaited(link.send(padAckFrame(gotStream, epoch: padEpoch)));
      }
      if (phase == _Phase.generating && localEnough && !cutting) {
        unawaited(link.sendUrgent(enoughFrame()));
      }
      if (role == 0 && holdPump && phase == _Phase.generating) {
        unawaited(link.sendUrgent(keptFrame(agree.size)));
      }
      if (role == 0 && phase == _Phase.generating && localEnough && remoteEnough && !sending && !cutting && !holdPump) {
        unawaited(_cutFromPulse());
      }
      if (role == 0 && phase == _Phase.generating && localHash != null && remoteHash == null && !sending && !holdPump && gotStream < sentStream) {
        final idle = DateTime.now().difference(_lastHeal).inMilliseconds;
        if (idle > 800) {
          _lastHeal = DateTime.now();
          unawaited(_resend(gotStream));
        }
      }
      final frame = repeat;
      if (frame != null) unawaited(link.send(frame));
    });
    unawaited(_boot());
  }

  @override
  void dispose() {
    _pulse?.cancel();
    _sizeSend?.cancel();
    _padFlush?.cancel();
    unawaited(_events.cancel());
    unawaited(link.stop());
    unawaited(widget.session.command({'op': 'cancel'}));
    widget.session.setMeeting(false);
    super.dispose();
  }

  void _copyConv() {
    final text = widget.conv.trim();
    if (text.length != 32) return;
    for (var i = 0; i < 16; i++) {
      convBytes[i] = int.tryParse(text.substring(i * 2, i * 2 + 2), radix: 16) ?? 0;
    }
  }

  Future<void> _boot() async {
    free = await deviceFreeBytes();
    final profile = await widget.session.command({'op': 'profile'});
    if (!mounted) return;
    final stored = '${profile['nick'] ?? ''}'.trim();
    nick = needsGuestName(stored) ? guestName(Random().nextInt(1 << 31)) : stored;
    if (needsGuestName(stored)) {
      await widget.session.command({'op': 'set_profile', 'nick': nick});
    }
    localCeiling = meetingCeiling(free);
    if (localCeiling < meetingPair) {
      _stop('Free some space. Luar needs at least 256 KB plus a little left over.');
      return;
    }
    try {
      await link.start(nick);
    } catch (_) {
      _stop('Luar could not open Bluetooth.');
    }
  }

  void _onEvent(NearEvent event) {
    if (!mounted) return;
    switch (event) {
      case NearRadio(:final on, :final denied, :final note):
        if (!on && (phase == _Phase.waiting || phase == _Phase.incoming || phase == _Phase.sizing || phase == _Phase.generating)) {
          _stop(note.isEmpty ? 'Bluetooth turned off.' : note);
          return;
        }
        setState(() {
          this.denied = denied;
          radioNote = note;
          phase = on ? _Phase.browse : _Phase.radio;
        });
      case NearPeers(:final peers):
        if (phase == _Phase.browse || phase == _Phase.opening) {
          final want = widget.peer.trim().toLowerCase();
          final shown = want.isEmpty ? peers : peers.where((peer) => peer.name.trim().toLowerCase() == want).toList();
          setState(() {
            this.peers = shown;
            if (shown.isNotEmpty) {
              hint = '';
            } else if (want.isNotEmpty) {
              hint = 'Looking for $want nearby.';
            }
          });
        }
      case NearHint(:final text):
        if (phase == _Phase.browse || phase == _Phase.opening) setState(() => hint = text);
      case NearHelloEvent(:final nick, :final ceiling, :final conv):
        peerName = nick.isEmpty ? 'luar' : nick;
        peerCeiling = ceiling;
        if (widget.conv.isNotEmpty) {
          final incoming = conv.map((byte) => byte.toRadixString(16).padLeft(2, '0')).join();
          if (incoming != widget.conv && conv.any((byte) => byte != 0)) {
            _stop('That phone is meeting for a different chat.');
            return;
          }
        }
        if (_convEmpty()) {
          convBytes.setAll(0, conv);
        }
        setState(() => phase = _Phase.incoming);
      case NearPacket(:final message):
        _onPacket(message);
      case NearDown(:final reason):
        if (_declined || _returning) return;
        _stop(reason);
    }
  }

  Future<void> _backToPhones() async {
    if (_returning) return;
    _returning = true;
    _declined = true;
    repeat = null;
    if (mounted) setState(() => phase = _Phase.browse);
    await link.resumeBrowse();
    _returning = false;
  }

  void _onPacket(NearMsg message) {
    switch (message) {
      case AcceptMsg(:final nick, :final ceiling):
        if (nick.isNotEmpty) peerName = nick;
        unawaited(_enterSizing(ceiling));
      case DeclineMsg():
        unawaited(_backToPhones());
      case BusyMsg():
        _stop('They are already meeting someone.');
      case SizeMsg(:final bytes):
        if (phase != _Phase.sizing) return;
        setState(() => agree = nearRemoteSize(agree, bytes).agree);
      case LockMsg(:final bytes):
        if (phase != _Phase.sizing) return;
        _apply(nearRemoteLock(agree, bytes));
      case UnlockMsg():
        if (phase != _Phase.sizing) return;
        _apply(nearRemoteUnlock(agree));
      case CommitMsg():
        if (phase != _Phase.sizing) return;
        _apply(nearRemoteCommit(agree));
      case EntropyMsg():
        break;
      case PadMsg(:final offset, :final bytes, :final epoch):
        if (epoch != padEpoch) return;
        unawaited(_takePad(offset, bytes));
      case PadAck(:final got, :final epoch):
        if (epoch != padEpoch) return;
        if (role == 0 && holdPump) {
          holdPump = false;
          cutting = false;
          gotStream = got;
          sentStream = 0;
          debugPrint('luar enough resume epoch=$padEpoch got=$got');
          if (!sending) unawaited(_pump());
          return;
        }
        gotStream = got;
        if (role == 0) _aimShared();
        if (role == 0 && !sending && got < sentStream) unawaited(_resend(got));
      case HashMsg(:final hash):
        remoteHash = hash;
        unawaited(_flushPadInbox().then((_) => _commit()));
      case EnoughMsg():
        remoteEnough = true;
        if (mounted) setState(() {});
        if (role == 0 && !sending) unawaited(_cutFromPulse());
      case KeptMsg(:final bytes):
        unawaited(_takeKept(bytes));
      case HelloMsg():
        break;
    }
  }

  bool _convEmpty() => convBytes.every((byte) => byte == 0);

  String _convHex() {
    if (_convEmpty()) return '';
    return convBytes.map((byte) => byte.toRadixString(16).padLeft(2, '0')).join();
  }

  Future<void> _request(NearPeer peer) async {
    role = 0;
    peerName = peer.name;
    _declined = false;
    repeat = null;
    setState(() => phase = _Phase.waiting);
    await link.request(peer, nick: nick, ceiling: localCeiling, conv: convBytes);
  }

  Future<void> _accept() async {
    role = 1;
    await link.accept(nick: nick, ceiling: localCeiling);
    unawaited(_enterSizing(peerCeiling));
  }

  Future<void> _decline() async {
    repeat = null;
    await link.decline();
    if (!mounted) return;
    setState(() => phase = _Phase.browse);
  }

  Future<void> _enterSizing(int remoteCeiling) async {
    final maxBytes = localCeiling < remoteCeiling ? localCeiling : remoteCeiling;
    if (maxBytes < meetingPair) {
      _stop('These phones do not have room for a pad. Free some space on the smaller phone.');
      return;
    }
    var floor = widget.floor;
    final id = _convHex();
    if (id.isNotEmpty) {
      final reply = await widget.session.command({'op': 'messages', 'conv': id, 'limit': 1});
      if (!mounted) return;
      if (reply['ok'] != true) {
        _stop('This phone does not have that chat.');
        return;
      }
      final balance = reply['balance'];
      if (balance is Map) floor = (balance['cap'] as num?)?.toInt() ?? floor;
    } else {
      final list = await widget.session.command({'op': 'list'});
      if (!mounted) return;
      final raw = list['chats'];
      final want = peerName.trim().toLowerCase();
      if (raw is List && want.isNotEmpty) {
        for (final item in raw.whereType<Map>()) {
          final name = '${item['name'] ?? ''}'.trim().toLowerCase();
          final peer = '${item['peer'] ?? ''}'.trim().toLowerCase();
          if (name == want || peer == want) {
            _stop('You already have a chat with this phone. Open it and add luarzinho there.');
            return;
          }
        }
      }
    }
    mine = Uint8List.fromList(List.generate(32, (_) => Random.secure().nextInt(256)));
    final room = floor > 0 ? (maxBytes - floor) : maxBytes;
    if (floor > 0 && room < meetingPair) {
      _stop('These phones do not have room to add luarzinho.');
      return;
    }
    final ceiling = room < meetingPair ? maxBytes : room;
    var size = defaultMeeting(ceiling);
    if (size > ceiling) size = snapMeeting(ceiling, ceiling);
    agree = NearAgree(size: size, maxBytes: ceiling, floor: floor);
    widget.session.setMeeting(true);
    repeat = null;
    setState(() => phase = _Phase.sizing);
  }

  void _slide(int size) {
    final step = nearSlide(agree, size);
    setState(() => agree = step.agree);
    if (step.out != NearOut.size) return;
    _queuedSize = step.agree.size;
    final wait = 80 - DateTime.now().difference(_sentSize).inMilliseconds;
    if (wait <= 0) {
      _flushSize();
      return;
    }
    _sizeSend ??= Timer(Duration(milliseconds: wait), _flushSize);
  }

  void _flushSize() {
    _sizeSend?.cancel();
    _sizeSend = null;
    final size = _queuedSize;
    if (size == null || !mounted) return;
    _queuedSize = null;
    _sentSize = DateTime.now();
    final frame = sizeFrame(size);
    repeat = frame;
    unawaited(link.send(frame));
  }

  void _lock() {
    final step = nearLock(agree);
    setState(() => agree = step.agree);
    if (step.out == NearOut.lock) {
      final frame = lockFrame(agree.size);
      repeat = frame;
      unawaited(link.send(frame));
    }
  }

  void _agreeLock() {
    final step = nearAccept(agree);
    _apply(step);
    if (step.out == NearOut.commit) {
      final frame = commitFrame();
      repeat = frame;
      unawaited(link.send(frame));
    }
  }

  void _rejectLock() => _apply(nearReject(agree));

  void _apply(NearStep step) {
    final was = agree.mark;
    final next = step.agree;
    final start = was != NearMark.generating && next.mark == NearMark.generating;
    setState(() {
      agree = next;
      if (start) {
        phase = _Phase.generating;
        meter = 0;
        generated = 0;
        ready = 0;
        carried = 0;
      }
    });
    if (step.out == NearOut.unlock) {
      final frame = unlockFrame();
      repeat = frame;
      unawaited(link.send(frame));
    }
    if (start) {
      repeat = null;
      unawaited(_fill());
    }
  }

  Future<void> _fill() async {
    if (filling || mine == null) return;
    filling = true;
    final opened = await widget.session.command({
      'op': 'meet_open',
      'size': agree.size,
      'role': role,
      'mine_b64': base64Encode(mine!),
      'nick': nick,
      'peer': peerName,
      'free': free,
      'conv': _convHex(),
    });
    if (!mounted) return;
    if (opened['ok'] != true) {
      _stop('${opened['error']}');
      return;
    }
    padOpen = true;
    final early = List<(int, Uint8List)>.of(_earlyPad);
    _earlyPad.clear();
    for (final piece in early) {
      await _queuePad(piece.$1, piece.$2);
    }
    await _flushPadInbox();
    if (role == 0) unawaited(_pump());
  }

  Future<void> _pump() async {
    if (sending) return;
    sending = true;
    var cut = false;
    try {
      while (mounted && phase == _Phase.generating) {
        if (holdPump) return;
        await _followAck();
        if (!mounted || phase != _Phase.generating || holdPump) return;
        if (!await _waitForPadWindow()) return;
        if (await _maybeCut()) {
          cut = true;
          break;
        }
        final step = await widget.session.command({'op': 'meet_pull'});
        if (!mounted) return;
        if (step['ok'] != true) {
          _stop('${step['error']}');
          return;
        }
        final data = base64Decode('${step['data_b64'] ?? ''}');
        final offset = (step['offset'] as num?)?.toInt() ?? 0;
        sentStream = (step['got'] as num?)?.toInt() ?? sentStream;
        span = (step['span'] as num?)?.toInt() ?? span;
        generated = (step['generated'] as num?)?.toInt() ?? generated;
        headerLen = (step['header'] as num?)?.toInt() ?? headerLen;
        _aimShared(filled: (step['filled'] as num?)?.toInt(), total: (step['total'] as num?)?.toInt(), handing: data.isNotEmpty);
        if (await _maybeCut()) {
          cut = true;
          break;
        }
        if (data.isNotEmpty) await _sendPiece(offset, data);
        if (data.isEmpty && step['done'] != true) {
          await Future<void>.delayed(const Duration(milliseconds: 20));
        }
        if (step['done'] == true) {
          localHash = base64Decode('${step['hash_b64']}');
          final frame = hashFrame(localHash!);
          repeat = frame;
          unawaited(link.send(frame));
          break;
        }
      }
    } catch (error) {
      debugPrint('luar pad transfer stopped: $error');
      if (mounted && phase == _Phase.generating) {
        _stop('The Bluetooth pad transfer stopped.');
      }
    } finally {
      sending = false;
    }
    if (holdPump) return;
    if (cut) {
      if (mounted && phase == _Phase.generating) unawaited(_pump());
      return;
    }
    if (!mounted || phase != _Phase.generating) return;
    _swept = true;
    _aimShared();
    await _commit();
  }

  Future<void> _resend(int offset) async {
    final reply = await widget.session.command({'op': 'meet_rewind', 'offset': offset});
    if (!mounted || reply['ok'] != true) return;
    _lastHeal = DateTime.now();
    await _pump();
  }

  Future<void> _sendPiece(int offset, Uint8List data) async {
    final room = link.pieceRoom;
    var at = 0;
    while (at < data.length && mounted && phase == _Phase.generating) {
      final n = room < data.length - at ? room : data.length - at;
      if (holdPump || cutting) return;
      await link.sendPad(padFrame(offset + at, data.sublist(at, at + n), epoch: padEpoch));
      at += n;
    }
  }

  Future<bool> _waitForPadWindow() async {
    const window = 32 * 1024;
    final started = DateTime.now();
    while (mounted && phase == _Phase.generating && sentStream - gotStream > window) {
      await Future<void>.delayed(const Duration(milliseconds: 20));
      if (DateTime.now().difference(started).inMilliseconds < 800) continue;
      final reply = await widget.session.command({'op': 'meet_rewind', 'offset': gotStream});
      if (!mounted || reply['ok'] != true) return false;
      sentStream = gotStream;
      _lastHeal = DateTime.now();
      return true;
    }
    return mounted && phase == _Phase.generating;
  }

  Future<void> _followAck() async {
    if (role != 0 || gotStream <= sentStream) return;
    final reply = await widget.session.command({'op': 'meet_rewind', 'offset': gotStream});
    if (!mounted || reply['ok'] != true) return;
    sentStream = gotStream;
  }

  int _acrossReady({int? filled}) {
    if (saved) return agree.size;
    var live = role == 1 && filled != null
        ? (filled < 0 ? 0 : filled)
        : padAcrossBytes(stream: gotStream, header: headerLen, size: agree.size);
    if (live < carried) live = carried;
    if (live > agree.size) live = agree.size;
    return live;
  }

  void _aimShared({int? filled, int? total, bool handing = false}) {
    ready = _acrossReady(filled: filled);
    if (role == 0 && !handing && localHash == null && (filled ?? 0) < (total ?? 0)) {
      final span = total ?? 0;
      _showMeter(span <= 0 ? 0 : ((filled ?? 0) / span).clamp(0.0, 1.0));
      return;
    }
    final got = role == 0 ? gotStream : gotStream;
    var value = span <= 0 ? 0.0 : got / span;
    if (value < 0) value = 0;
    if (value > 1) value = 1;
    if (!saved && value >= 1) value = 0.999;
    if (saved) value = 1;
    _showMeter(value);
  }

  void _showMeter(double value) {
    if (!mounted) return;
    setState(() => meter = value);
  }

  Future<void> _takePad(int offset, Uint8List bytes) {
    final pending = _padChain.then((_) => _takePadBody(offset, bytes));
    _padChain = pending.catchError((Object _) {});
    return pending;
  }

  Future<void> _takePadBody(int offset, Uint8List bytes) async {
    if (role != 1 || phase != _Phase.generating) return;
    if (!padOpen) {
      _earlyPad.add((offset, Uint8List.fromList(bytes)));
      return;
    }
    await _queuePad(offset, bytes);
  }

  Future<void> _queuePad(int offset, Uint8List bytes) async {
    if (_padInboxAt != null && offset == _padInboxAt! + _padInbox.length) {
      _padInbox.add(bytes);
    } else {
      await _flushPadInbox();
      _padInboxAt = offset;
      _padInbox.add(bytes);
    }
    if (_padInbox.length >= 16 * 1024) {
      await _flushPadInbox();
      return;
    }
    _padFlush?.cancel();
    _padFlush = Timer(const Duration(milliseconds: 20), () {
      _padFlush = null;
      unawaited(_flushPadInbox());
    });
  }

  Future<void> _flushPadInbox() {
    final pending = _padFlushing.then((_) => _flushPadInboxBody());
    _padFlushing = pending.catchError((Object _) {});
    return pending;
  }

  Future<void> _flushPadInboxBody() async {
    _padFlush?.cancel();
    _padFlush = null;
    final offset = _padInboxAt;
    if (offset == null || _padInbox.isEmpty) return;
    final bytes = _padInbox.takeBytes();
    _padInboxAt = null;
    await _acceptPad(offset, bytes);
  }

  Future<void> _acceptPad(int offset, Uint8List bytes) async {
    if (!mounted || phase != _Phase.generating) return;
    final step = await widget.session.command({
      'op': 'meet_push',
      'offset': offset,
      'data_b64': base64Encode(bytes),
    });
    if (!mounted) return;
    if (step['ok'] != true) {
      final why = '${step['error']}';
      if (why.contains('past the end')) return;
      _stop(why);
      return;
    }
    gotStream = (step['got'] as num?)?.toInt() ?? gotStream;
    span = (step['span'] as num?)?.toInt() ?? span;
    _aimShared(filled: (step['filled'] as num?)?.toInt(), total: (step['total'] as num?)?.toInt());
    final now = DateTime.now();
    if (step['done'] == true || now.difference(_ackAt).inMilliseconds >= 40) {
      _ackAt = now;
      unawaited(link.send(padAckFrame(gotStream, epoch: padEpoch)));
    }
    if (step['done'] != true) return;
    localHash = base64Decode('${step['hash_b64']}');
    final frame = hashFrame(localHash!);
    repeat = frame;
    unawaited(link.send(frame));
    _swept = true;
    _aimShared();
    await _commit();
  }

  Future<void> _commit() async {
    if (saved) {
      _openIfReady();
      return;
    }
    final local = localHash;
    final remote = remoteHash;
    if (committing) return;
    if (local == null || remote == null) return;
    if (!_same(local, remote)) {
      _stop('The two phones built different Luarzinho. Start again.');
      return;
    }
    committing = true;
    repeat = null;
    final savedReply = await widget.session.command({'op': 'meet_commit', 'hash_b64': base64Encode(local)});
    if (!mounted) return;
    if (savedReply['ok'] != true) {
      _stop('${savedReply['error']}');
      return;
    }
    savedConv = '${savedReply['conv']}';
    savedName = '${savedReply['name'] ?? peerName}';
    saved = true;
    ready = agree.size;
    _showMeter(1);
    _openIfReady();
  }

  void _openIfReady() {
    if (!_swept || !saved || opened || !mounted) return;
    opened = true;
    _openChat();
  }

  void _openChat() {
    widget.session.setMeeting(false);
    if (widget.conv.isNotEmpty) {
      Navigator.pop(context);
      return;
    }
    Navigator.pushReplacement(
      context,
      MaterialPageRoute(builder: (_) => ChatPage(session: widget.session, conv: savedConv, name: savedName.isEmpty ? uiCopy('In person') : savedName)),
    );
  }

  void _stop(String text) {
    repeat = null;
    unawaited(widget.session.command({'op': 'cancel'}));
    unawaited(link.stop());
    if (!mounted) return;
    setState(() {
      phase = _Phase.notice;
      note = uiCopy(text);
    });
  }

  bool _same(Uint8List a, Uint8List b) {
    if (a.length != b.length) return false;
    for (var i = 0; i < a.length; i++) {
      if (a[i] != b[i]) return false;
    }
    return true;
  }

  int _haveBytes() => padHaveBytes(floor: agree.floor, ready: ready, size: agree.size);

  int _goalBytes() => padGoalBytes(floor: agree.floor, size: agree.size);

  double _fraction() {
    final ceiling = agree.floor + agree.maxBytes;
    if (ceiling <= 0) return 1;
    if (phase == _Phase.generating) {
      return padFillFraction(have: _haveBytes(), goal: _goalBytes());
    }
    return dialFraction(floor: agree.floor, size: agree.size, maxBytes: agree.maxBytes);
  }

  Future<void> _tapEnough() async {
    if (phase != _Phase.generating || localEnough) return;
    localEnough = true;
    final frame = enoughFrame();
    repeat = frame;
    unawaited(link.sendUrgent(frame));
    if (mounted) setState(() {});
    if (role == 0 && !sending) unawaited(_cutFromPulse());
  }

  Future<void> _cutFromPulse() async {
    if (sending || holdPump) return;
    if (!await _maybeCut()) return;
    if (mounted && phase == _Phase.generating && !holdPump) unawaited(_pump());
  }

  int _keptNow() {
    final ready = generated < agree.size ? generated : (gotStream > headerLen ? gotStream - headerLen : 0);
    return (ready ~/ meetingPair) * meetingPair;
  }

  Future<bool> _maybeCut() async {
    if (!localEnough || !remoteEnough || cutting || shortened || role != 0 || phase != _Phase.generating) return false;
    if (saved || committing) return false;
    final kept = _keptNow();
    if (kept < meetingPair) return false;
    if (kept >= agree.size) {
      if (!toldKeep) {
        toldKeep = true;
        unawaited(link.sendUrgent(keptFrame(agree.size)));
      }
      return false;
    }
    cutting = true;
    final cut = await widget.session.command({'op': 'meet_cut', 'size': kept});
    if (!mounted) return false;
    if (cut['ok'] != true) {
      cutting = false;
      _stop('${cut['error']}');
      return false;
    }
    agree = NearAgree(size: kept, maxBytes: agree.maxBytes, floor: agree.floor, mark: agree.mark);
    generated = (cut['generated'] as num?)?.toInt() ?? kept;
    final already = padAcrossBytes(stream: gotStream, header: headerLen, size: kept);
    carried = already;
    ready = already;
    span = (cut['span'] as num?)?.toInt() ?? span;
    headerLen = (cut['header'] as num?)?.toInt() ?? headerLen;
    final frame = keptFrame(kept);
    repeat = frame;
    unawaited(link.sendUrgent(frame));
    localHash = null;
    remoteHash = null;
    sentStream = 0;
    gotStream = 0;
    padEpoch = (padEpoch + 1) & 0xff;
    holdPump = true;
    shortened = true;
    debugPrint('luar enough cut kept=$kept epoch=$padEpoch generated=$generated');
    if (mounted) setState(() {});
    return true;
  }

  Future<void> _takeKept(int bytes) {
    final pending = _padChain.then((_) => _acceptKept(bytes));
    _padChain = pending.catchError((Object _) {});
    return pending;
  }

  Future<void> _acceptKept(int bytes) async {
    if (role != 1 || phase != _Phase.generating) return;
    if (bytes >= agree.size && !cutApplied) {
      if (mounted) setState(() {});
      return;
    }
    if (cutApplied && bytes == agree.size) {
      unawaited(link.sendUrgent(padAckFrame(gotStream, epoch: padEpoch)));
      return;
    }
    final cut = await widget.session.command({'op': 'meet_cut', 'size': bytes});
    if (!mounted) return;
    if (cut['ok'] != true) {
      _stop('${cut['error']}');
      return;
    }
    agree = NearAgree(size: bytes, maxBytes: agree.maxBytes, floor: agree.floor, mark: agree.mark);
    generated = (cut['generated'] as num?)?.toInt() ?? bytes;
    final held = (cut['held'] as num?)?.toInt() ?? 0;
    carried = held < 0 ? 0 : (held > bytes ? bytes : held);
    ready = carried;
    span = (cut['span'] as num?)?.toInt() ?? span;
    headerLen = (cut['header'] as num?)?.toInt() ?? headerLen;
    gotStream = 0;
    localHash = null;
    remoteHash = null;
    cutApplied = true;
    padEpoch = (padEpoch + 1) & 0xff;
    _earlyPad.clear();
    _padInboxAt = null;
    _padInbox.clear();
    debugPrint('luar enough kept bytes=$bytes epoch=$padEpoch');
    unawaited(link.sendUrgent(padAckFrame(0, epoch: padEpoch)));
    if (mounted) setState(() {});
  }

  @override
  Widget build(BuildContext context) {
    final page = switch (phase) {
      _Phase.sizing || _Phase.generating => _dial(),
      _Phase.notice => _note(),
      _Phase.incoming => _incoming(),
      _ => _list(),
    };
    final slot = phase == _Phase.sizing || phase == _Phase.generating ? 'dial' : '$phase';
    return Swap(child: KeyedSubtree(key: ValueKey(slot), child: page));
  }

  Widget _dial() {
    final generating = phase == _Phase.generating;
    final frozen = agree.frozen;
    return Scaffold(
      backgroundColor: ink,
      body: BorderDial(
        progress: _fraction(),
        maxBytes: agree.maxBytes,
        floor: agree.floor,
        live: !generating && !frozen,
        frame: true,
        onChanged: generating || frozen ? null : _slide,
        child: Center(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              if (generating)
                PadCount(have: _haveBytes(), goal: _goalBytes())
              else ...[
                if (agree.floor > 0) Text(uiCopy('Already ${bytesLabel(agree.floor)}'), style: const TextStyle(fontSize: 14)),
                Text(bytesLabel(agree.floor + agree.size), style: const TextStyle(fontSize: 22, fontWeight: FontWeight.w600)),
                if (agree.floor > 0) Text(uiCopy('Adding ${bytesLabel(agree.size)}'), style: const TextStyle(fontSize: 14)),
              ],
              const SizedBox(height: 28),
              Swap(
                child: generating
                    ? Column(
                        key: const ValueKey('sharing'),
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          LuarMotion(size: 36, label: uiCopy('Sharing the pad')),
                          const SizedBox(height: 18),
                          EnoughMark(
                            remote: remoteEnough,
                            waiting: localEnough && !remoteEnough,
                            onPressed: localEnough ? null : _tapEnough,
                          ),
                        ],
                      )
                    : agree.mark == NearMark.theyLocked
                    ? Column(
                        key: const ValueKey('theirs'),
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          RoundMark(icon: Icons.check, active: false, onPressed: _agreeLock),
                          const SizedBox(height: 18),
                          RoundMark(icon: Icons.close, active: false, onPressed: _rejectLock),
                        ],
                      )
                    : RoundMark(key: const ValueKey('lock'), icon: Icons.check, active: agree.mark == NearMark.iLocked, onPressed: agree.mark == NearMark.sizing ? _lock : null),
              ),
              SizedBox(height: generating ? 72 : 28),
              TextButton(onPressed: () => Navigator.pop(context), child: Text(uiCopy('Cancel'))),
            ],
          ),
        ),
      ),
    );
  }

  Widget _incoming() {
    final who = peerName.isEmpty ? uiCopy('Someone') : peerName;
    return Scaffold(
      backgroundColor: ink,
      body: Center(
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 28),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text('$who ${uiCopy('wants to meet.')}', textAlign: TextAlign.center, style: const TextStyle(fontSize: 22)),
              const SizedBox(height: 8),
              Text(uiCopy('Check the name, then accept or decline.'), textAlign: TextAlign.center),
              const SizedBox(height: 24),
              RoundMark(icon: Icons.check, active: true, onPressed: _accept),
              const SizedBox(height: 18),
              RoundMark(icon: Icons.close, active: false, onPressed: _decline),
            ],
          ),
        ),
      ),
    );
  }

  Widget _note() {
    return Scaffold(
      backgroundColor: ink,
      body: Stack(
        children: [
          Center(child: CalmNotice(text: note)),
          Positioned(
            left: 24,
            right: 24,
            bottom: 28 + MediaQuery.paddingOf(context).bottom,
            child: OutlinedButton(onPressed: () => Navigator.pop(context), child: Text(uiCopy('Close'))),
          ),
        ],
      ),
    );
  }

  Widget _list() {
    final waiting = phase == _Phase.waiting;
    return Scaffold(
      appBar: AppBar(title: Text(uiCopy(waiting ? 'Waiting' : 'Nearby'))),
      body: Swap(
        duration: luarMove,
        child: waiting
          ? Center(key: const ValueKey('waiting'), child: LuarMotion(kind: LuarMotionKind.answer, size: 140, label: uiCopy('Waiting for an answer')))
          : phase == _Phase.radio
              ? Center(
                  key: const ValueKey('radio'),
                  child: Padding(
                    padding: const EdgeInsets.all(28),
                    child: Text(
                      denied
                          ? uiCopy('luar needs bluetooth to meet the other phone.')
                          : radioNote.isNotEmpty
                              ? uiCopy(radioNote)
                              : uiCopy('Turn bluetooth on to meet nearby.'),
                      textAlign: TextAlign.center,
                      style: const TextStyle(fontSize: 20),
                    ),
                  ),
                )
              : peers.isEmpty
                  ? Center(
                      key: const ValueKey('looking'),
                      child: Padding(
                        padding: const EdgeInsets.all(28),
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            LuarMotion(kind: LuarMotionKind.seek, size: 140, label: uiCopy('Looking for another luar nearby')),
                            Reveal(show: hint.isNotEmpty, child: Padding(padding: const EdgeInsets.only(top: 16), child: Text(hint, textAlign: TextAlign.center, style: const TextStyle(fontSize: 16)))),
                          ],
                        ),
                      ),
                    )
                  : ListView.builder(
                      key: const ValueKey('peers'),
                      itemCount: peers.length,
                      itemBuilder: (context, index) {
                        final peer = peers[index];
                        return Arrive(
                          key: ValueKey(peer.id),
                          child: InkWell(
                          onTap: () => _request(peer),
                          child: Container(
                            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 16),
                            decoration: const BoxDecoration(border: Border(bottom: BorderSide(color: lime, width: 2))),
                            child: Row(
                              children: [
                                const Icon(Icons.bluetooth, color: lime),
                                const SizedBox(width: 12),
                                Expanded(child: Text(peer.name, style: const TextStyle(fontSize: 18))),
                              ],
                            ),
                          ),
                          ),
                        );
                      },
                    ),
      ),
    );
  }
}
