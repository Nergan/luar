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
  const NearPage({super.key, required this.session, this.conv = ''});
  final Session session;
  final String conv;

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
  bool committing = false;
  bool saved = false;
  bool opened = false;
  bool _swept = false;
  bool sweepDone = false;
  bool _declined = false;
  bool _returning = false;
  Uint8List? mine;
  Uint8List? peerEntropy;
  Uint8List? localHash;
  Uint8List? remoteHash;
  Uint8List? repeat;
  NearAgree agree = const NearAgree(size: meetingPair, maxBytes: meetingPair);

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
      if (mine != null && peerEntropy == null && (phase == _Phase.sizing || phase == _Phase.generating)) {
        unawaited(link.send(entropyFrame(mine!)));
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
          setState(() {
            this.peers = peers;
            if (peers.isNotEmpty) hint = '';
          });
        }
      case NearHint(:final text):
        if (phase == _Phase.browse || phase == _Phase.opening) setState(() => hint = text);
      case NearHelloEvent(:final nick, :final ceiling, :final conv):
        peerName = nick.isEmpty ? 'Luar' : nick;
        peerCeiling = ceiling;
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
        _enterSizing(ceiling);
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
      case EntropyMsg(:final bytes):
        peerEntropy = bytes;
        if (agree.mark == NearMark.generating) unawaited(_fill());
      case HashMsg(:final hash):
        remoteHash = hash;
        unawaited(_commit());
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
    _enterSizing(peerCeiling);
  }

  Future<void> _decline() async {
    repeat = null;
    await link.decline();
    if (!mounted) return;
    setState(() => phase = _Phase.browse);
  }

  void _enterSizing(int remoteCeiling) {
    final maxBytes = localCeiling < remoteCeiling ? localCeiling : remoteCeiling;
    if (maxBytes < meetingPair) {
      _stop('These phones do not have room for a pad. Free some space on the smaller phone.');
      return;
    }
    mine = Uint8List.fromList(List.generate(32, (_) => Random.secure().nextInt(256)));
    agree = NearAgree(size: defaultMeeting(maxBytes), maxBytes: maxBytes);
    widget.session.setMeeting(true);
    final frame = entropyFrame(mine!);
    repeat = frame;
    unawaited(link.send(frame));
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
    if (filling || mine == null || peerEntropy == null) return;
    filling = true;
    final opened = await widget.session.command({
      'op': 'meet_open',
      'size': agree.size,
      'role': role,
      'mine_b64': base64Encode(mine!),
      'peer_b64': base64Encode(peerEntropy!),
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
    var real = 0.0;
    final clock = Stopwatch()..start();
    void paintSweep() {
      if (!mounted) return;
      final visual = clock.elapsedMilliseconds / 1600;
      final capped = visual > 1 ? 1.0 : visual;
      final shown = real >= 1 ? capped : (capped < real ? capped : real);
      setState(() => meter = shown);
    }

    final sweep = Timer.periodic(const Duration(milliseconds: 16), (_) => paintSweep());
    try {
      for (var i = 0; i < 120 && mounted && phase == _Phase.generating; i++) {
        final step = await widget.session.command({'op': 'meet_step'});
        if (!mounted) return;
        if (step['ok'] != true) {
          _stop('${step['error']}');
          return;
        }
        final filled = (step['filled'] as num?)?.toInt() ?? 0;
        final total = (step['total'] as num?)?.toInt() ?? 0;
        real = total == 0 ? 0 : filled / total;
        paintSweep();
        if (step['done'] == true) {
          localHash = base64Decode('${step['hash_b64']}');
          final frame = hashFrame(localHash!);
          repeat = frame;
          unawaited(link.send(frame));
          break;
        }
        await Future<void>.delayed(const Duration(milliseconds: 16));
      }
      while (mounted && phase == _Phase.generating && clock.elapsedMilliseconds < 1600) {
        await Future<void>.delayed(const Duration(milliseconds: 16));
      }
    } finally {
      sweep.cancel();
    }
    if (!mounted || phase != _Phase.generating) return;
    _swept = true;
    setState(() => meter = 1);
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
      MaterialPageRoute(builder: (_) => ChatPage(session: widget.session, conv: savedConv, name: savedName.isEmpty ? 'In person' : savedName)),
    );
  }

  void _stop(String text) {
    repeat = null;
    unawaited(widget.session.command({'op': 'cancel'}));
    unawaited(link.stop());
    if (!mounted) return;
    setState(() {
      phase = _Phase.notice;
      note = text;
    });
  }

  bool _same(Uint8List a, Uint8List b) {
    if (a.length != b.length) return false;
    for (var i = 0; i < a.length; i++) {
      if (a[i] != b[i]) return false;
    }
    return true;
  }

  double _fraction() {
    if (agree.maxBytes <= meetingPair) return 1;
    return ((agree.size - meetingPair) / (agree.maxBytes - meetingPair)).clamp(0.0, 1.0);
  }

  @override
  Widget build(BuildContext context) {
    return switch (phase) {
      _Phase.sizing || _Phase.generating => _dial(),
      _Phase.notice => _note(),
      _Phase.incoming => _incoming(),
      _ => _list(),
    };
  }

  Widget _dial() {
    final generating = phase == _Phase.generating;
    final frozen = agree.frozen;
    return Scaffold(
      backgroundColor: ink,
      body: BorderDial(
        progress: generating ? meter : _fraction(),
        maxBytes: agree.maxBytes,
        live: !generating && !frozen,
        frame: true,
        onChanged: generating || frozen ? null : _slide,
        child: Center(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(bytesLabel(agree.size), style: const TextStyle(fontSize: 22, fontWeight: FontWeight.w600)),
              const SizedBox(height: 28),
              if (generating)
                const WaitingDots(text: 'Making the pad', style: TextStyle(color: lime), center: true)
              else if (agree.mark == NearMark.theyLocked) ...[
                RoundMark(icon: Icons.check, active: false, onPressed: _agreeLock),
                const SizedBox(height: 18),
                RoundMark(icon: Icons.close, active: false, onPressed: _rejectLock),
              ] else
                RoundMark(icon: Icons.check, active: agree.mark == NearMark.iLocked, onPressed: agree.mark == NearMark.sizing ? _lock : null),
              const SizedBox(height: 28),
              TextButton(onPressed: () => Navigator.pop(context), child: const Text('Cancel')),
            ],
          ),
        ),
      ),
    );
  }

  Widget _incoming() {
    final who = peerName.isEmpty ? 'Someone' : peerName;
    return Scaffold(
      backgroundColor: ink,
      body: Center(
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 28),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text('$who wants to meet.', textAlign: TextAlign.center, style: const TextStyle(fontSize: 22)),
              const SizedBox(height: 8),
              const Text('Check the name, then accept or decline.', textAlign: TextAlign.center),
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
            child: OutlinedButton(onPressed: () => Navigator.pop(context), child: const Text('Close')),
          ),
        ],
      ),
    );
  }

  Widget _list() {
    final waiting = phase == _Phase.waiting;
    return Scaffold(
      appBar: AppBar(title: Text(waiting ? 'Waiting' : 'Nearby')),
      body: waiting
          ? Center(child: Padding(padding: const EdgeInsets.all(28), child: WaitingDots(text: 'Waiting for $peerName to answer', style: const TextStyle(fontSize: 20), center: true)))
          : phase == _Phase.radio
              ? Center(
                  child: Padding(
                    padding: const EdgeInsets.all(28),
                    child: Text(
                      denied
                          ? 'Luar needs Bluetooth to meet the other phone.'
                          : radioNote.isNotEmpty
                              ? radioNote
                              : 'Turn Bluetooth on to meet nearby.',
                      textAlign: TextAlign.center,
                      style: const TextStyle(fontSize: 20),
                    ),
                  ),
                )
              : peers.isEmpty
                  ? Center(
                      child: Padding(
                        padding: const EdgeInsets.all(28),
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            const WaitingDots(text: 'Looking for another Luar nearby', style: TextStyle(fontSize: 20), center: true),
                            if (hint.isNotEmpty) ...[
                              const SizedBox(height: 16),
                              Text(hint, textAlign: TextAlign.center, style: const TextStyle(fontSize: 16)),
                            ],
                          ],
                        ),
                      ),
                    )
                  : ListView.builder(
                      itemCount: peers.length,
                      itemBuilder: (context, index) {
                        final peer = peers[index];
                        return InkWell(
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
                        );
                      },
                    ),
    );
  }
}
