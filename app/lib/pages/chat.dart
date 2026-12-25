import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:audioplayers/audioplayers.dart';
import 'package:camera/camera.dart';
import 'package:file_selector/file_selector.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_image_compress/flutter_image_compress.dart';
import 'package:image_picker/image_picker.dart';
import 'package:path_provider/path_provider.dart';
import 'package:permission_handler/permission_handler.dart';
import 'package:record/record.dart';
import 'package:video_compress_next/video_compress_next.dart';

import '../album.dart';
import '../format.dart';
import '../online_dot.dart';
import '../press.dart';
import '../session.dart';
import '../sound.dart';
import '../theme.dart';
import '../widgets.dart';
import 'browse.dart';
import 'forward.dart';
import 'near.dart';

/// A pull or a local change waits for the mailbox check already running, then
/// stops. The next wait starts as soon as this one returns, so following that
/// next wait would leave the refresh mark on screen.
Future<void> joinOpenMailboxCheck(Future<void> running, Future<void> Function() showLocal) {
  return running.then((_) => showLocal());
}

class ChatPage extends StatefulWidget {
  const ChatPage({super.key, required this.session, required this.conv, required this.name, this.jump});
  final Session session;
  final String conv;
  final String name;
  final String? jump;

  @override
  State<ChatPage> createState() => _ChatPageState();
}

class _ChatPageState extends State<ChatPage> {
  final _text = TextEditingController();
  final _compose = ScrollController();
  final _list = ScrollController();
  Timer? _poll;
  Timer? _recordTick;
  Map<String, dynamic> balance = {};
  List<Map<String, dynamic>> messages = [];
  String error = '';
  String title = '';
  String mineName = '';
  int? cost;
  bool rename = false;
  bool padFits = false;
  bool quoteOk = false;
  bool loaded = false;
  bool sending = false;
  bool picking = false;
  bool compressing = false;
  bool gifting = false;
  final attachments = <_Shot>[];
  int _shotSeq = 0;
  final leaving = <String>{};
  bool _dropOnLeave = false;
  final selected = <String>{};
  final _mediaFiles = <String, Future<File?>>{};
  final _voice = AudioPlayer();
  String? _playingVoice;
  String? _playingCircle;
  PlayMark play = const PlayMark();
  String? _around;
  double _speed = 1;
  final _queueVoice = AudioPlayer();
  String? _queuePlaying;
  PlayMark _queueMark = const PlayMark();
  final _queueFiles = <int, File>{};
  final _recorder = AudioRecorder();
  bool recordingVoice = false;
  bool recordingCircle = false;
  int recordSecs = 0;
  CameraController? _circleCam;
  DateTime? _recordStarted;
  bool _holdVoice = false;
  bool _holdCircle = false;
  bool _circleBusy = false;
  bool _circlePaused = false;
  bool _circlePausing = false;
  Uint8List? _circleStill;
  bool _frontCamera = true;
  final _circleClips = <String>[];
  final _seenNotes = <String>{};
  final _freshNotes = <String>{};
  bool _notesPrimed = false;
  Future<void>? _refreshTask;

  @override
  void initState() {
    super.initState();
    title = widget.name;
    _around = widget.jump;
    _text.addListener(_onCompose);
    widget.session.addListener(_sessionReady);
    unawaited(widget.session.command({'op': 'hold', 'conv': widget.conv}));
    unawaited(_loadMine());
    _refresh();
    _poll = Timer.periodic(const Duration(seconds: 1), (_) => _refresh(quiet: true));
    _voice.onPlayerComplete.listen((_) {
      if (mounted) {
        setState(() {
          _playingVoice = null;
          play = const PlayMark();
        });
      }
    });
    _voice.onPositionChanged.listen((position) {
      if (!mounted || _playingVoice == null) return;
      setState(() => play = PlayMark(id: _playingVoice, position: position, duration: play.duration, playing: true));
    });
    _voice.onDurationChanged.listen((duration) {
      if (!mounted || _playingVoice == null) return;
      setState(() => play = PlayMark(id: _playingVoice, position: play.position, duration: duration, playing: play.playing));
    });
    _queueVoice.onPlayerComplete.listen((_) {
      if (!mounted) return;
      setState(() {
        _queuePlaying = null;
        _queueMark = const PlayMark();
      });
    });
    _queueVoice.onPositionChanged.listen((position) {
      if (!mounted || _queuePlaying == null) return;
      setState(() => _queueMark = PlayMark(id: _queuePlaying, position: position, duration: _queueMark.duration, playing: true));
    });
    _queueVoice.onDurationChanged.listen((duration) {
      if (!mounted || _queuePlaying == null) return;
      setState(() => _queueMark = PlayMark(id: _queuePlaying, position: _queueMark.position, duration: duration, playing: _queueMark.playing));
    });
  }

  @override
  void dispose() {
    _poll?.cancel();
    _recordTick?.cancel();
    widget.session.removeListener(_sessionReady);
    _text.removeListener(_onCompose);
    _text.dispose();
    _compose.dispose();
    _list.dispose();
    unawaited(_voice.dispose());
    unawaited(_queueVoice.dispose());
    unawaited(_recorder.dispose());
    unawaited(_circleCam?.dispose() ?? Future<void>.value());
    unawaited(widget.session.command({'op': 'release', 'conv': widget.conv}));
    if (_dropOnLeave) {
      unawaited(widget.session.command({'op': 'delete', 'conv': widget.conv}));
    }
    super.dispose();
  }

  Future<void> _loadMine() async {
    final reply = await widget.session.command({'op': 'profile'});
    if (!mounted) return;
    final nick = '${reply['nick'] ?? ''}'.trim();
    if (nick.isNotEmpty) setState(() => mineName = nick);
  }

  int _previewGen = 0;

  bool get _canSend => !sending && !compressing && !recordingVoice && !recordingCircle && padFits && (_text.text.trim().isNotEmpty || attachments.isNotEmpty);

  void _syncPadFits() {
    if (cost == null) {
      padFits = false;
      return;
    }
    final left = (balance['left'] as num?)?.toInt() ?? 0;
    final mediaLeft = (balance['media_left'] as num?)?.toInt() ?? left;
    padFits = draftFitsPad(cost: cost!, left: left, mediaLeft: mediaLeft, media: attachments.isNotEmpty);
  }

  void _onCompose() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (_compose.hasClients) _compose.jumpTo(_compose.position.maxScrollExtent);
    });
    if (mounted) setState(() {});
    final generation = ++_previewGen;
    final body = _text.text;
    if (body.isEmpty && attachments.isEmpty) {
      setState(() {
        cost = null;
        quoteOk = false;
        padFits = false;
      });
      return;
    }
    final shots = List<_Shot>.of(attachments);
    final len = shots.isEmpty
        ? utf8.encode(body).length
        : bundleLen(
            utf8.encode(body).length,
            shots.map((shot) => BundlePartLen(kind: shot.kind, nameLen: utf8.encode(shot.name).length, bytes: shot.bytes.length)).toList(),
          );
    setState(() {
      cost = padCostOf(len);
      quoteOk = true;
      _syncPadFits();
    });
    unawaited(_quote(generation, body, shots));
  }

  bool _stillOpening(Map<String, dynamic> reply) {
    final message = '${reply['error'] ?? ''}'.toLowerCase();
    return message.contains('still opening');
  }

  void _sessionReady() {
    if (!mounted || widget.session.bridge == null) return;
    if (_text.text.trim().isEmpty && attachments.isEmpty) return;
    if (quoteOk && padFits) return;
    _onCompose();
  }

  Future<void> _quote(int generation, String body, List<_Shot> shots) async {
    final kind = shots.isEmpty ? 'text' : 'bundle';
    final len = shots.isEmpty
        ? utf8.encode(body).length
        : bundleLen(
            utf8.encode(body).length,
            shots.map((shot) => BundlePartLen(kind: shot.kind, nameLen: utf8.encode(shot.name).length, bytes: shot.bytes.length)).toList(),
          );
    Map<String, dynamic> reply = {'ok': false, 'error': 'luar is still opening.'};
    for (var attempt = 0; attempt < 40; attempt++) {
      reply = await widget.session.command({'op': 'preview', 'conv': widget.conv, 'kind': kind, 'len': len});
      if (!mounted || generation != _previewGen) return;
      if (!_stillOpening(reply)) break;
      await Future<void>.delayed(const Duration(milliseconds: 400));
    }
    if (!mounted || generation != _previewGen) return;
    if (_stillOpening(reply)) return;
    if (reply['ok'] != true) {
      setState(() {
        error = uiCopy('${reply['error'] ?? ''}');
        cost = (reply['cost'] as num?)?.toInt();
        quoteOk = false;
        rename = reply['rename'] == true;
        _syncPadFits();
      });
      return;
    }
    setState(() {
      cost = (reply['cost'] as num?)?.toInt() ?? 0;
      rename = reply['rename'] == true;
      quoteOk = true;
      error = '';
      _syncPadFits();
    });
  }

  Future<void> _refresh({bool quiet = false, bool again = false}) {
    if (widget.session.meeting) return Future.value();
    final running = _refreshTask;
    if (running != null) {
      if (quiet && !again) return running;
      return joinOpenMailboxCheck(running, () async {
        if (again && mounted && !widget.session.meeting) {
          unawaited(_refresh(quiet: true));
        }
        await _showLocal(quiet: quiet);
      });
    }
    var keep = false;
    final task = _refreshNow(quiet: quiet).then((againNow) {
      keep = againNow;
    });
    _refreshTask = task;
    return task.whenComplete(() {
      if (identical(_refreshTask, task)) _refreshTask = null;
      // The next wait starts at once. A one-second pause between polls is
      // long enough for a note to sit on the mailbox unseen.
      if (keep && mounted && !widget.session.meeting) {
        unawaited(_refresh(quiet: true));
      }
    });
  }

  Future<void> _pull() async {
    await _showLocal();
    if (!mounted || widget.session.meeting) return;
    unawaited(_refresh(quiet: true, again: true));
  }

  Future<void> _pushOut() async {
    await widget.session.command({'op': 'flush', 'conv': widget.conv});
    if (!mounted) return;
    await _showLocal(quiet: true);
    if (!mounted) return;
    unawaited(_refresh(quiet: true, again: true));
  }

  Future<bool> _refreshNow({required bool quiet}) async {
    await _showLocal(quiet: quiet);
    if (!mounted) return false;
    final reply = await widget.session.command({'op': 'sync', 'conv': widget.conv, 'wait_ms': quiet ? 6000 : 0});
    await _showLocal(quiet: quiet);
    if (!mounted) return false;
    await widget.session.command({'op': 'read', 'conv': widget.conv});
    return reply['ok'] == true;
  }

  bool _sameMessages(List<Map<String, dynamic>> next) {
    if (next.length != messages.length) return false;
    for (var i = 0; i < next.length; i++) {
      final a = messages[i];
      final b = next[i];
      if (a['id'] != b['id'] || a['status'] != b['status'] || a['text'] != b['text'] || a['cost'] != b['cost'] || a['kind'] != b['kind']) {
        return false;
      }
    }
    return true;
  }

  bool _sameBalance(Map<String, dynamic> next) {
    return balance['left'] == next['left'] &&
        balance['media_left'] == next['media_left'] &&
        balance['name'] == next['name'] &&
        balance['peer_online'] == next['peer_online'] &&
        balance['warning'] == next['warning'] &&
        balance['gift_nudge'] == next['gift_nudge'] &&
        balance['peer_gone'] == next['peer_gone'] &&
        balance['notes'] == next['notes'] &&
        balance['cap'] == next['cap'];
  }

  Future<void> _showLocal({bool quiet = false}) async {
    final reply = await widget.session.command({
      'op': 'messages',
      'conv': widget.conv,
      'limit': 200,
      if (_around != null) 'around': _around,
    });
    if (!mounted || reply['ok'] != true) {
      if (!quiet && mounted && reply['error'] != null && '${reply['error']}' != 'Luar is still opening.' && '${reply['error']}' != 'luar is still opening.') {
        setState(() => error = uiCopy('${reply['error']}'));
      }
      return;
    }
    final raw = reply['messages'];
    final nextMessages = raw is List ? raw.whereType<Map>().map((item) => Map<String, dynamic>.from(item)).toList() : <Map<String, dynamic>>[];
    final nextBalance = Map<String, dynamic>.from(reply['balance'] as Map? ?? {});
    final nextTitle = '${nextBalance['name'] ?? ''}';
    final nextLoaded = nextBalance.containsKey('left');
    final nextDrop = nextBalance['peer_gone'] == true;
    if (loaded && _sameMessages(nextMessages) && _sameBalance(nextBalance) && error.isEmpty && title == (nextTitle.isNotEmpty ? nextTitle : title)) {
      selected.removeWhere((id) => !nextMessages.any((item) => item['id'] == id));
      return;
    }
    _freshNotes.clear();
    if (!_notesPrimed) {
      for (final item in nextMessages) {
        _seenNotes.add('${item['id']}');
      }
      _notesPrimed = true;
    } else {
      for (final item in nextMessages) {
        final id = '${item['id']}';
        if (_seenNotes.add(id)) _freshNotes.add(id);
      }
    }
    setState(() {
      messages = nextMessages;
      balance = nextBalance;
      if (nextTitle.isNotEmpty) title = nextTitle;
      loaded = nextLoaded;
      _dropOnLeave = nextDrop;
      selected.removeWhere((id) => !messages.any((item) => item['id'] == id));
      if (selected.isEmpty) picking = false;
      if (!quiet) error = '';
      if (_text.text.isEmpty && attachments.isEmpty) {
        cost = null;
        quoteOk = false;
        padFits = false;
      } else {
        _syncPadFits();
      }
    });
    final jump = _around;
    if (jump != null && jump.isNotEmpty) {
      _around = null;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) unawaited(_scrollTo(jump));
      });
    }
  }

  Future<void> _cancel(String id) async {
    final go = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(uiCopy('Cancel this note?')),
        content: Text(uiCopy('The luarzinho it spends stay spent, because those bytes are already used. The other phone will not receive it.')),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context, false), child: Text(uiCopy('Keep sending'))),
          TextButton(onPressed: () => Navigator.pop(context, true), child: Text(uiCopy('Cancel send'))),
        ],
      ),
    );
    if (go != true || !mounted) return;
    final reply = await widget.session.command({'op': 'recall', 'conv': widget.conv, 'id': id});
    if (!mounted) return;
    if (reply['ok'] != true) {
      setState(() => error = uiCopy('${reply['error'] ?? 'That note could not be cancelled.'}'));
      return;
    }
    await _showLocal();
    if (mounted) unawaited(_refresh(quiet: true, again: true));
  }

  bool _hiddenService(Map<String, dynamic> item) {
    if (item['kind'] != 'service') return false;
    final text = '${item['text']}';
    return text == 'need-gift' || text.startsWith('nick:') || text.startsWith('drop:');
  }

  Future<void> _sendText() async {
    final body = _text.text;
    final shots = List<_Shot>.of(attachments);
    if (sending || compressing || recordingVoice || recordingCircle || (body.trim().isEmpty && shots.isEmpty)) return;
    await _quote(_previewGen, body, shots);
    if (!mounted || !padFits) return;
    if (shots.isNotEmpty) {
      final weight = notesLabel(noteUnits(cost ?? 0, unitOf(balance)));
      final go = await showDialog<bool>(
        context: context,
        builder: (context) => AlertDialog(
          title: Text(uiCopy('Send this message?')),
          content: Text(uiCopy(rename ? 'It will spend $weight, including your new name. The last block stays reserved for text.' : 'It will spend $weight. The last block stays reserved for text.')),
          actions: [
            TextButton(onPressed: () => Navigator.pop(context, false), child: Text(uiCopy('Cancel'))),
            TextButton(onPressed: () => Navigator.pop(context, true), child: Text(uiCopy('Send'))),
          ],
        ),
      );
      if (go != true || !mounted) return;
    }
    setState(() => sending = true);
    try {
      final reply = shots.isEmpty
          ? await widget.session.command({'op': 'send', 'conv': widget.conv, 'kind': 'text', 'text': body})
          : await widget.session.command({
              'op': 'send',
              'conv': widget.conv,
              'kind': 'bundle',
              'text': body,
              'parts': [
                for (final shot in shots)
                  {
                    'kind': shot.kind,
                    'name': shot.name,
                    'secs': shot.secs,
                    'body_b64': base64Encode(shot.bytes),
                  },
              ],
            });
      if (!mounted) return;
      if (reply['ok'] != true) {
        setState(() => error = uiCopy('${reply['error']}'));
        return;
      }
      setState(() => attachments.clear());
      _text.clear();
      await _showLocal();
      unawaited(_pushOut());
    } finally {
      if (mounted) setState(() => sending = false);
    }
  }

  int _roomLeft() {
    final used = bundleLen(
      utf8.encode(_text.text).length,
      attachments.map((shot) => BundlePartLen(kind: shot.kind, nameLen: utf8.encode(shot.name).length, bytes: shot.bytes.length)).toList(),
    );
    return bundleMaxBytes - used - 32;
  }

  Future<bool> _padAccepts(_Shot shot) async {
    final len = bundleLen(
      utf8.encode(_text.text).length,
      [...attachments, shot].map((item) => BundlePartLen(kind: item.kind, nameLen: utf8.encode(item.name).length, bytes: item.bytes.length)).toList(),
    );
    final reply = await widget.session.command({'op': 'preview', 'conv': widget.conv, 'kind': 'bundle', 'len': len});
    return reply['ok'] == true;
  }

  Future<_Shot?> _squeezeCircle(String path) async {
    var source = path;
    var secs = 0;
    for (final side in [360, 240, 180]) {
      try {
        final task = VideoCompressor.compress(source, options: CompressOptions(maxShortSide: side, maxFrameRate: 20, includeAudio: true));
        final out = await task.result;
        secs = out.duration.inSeconds.clamp(0, 3600);
        final bytes = await File(out.path).readAsBytes();
        final shot = _Shot(_shotSeq++, 'circle', bytes, secs: secs);
        if (bytes.length <= _roomLeft() && await _padAccepts(shot)) return shot;
        source = out.path;
      } catch (_) {
        break;
      }
    }
    return null;
  }

  bool _canAttach() {
    if (sending || compressing) return false;
    if (attachments.length >= bundleMaxParts) {
      setState(() => error = uiCopy('Keep a message to ten attachments.'));
      return false;
    }
    return true;
  }

  int get _mediaLeft => (balance['media_left'] as num?)?.toInt() ?? (balance['left'] as num?)?.toInt() ?? 0;

  List<BundlePartLen> _draftParts() {
    return attachments.map((shot) => BundlePartLen(kind: shot.kind, nameLen: utf8.encode(shot.name).length, bytes: shot.bytes.length)).toList();
  }

  bool _circleFitsNow() {
    return circleFitsPad(
      mediaLeft: _mediaLeft,
      textLen: utf8.encode(_text.text).length,
      parts: _draftParts(),
    );
  }

  bool _circleGuessFits() {
    final guess = circleFloorBytes + (recordSecs < 1 ? 1 : recordSecs) * 220000;
    final len = bundleLen(utf8.encode(_text.text).length, [..._draftParts(), BundlePartLen(kind: 'circle', nameLen: 0, bytes: guess)]);
    return _mediaLeft >= padCostOf(len);
  }

  Future<String> _keepClip(String path) async {
    try {
      final dir = await getTemporaryDirectory();
      final dest = '${dir.path}/circle-keep-${DateTime.now().millisecondsSinceEpoch}.mp4';
      await File(path).copy(dest);
      return dest;
    } catch (_) {
      return path;
    }
  }

  Future<void> _attachMenu() async {
    if (!_canAttach()) return;
    final choice = await showModalBottomSheet<String>(
      context: context,
      backgroundColor: ink,
      builder: (context) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            ListTile(leading: const Icon(Icons.image_outlined, color: lime), title: Text(uiCopy('Photo')), onTap: () => Navigator.pop(context, 'photo')),
            ListTile(leading: const Icon(Icons.videocam_outlined, color: lime), title: Text(uiCopy('Video')), onTap: () => Navigator.pop(context, 'video')),
            ListTile(leading: const Icon(Icons.insert_drive_file_outlined, color: lime), title: Text(uiCopy('File')), onTap: () => Navigator.pop(context, 'file')),
            ListTile(leading: const Icon(Icons.audiotrack, color: lime), title: Text(uiCopy('Audio')), onTap: () => Navigator.pop(context, 'audio')),
            ListTile(leading: const Icon(Icons.mic_none, color: lime), title: Text(uiCopy('Voice')), onTap: () => Navigator.pop(context, 'voice')),
            ListTile(
              enabled: _circleFitsNow(),
              leading: Icon(Icons.radio_button_checked, color: _circleFitsNow() ? lime : lime.withValues(alpha: 0.35)),
              title: Text(uiCopy('Circle'), style: TextStyle(color: _circleFitsNow() ? lime : lime.withValues(alpha: 0.35))),
              onTap: _circleFitsNow() ? () => Navigator.pop(context, 'circle') : null,
            ),
          ],
        ),
      ),
    );
    if (choice == 'photo') await _attachPhotos();
    if (choice == 'video') await _attachVideo();
    if (choice == 'file') await _attachFiles();
    if (choice == 'audio') await _attachAudio();
    if (choice == 'voice') await _startVoice();
    if (choice == 'circle') await _startCircle();
  }

  Future<void> _attachPhotos() async {
    if (!_canAttach()) return;
    final picked = await ImagePicker().pickMultiImage();
    if (picked.isEmpty || !mounted) return;
    final room = bundleMaxParts - attachments.length;
    final chosen = picked.take(room).toList();
    final originals = <Uint8List>[];
    for (final file in chosen) {
      originals.add(await file.readAsBytes());
      if (!mounted) return;
    }
    final choice = await showDialog<String>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(uiCopy(originals.length == 1 ? 'Send this photo?' : 'Send these photos?')),
        content: Text(uiCopy('A smaller photo spends less luarzinho. The original is sent as it is when it fits in 1.5 mb.')),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context, 'original'), child: Text(uiCopy('Keep original'))),
          TextButton(onPressed: () => Navigator.pop(context, 'compress'), child: Text(uiCopy('Compress'))),
        ],
      ),
    );
    if (choice == null || !mounted) return;
    if (choice == 'original') {
      final ready = <_Shot>[];
      for (final original in originals) {
        if (original.length > photoMaxBytes) {
          final go = await showDialog<bool>(
            context: context,
            builder: (context) => AlertDialog(
              title: Text(uiCopy('This photo is too large?')),
              content: Text(uiCopy('luar can send a photo up to 1.5 mb. Compress it, or pick a smaller one.')),
              actions: [
                TextButton(onPressed: () => Navigator.pop(context, false), child: Text(uiCopy('Cancel'))),
                TextButton(onPressed: () => Navigator.pop(context, true), child: Text(uiCopy('Compress'))),
              ],
            ),
          );
          if (go != true || !mounted) {
            setState(() => error = uiCopy('That photo is larger than 1.5 mb, so it was not attached.'));
            continue;
          }
          final compressed = await _compress(original);
          if (compressed != null) ready.add(_Shot(_shotSeq++, 'photo', compressed));
        } else {
          ready.add(_Shot(_shotSeq++, 'photo', original));
        }
      }
      _addShots(ready);
      return;
    }
    setState(() => compressing = true);
    try {
      final ready = <_Shot>[];
      for (final original in originals) {
        final compressed = await _compress(original);
        if (compressed != null) ready.add(_Shot(_shotSeq++, 'photo', compressed));
      }
      _addShots(ready);
    } finally {
      if (mounted) setState(() => compressing = false);
    }
  }

  Future<void> _attachVideo() async {
    if (!_canAttach()) return;
    final picked = await ImagePicker().pickVideo(source: ImageSource.gallery);
    if (picked == null || !mounted) return;
    setState(() => compressing = true);
    try {
      final packed = await _fitVideo(picked.path, circle: false);
      if (packed != null) _addShots([packed]);
    } finally {
      if (mounted) setState(() => compressing = false);
    }
  }

  Future<void> _attachAudio() async {
    if (!_canAttach()) return;
    try {
      if (Platform.isAndroid) {
        final native = await pickAudio();
        if (!mounted || native == null) return;
        final file = File(native['path']!);
        final bytes = await file.readAsBytes();
        if (bytes.isEmpty) {
          setState(() => error = uiCopy('That audio file could not be opened.'));
          return;
        }
        final name = (native['name'] ?? '').trim().isEmpty ? 'audio' : native['name']!.trim();
        await _takeBytes([(name: name, bytes: bytes, mime: native['mime'] ?? '')], audioOnly: true);
        return;
      }
      const audio = XTypeGroup(label: 'audio', mimeTypes: ['audio/*'], extensions: audioExtensions);
      final picked = await openFiles(acceptedTypeGroups: const [audio]);
      if (!mounted) return;
      if (picked.isEmpty) return;
      await _takeFiles(picked, audioOnly: true);
    } catch (_) {
      if (mounted) setState(() => error = uiCopy('That audio file could not be opened.'));
    }
  }

  Future<void> _attachFiles() async {
    if (!_canAttach()) return;
    final picked = await openFiles();
    if (picked.isEmpty || !mounted) return;
    await _takeFiles(picked);
  }

  Future<void> _takeFiles(List<XFile> picked, {bool audioOnly = false}) async {
    if (picked.isEmpty || !mounted) return;
    final rows = <({String name, Uint8List bytes, String mime})>[];
    for (final file in picked) {
      var bytes = await file.readAsBytes();
      if (bytes.isEmpty && file.path.isNotEmpty) {
        final local = File(file.path);
        if (await local.exists()) bytes = await local.readAsBytes();
      }
      rows.add((name: file.name, bytes: bytes, mime: file.mimeType ?? ''));
    }
    await _takeBytes(rows, audioOnly: audioOnly);
  }

  Future<void> _takeBytes(List<({String name, Uint8List bytes, String mime})> picked, {bool audioOnly = false}) async {
    if (picked.isEmpty || !mounted) return;
    final ready = <_Shot>[];
    for (final file in picked) {
      if (attachments.length + ready.length >= bundleMaxParts) break;
      var bytes = file.bytes;
      if (bytes.isEmpty) continue;
      final mime = file.mime.toLowerCase();
      final audio = audioOnly || looksLikeAudio(file.name) || mime.startsWith('audio/');
      var secs = 0;
      var label = file.name.trim().isEmpty ? (audio ? 'audio' : 'file') : file.name.trim();
      if (audio && bytes.length > _roomLeft()) {
        if (mounted) setState(() => compressing = true);
        Uint8List? fitted;
        try {
          fitted = await _fitAudio(bytes, label);
        } finally {
          if (mounted) setState(() => compressing = false);
        }
        if (fitted == null) {
          if (mounted) setState(() => error = uiCopy('That audio file is still too large for one send after compression.'));
          continue;
        }
        bytes = fitted;
        label = label.contains('.') ? '${label.substring(0, label.lastIndexOf('.'))}.m4a' : '$label.m4a';
      }
      if (bytes.length > _roomLeft()) {
        if (mounted) setState(() => error = uiCopy('That file is too large for one send.'));
        continue;
      }
      if (audio) {
        final dir = await getTemporaryDirectory();
        final safe = label.replaceAll(RegExp(r'[\\/]'), '_');
        final probe = File('${dir.path}/probe-${DateTime.now().millisecondsSinceEpoch}-$safe');
        await probe.writeAsBytes(bytes, flush: true);
        secs = ((await soundMillis(probe.path)) / 1000).round().clamp(0, 3600);
      }
      ready.add(_Shot(_shotSeq++, audio ? 'audio' : 'file', bytes, name: label, secs: secs));
    }
    if (ready.isEmpty) {
      if (mounted && error.isEmpty) setState(() => error = uiCopy('That file could not be attached.'));
      return;
    }
    _addShots(ready);
  }

  Future<Uint8List?> _fitAudio(Uint8List bytes, String name) async {
    final room = _roomLeft();
    if (room <= 0) return null;
    final dir = await getTemporaryDirectory();
    final safe = name.replaceAll(RegExp(r'[\\/]'), '_');
    final stamp = DateTime.now().millisecondsSinceEpoch;
    final source = File('${dir.path}/audio-in-$stamp-$safe');
    final dest = '${dir.path}/audio-fit-$stamp.m4a';
    await source.writeAsBytes(bytes, flush: true);
    final fitted = await fitAudio(source.path, dest, room);
    if (fitted == null) return null;
    final out = await File(fitted).readAsBytes();
    if (out.isEmpty || out.length > room) return null;
    return out;
  }

  Future<Uint8List?> _compress(Uint8List original) async {
    var bytes = original;
    for (final quality in [70, 50, 35, 20]) {
      if (bytes.length <= 90000) break;
      final compressed = await FlutterImageCompress.compressWithList(bytes, quality: quality, minWidth: 1280, minHeight: 1280);
      if (compressed.isEmpty) break;
      bytes = Uint8List.fromList(compressed);
    }
    if (bytes.length > photoMaxBytes) {
      if (mounted) setState(() => error = uiCopy('That photo is still larger than 1.5 mb after compression.'));
      return null;
    }
    return bytes;
  }

  Future<_Shot?> _fitVideo(String path, {required bool circle}) async {
    final room = _roomLeft();
    if (room <= 0) {
      if (mounted) setState(() => error = uiCopy('Those attachments together are too large for one send.'));
      return null;
    }
    var source = path;
    var secs = 0;
    try {
      final info = await VideoCompressor.getMediaInfo(path);
      secs = info.duration.inSeconds.clamp(0, 3600);
      if (!circle && info.fileSize <= room && info.fileSize <= bundleMaxBytes) {
        final bytes = await File(path).readAsBytes();
        return _Shot(_shotSeq++, 'video', bytes, secs: secs, name: path.split(RegExp(r'[\\/]')).last);
      }
      if (circle && info.fileSize <= room && info.fileSize <= 400000) {
        final bytes = await File(path).readAsBytes();
        return _Shot(_shotSeq++, 'circle', bytes, secs: secs);
      }
    } catch (_) {}
    for (final side in circle ? [480, 360, 240] : [720, 480, 360, 240]) {
      try {
        final task = VideoCompressor.compress(source, options: CompressOptions(maxShortSide: side, maxFrameRate: 24, includeAudio: true));
        final out = await task.result;
        secs = out.duration.inSeconds.clamp(0, 3600);
        if (out.fileSize <= room) {
          final bytes = await File(out.path).readAsBytes();
          return _Shot(_shotSeq++, circle ? 'circle' : 'video', bytes, secs: secs);
        }
        source = out.path;
      } catch (_) {
        break;
      }
    }
    if (circle) {
      try {
        final bytes = await File(path).readAsBytes();
        if (bytes.length <= room) return _Shot(_shotSeq++, 'circle', bytes, secs: secs);
      } catch (_) {}
    }
    if (mounted) setState(() => error = uiCopy('That video is still too large for one send after compression.'));
    return null;
  }

  void _addShots(List<_Shot> shots) {
    if (!mounted || shots.isEmpty) return;
    setState(() {
      for (final shot in shots) {
        if (attachments.length >= bundleMaxParts) break;
        final next = bundleLen(
          utf8.encode(_text.text).length,
          [...attachments, shot].map((item) => BundlePartLen(kind: item.kind, nameLen: utf8.encode(item.name).length, bytes: item.bytes.length)).toList(),
        );
        if (next > bundleMaxBytes) {
          error = uiCopy('Those attachments together are too large for one send.');
          break;
        }
        attachments.add(shot);
        error = '';
      }
    });
    _onCompose();
  }

  Future<void> _startVoice() async {
    if (!_canAttach() || recordingVoice || recordingCircle) return;
    _holdVoice = true;
    final allowed = await Permission.microphone.request();
    if (!allowed.isGranted) {
      if (mounted) setState(() => error = uiCopy('luar needs the microphone for a voice message.'));
      return;
    }
    if (!await _recorder.hasPermission()) {
      if (mounted) setState(() => error = uiCopy('luar needs the microphone for a voice message.'));
      return;
    }
    final dir = await getTemporaryDirectory();
    final path = '${dir.path}/voice-${DateTime.now().millisecondsSinceEpoch}.m4a';
    await _recorder.start(const RecordConfig(encoder: AudioEncoder.aacLc, bitRate: 32000, sampleRate: 22050, numChannels: 1), path: path);
    if (!_holdVoice) {
      await _recorder.stop();
      return;
    }
    _recordStarted = DateTime.now();
    setState(() {
      recordingVoice = true;
      recordSecs = 0;
    });
    _recordTick?.cancel();
    _recordTick = Timer.periodic(const Duration(seconds: 1), (_) {
      if (!mounted) return;
      setState(() => recordSecs += 1);
      if (recordSecs >= 60) {
        unawaited(_stopVoice());
        return;
      }
      unawaited(_guardRecord(voice: true));
    });
  }

  Future<void> _stopVoice({bool keep = true}) async {
    _holdVoice = false;
    if (!recordingVoice) {
      try {
        await _recorder.stop();
      } catch (_) {}
      return;
    }
    _recordTick?.cancel();
    final path = await _recorder.stop();
    final started = _recordStarted;
    setState(() {
      recordingVoice = false;
      recordSecs = 0;
    });
    if (!keep || path == null) return;
    final bytes = await File(path).readAsBytes();
    final secs = started == null ? 1 : DateTime.now().difference(started).inSeconds.clamp(1, 60);
    if (bytes.isEmpty) return;
    _addShots([_Shot(_shotSeq++, 'voice', bytes, secs: secs)]);
  }

  Future<CameraDescription?> _circleLens() async {
    final cameras = await availableCameras();
    if (cameras.isEmpty) return null;
    final want = _frontCamera ? CameraLensDirection.front : CameraLensDirection.back;
    return cameras.cast<CameraDescription?>().firstWhere(
          (item) => item?.lensDirection == want,
          orElse: () => cameras.first,
        ) ??
        cameras.first;
  }

  Future<void> _startCircle() async {
    if (!_canAttach() || recordingVoice || recordingCircle || _circleBusy) return;
    if (!_circleFitsNow()) {
      if (mounted) setState(() => error = uiCopy('This chat does not have enough pad left for a circle.'));
      return;
    }
    _circleBusy = true;
    _holdCircle = true;
    _circleClips.clear();
    try {
      final previous = _circleCam;
      _circleCam = null;
      if (previous != null) {
        try {
          if (previous.value.isRecordingVideo) await previous.stopVideoRecording();
        } catch (_) {}
        await previous.dispose();
      }
      final cam = await Permission.camera.request();
      final mic = await Permission.microphone.request();
      if (!cam.isGranted || !mic.isGranted) {
        if (mounted) setState(() => error = uiCopy('luar needs the camera and the microphone for a circle.'));
        return;
      }
      final lens = await _circleLens();
      if (lens == null) {
        if (mounted) setState(() => error = uiCopy('This phone has no camera luar can use.'));
        return;
      }
      final controller = CameraController(lens, ResolutionPreset.medium, enableAudio: true);
      await controller.initialize();
      await controller.startVideoRecording();
      if (!_holdCircle || !mounted) {
        try {
          await controller.stopVideoRecording();
        } catch (_) {}
        await controller.dispose();
        return;
      }
      _circleCam = controller;
      _recordStarted = DateTime.now();
      _circlePaused = false;
      setState(() {
        recordingCircle = true;
        recordSecs = 0;
      });
      _circleBusy = false;
      _recordTick?.cancel();
      _recordTick = Timer.periodic(const Duration(seconds: 1), (_) {
        if (!mounted) return;
        setState(() => recordSecs += 1);
        if (recordSecs >= 60) {
          unawaited(_stopCircle());
          return;
        }
        if (_circlePaused) return;
        unawaited(_guardRecord(voice: false));
      });
    } catch (_) {
      if (mounted) setState(() => error = uiCopy('The circle could not start. Try again.'));
      recordingCircle = false;
    } finally {
      if (!recordingCircle) _circleBusy = false;
    }
  }

  Future<void> _guardRecord({required bool voice}) async {
    if (!voice) {
      if (_mediaLeft > 0 && _circleGuessFits()) return;
      await _pauseCircle();
      return;
    }
    final left = (balance['media_left'] as num?)?.toInt() ?? (balance['left'] as num?)?.toInt() ?? 0;
    final guess = 12000 + recordSecs * 5000;
    if (left > 0 && guess < left) return;
    await _stopVoice();
    if (mounted) setState(() => error = uiCopy('This chat does not have enough pad left for a longer recording.'));
  }

  Future<void> _pauseCircle() async {
    if (!recordingCircle || _circlePaused || _circlePausing) return;
    _circlePausing = true;
    _recordTick?.cancel();
    try {
      final controller = _circleCam;
      if (controller != null && controller.value.isRecordingVideo) {
        try {
          final clip = await controller.stopVideoRecording();
          final kept = await _keepClip(clip.path);
          _circleClips.add(kept);
          _circleStill = await lastFrame(kept) ?? await VideoCompressor.getThumbnail(kept, maxSide: 512);
        } catch (_) {
          try {
            await controller.pauseVideoRecording();
          } catch (_) {}
        }
      }
      if (mounted) {
        setState(() {
          _circlePaused = true;
          error = uiCopy('This chat does not have enough pad left for a longer recording.');
        });
      }
    } finally {
      _circlePausing = false;
    }
  }

  Future<void> _flipCircle() async {
    final controller = _circleCam;
    if (controller == null || !recordingCircle || _circleBusy || _circlePaused) return;
    _circleBusy = true;
    try {
      XFile? clip;
      try {
        clip = await controller.stopVideoRecording();
      } catch (_) {}
      final kept = clip == null ? null : await _keepClip(clip.path);
      await controller.dispose();
      _circleCam = null;
      if (kept != null) _circleClips.add(kept);
      _frontCamera = !_frontCamera;
      final lens = await _circleLens();
      if (lens == null || !mounted) return;
      final next = CameraController(lens, ResolutionPreset.medium, enableAudio: true);
      await next.initialize();
      await next.startVideoRecording();
      if (!mounted || !recordingCircle) {
        try {
          await next.stopVideoRecording();
        } catch (_) {}
        await next.dispose();
        return;
      }
      setState(() => _circleCam = next);
    } catch (_) {
      if (mounted) setState(() => error = uiCopy('The camera could not switch.'));
    } finally {
      _circleBusy = false;
    }
  }

  Future<void> _stopCircle({bool keep = true}) async {
    _holdCircle = false;
    while (_circlePausing) {
      await Future<void>.delayed(const Duration(milliseconds: 20));
    }
    if (!recordingCircle && _circleCam == null) {
      _circleBusy = false;
      return;
    }
    _recordTick?.cancel();
    final controller = _circleCam;
    setState(() {
      recordingCircle = false;
      recordSecs = 0;
      _circlePaused = false;
      _circleStill = null;
    });
    XFile? clip;
    String? kept;
    if (controller != null) {
      try {
        if (controller.value.isRecordingVideo) clip = await controller.stopVideoRecording();
      } catch (_) {}
      if (clip != null) kept = await _keepClip(clip.path);
      await controller.dispose();
    }
    _circleCam = null;
    _circleBusy = false;
    if (!keep || !mounted) {
      _circleClips.clear();
      return;
    }
    if (kept != null) _circleClips.add(kept);
    if (_circleClips.isEmpty) {
      if (mounted) setState(() => error = uiCopy('That circle was not saved. Try again.'));
      return;
    }
    var path = _circleClips.first;
    if (_circleClips.length > 1) {
      final dir = await getTemporaryDirectory();
      for (var i = 1; i < _circleClips.length; i++) {
        final dest = '${dir.path}/circle-join-${DateTime.now().millisecondsSinceEpoch}-$i.mp4';
        final joined = await joinClips(path, _circleClips[i], dest);
        path = joined ? dest : _circleClips[i];
      }
    }
    _circleClips.clear();
    if (!mounted) return;
    setState(() => compressing = true);
    try {
      final packed = await _fitVideo(path, circle: true);
      if (packed != null && await _padAccepts(packed)) {
        _addShots([packed]);
      } else if (packed != null) {
        final tighter = await _squeezeCircle(path);
        if (tighter != null && await _padAccepts(tighter)) {
          _addShots([tighter]);
        } else if (mounted) {
          setState(() => error = uiCopy('This chat does not have enough pad left for that circle.'));
        }
      } else if (mounted && error.isEmpty) {
        setState(() => error = uiCopy('That circle could not be attached.'));
      }
    } finally {
      if (mounted) setState(() => compressing = false);
    }
  }

  Future<void> _gift() async {
    if (gifting) return;
    setState(() => gifting = true);
    final reply = await widget.session.command({'op': 'gift', 'conv': widget.conv});
    if (!mounted) return;
    setState(() {
      gifting = false;
      error = reply['ok'] == true ? uiCopy('One spare block was handed over.') : uiCopy('${reply['error']}');
    });
    await _showLocal();
    if (mounted) unawaited(_refresh(quiet: true, again: true));
  }

  Future<void> _dropSelected() async {
    final ids = selected.toList();
    if (ids.isEmpty) return;
    final go = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(uiCopy(ids.length == 1 ? 'Delete this note?' : 'Delete these notes?')),
        content: Text(uiCopy('They disappear on this phone and on the other phone.')),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context, false), child: Text(uiCopy('Keep'))),
          TextButton(onPressed: () => Navigator.pop(context, true), child: Text(uiCopy('Delete'))),
        ],
      ),
    );
    if (go != true || !mounted) return;
    setState(() {
      leaving.addAll(ids);
      selected.clear();
      picking = false;
    });
    final pending = widget.session.command({'op': 'drop', 'conv': widget.conv, 'ids': ids});
    await Future<void>.delayed(const Duration(milliseconds: 180));
    final reply = await pending;
    if (!mounted) return;
    if (reply['ok'] != true) {
      setState(() {
        leaving.removeAll(ids);
        error = uiCopy('${reply['error'] ?? 'Those notes could not be deleted.'}');
      });
      return;
    }
    await _showLocal();
    if (mounted) {
      setState(leaving.clear);
      unawaited(_refresh(quiet: true, again: true));
    }
  }

  void _toggle(String id) {
    setState(() {
      if (selected.contains(id)) {
        selected.remove(id);
      } else {
        selected.add(id);
      }
      picking = selected.isNotEmpty;
    });
  }

  Future<File?> _media(ChatPart part) {
    return _mediaFiles.putIfAbsent(part.id, () => _loadMedia(part));
  }

  Future<File?> _loadMedia(ChatPart part) async {
    final dir = await getTemporaryDirectory();
    final dest = '${dir.path}/${part.id}.${mediaExt(part)}';
    final existing = File(dest);
    if (await existing.exists() && await existing.length() > 0) return existing;
    final reply = await widget.session.command({'op': 'media', 'conv': widget.conv, 'id': part.id, 'dest': dest});
    if (reply['ok'] != true) return null;
    return File(dest);
  }

  Future<void> _playVoice(ChatPart part) async {
    final file = await _media(part);
    if (file == null) return;
    if (_playingVoice == part.id && play.playing) {
      await _voice.pause();
      if (mounted) {
        setState(() {
          play = PlayMark(id: part.id, position: play.position, duration: play.duration, playing: false);
        });
      }
      return;
    }
    if (_playingVoice == part.id && !play.playing) {
      await _voice.setPlaybackRate(_speed);
      await _voice.resume();
      if (mounted) setState(() => play = PlayMark(id: part.id, position: play.position, duration: play.duration, playing: true));
      return;
    }
    await _voice.stop();
    await _voice.setPlaybackRate(_speed);
    await _voice.play(DeviceFileSource(file.path));
    if (mounted) {
      setState(() {
        _playingVoice = part.id;
        _playingCircle = null;
        play = PlayMark(id: part.id, position: Duration.zero, duration: Duration(seconds: part.secs), playing: true);
      });
    }
  }

  Future<void> _seekVoice(ChatPart part, double turn) async {
    final file = await _media(part);
    if (file == null) return;
    if (_playingVoice != part.id) {
      await _voice.stop();
      await _voice.play(DeviceFileSource(file.path));
      _playingVoice = part.id;
    }
    final total = play.duration > Duration.zero ? play.duration : Duration(seconds: part.secs < 1 ? 1 : part.secs);
    final at = total * turn.clamp(0.0, 1.0);
    await _voice.seek(at);
    await _voice.resume();
    if (mounted) {
      setState(() {
        _playingCircle = null;
        play = PlayMark(id: part.id, position: at, duration: total, playing: true);
      });
    }
  }

  Future<void> _jumpTo(String id) async {
    _around = id;
    await _showLocal();
  }

  Future<void> _scrollTo(String id) async {
    if (!mounted) return;
    final index = messages.indexWhere((item) => item['id'] == id);
    if (index < 0 || !_list.hasClients) return;
    final reverseIndex = messages.length - 1 - index;
    await _list.animateTo(
      (reverseIndex * 96.0).clamp(0.0, _list.position.maxScrollExtent),
      duration: const Duration(milliseconds: 220),
      curve: Curves.easeOut,
    );
  }

  Future<void> _cycleSpeed() async {
    final next = nextSpeed(_speed);
    setState(() => _speed = next);
    await _voice.setPlaybackRate(next);
    await _queueVoice.setPlaybackRate(next);
  }

  Future<File> _shotFile(_Shot shot) async {
    final cached = _queueFiles[shot.id];
    if (cached != null && await cached.exists()) return cached;
    final dir = await getTemporaryDirectory();
    final ext = shot.kind == 'circle' || shot.kind == 'video' ? 'mp4' : shot.kind == 'photo' ? 'jpg' : 'm4a';
    final file = File('${dir.path}/queue-${shot.id}.$ext');
    await file.writeAsBytes(shot.bytes, flush: true);
    _queueFiles[shot.id] = file;
    return file;
  }

  Future<void> _playShot(_Shot shot) async {
    if (shot.kind != 'voice' && shot.kind != 'audio' && shot.kind != 'circle') return;
    final id = 'shot-${shot.id}';
    if (_queuePlaying == id) {
      await _queueVoice.stop();
      if (mounted) {
        setState(() {
          _queuePlaying = null;
          _queueMark = const PlayMark();
        });
      }
      return;
    }
    final file = await _shotFile(shot);
    if (shot.kind == 'circle') {
      if (!mounted) return;
      await showDialog<void>(
        context: context,
        barrierColor: ink,
        builder: (context) => GestureDetector(
          onTap: () => Navigator.pop(context),
          behavior: HitTestBehavior.opaque,
          child: Material(
            color: const Color(0x00000000),
            child: SizedBox.expand(
              child: Center(
                child: CirclePlayer(file: file, secs: shot.secs, mine: false, active: true, onClaim: () {}, speed: _speed, onSpeed: _cycleSpeed),
              ),
            ),
          ),
        ),
      );
      return;
    }
    await _queueVoice.stop();
    await _queueVoice.setPlaybackRate(_speed);
    await _queueVoice.play(DeviceFileSource(file.path));
    if (mounted) {
      setState(() {
        _queuePlaying = id;
        _queueMark = PlayMark(id: id, playing: true);
      });
    }
  }

  Future<void> _openBrowse() async {
    final born = (balance['born'] as num?)?.toInt() ?? 0;
    final id = await Navigator.push<String>(
      context,
      MaterialPageRoute(builder: (_) => BrowsePage(session: widget.session, conv: widget.conv, born: born)),
    );
    if (id != null && id.isNotEmpty) await _jumpTo(id);
  }

  Future<void> _refill() async {
    final cap = (balance['cap'] as num?)?.toInt() ?? 0;
    final peer = '${balance['peer'] ?? title}';
    await Navigator.push(
      context,
      MaterialPageRoute(builder: (_) => NearPage(session: widget.session, conv: widget.conv, peer: peer, floor: cap)),
    );
    balance = {};
    await _showLocal();
    if (mounted) unawaited(_refresh(quiet: true, again: true));
  }

  List<Map<String, dynamic>> get _picked => messages.where((item) => selected.contains('${item['id']}')).toList();

  bool get _pickedHasText => _picked.any((item) => '${item['text'] ?? ''}'.trim().isNotEmpty);

  bool get _pickedHasMedia => _picked.any((item) => partsOf(item).isNotEmpty);

  Future<void> _copySelected() async {
    final lines = _picked.map((item) => '${item['text'] ?? ''}'.trim()).where((line) => line.isNotEmpty).toList();
    if (lines.isEmpty) return;
    await Clipboard.setData(ClipboardData(text: lines.join('\n')));
    if (mounted) setState(() => error = uiCopy('Copied.'));
  }

  Future<void> _downloadSelected() async {
    final rows = <({ChatPart part, String message})>[];
    for (final message in _picked) {
      for (final part in partsOf(message)) {
        if (part.kind == 'forward') continue;
        rows.add((part: part, message: '${message['id']}'));
      }
    }
    if (rows.isEmpty || !mounted) return;
    final chosen = <String>{for (final row in rows) row.part.id};
    final go = await showModalBottomSheet<bool>(
      context: context,
      backgroundColor: ink,
      isScrollControlled: true,
      builder: (context) => _SaveSheet(
        parts: rows.map((row) => row.part).toList(),
        chosen: chosen,
        media: _media,
        player: _queueVoice,
        speed: _speed,
      ),
    );
    await _queueVoice.stop();
    if (mounted) {
      setState(() {
        _queuePlaying = null;
        _queueMark = const PlayMark();
      });
    }
    if (go != true) return;
    var saved = 0;
    var failed = 0;
    String? place;
    for (final row in rows) {
      if (!chosen.contains(row.part.id)) continue;
      final file = await _media(row.part);
      if (file == null) {
        failed += 1;
        continue;
      }
      final name = row.part.name.isEmpty ? '${row.part.id}.${mediaExt(row.part)}' : row.part.name;
      final where = await saveDownload(file.path, name, mimeOf(name));
      if (where == null) {
        failed += 1;
      } else {
        saved += 1;
        place = where;
      }
    }
    if (!mounted) return;
    final note = saved == 0
        ? uiCopy('Nothing was saved.')
        : failed == 0 && saved == 1
            ? uiCopy('Saved to ${place ?? 'Downloads'}.')
            : failed == 0
                ? uiCopy('Saved $saved files to Downloads.')
                : uiCopy('Saved $saved, and $failed could not be saved.');
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(note, style: const TextStyle(color: lime)),
        backgroundColor: ink,
        behavior: SnackBarBehavior.floating,
        margin: const EdgeInsets.fromLTRB(12, 0, 12, 88),
      ),
    );
  }

  Future<void> _forwardSelected() async {
    final ids = selected.toList();
    if (ids.isEmpty) return;
    final sent = await Navigator.push<bool>(
      context,
      MaterialPageRoute(builder: (_) => ForwardPage(session: widget.session, conv: widget.conv, ids: ids)),
    );
    if (sent == true && mounted) {
      setState(() {
        selected.clear();
        picking = false;
      });
    }
  }

  Future<void> _openParts(Map<String, dynamic> message, ChatPart tapped) async {
    final parts = partsOf(message).where((part) => part.kind == 'photo' || part.kind == 'video' || part.kind == 'circle').toList();
    if (parts.isEmpty) return;
    final files = <File>[];
    final kinds = <String>[];
    var index = 0;
    for (final part in parts) {
      final file = await _media(part);
      if (file == null) continue;
      if (part.id == tapped.id) index = files.length;
      files.add(file);
      kinds.add(part.kind);
    }
    if (!mounted || files.isEmpty) return;
    final mine = message['dir'] == 'out';
    final who = mine ? (mineName.isEmpty ? uiCopy('You') : mineName) : (title.isEmpty ? uiCopy('In person') : title);
    final when = whenLabel((message['at'] as num?)?.toInt() ?? 0);
    await Navigator.of(context).push(PageRouteBuilder<void>(
      transitionDuration: const Duration(milliseconds: 180),
      reverseTransitionDuration: const Duration(milliseconds: 140),
      pageBuilder: (_, __, ___) => MediaViewer(files: files, kinds: kinds, start: index, who: who, when: when),
      transitionsBuilder: (_, animation, __, child) => FadeTransition(opacity: animation, child: child),
    ));
  }

  @override
  Widget build(BuildContext context) {
    final nudge = balance['gift_nudge'] == true;
    final who = title.isEmpty ? uiCopy('In person') : title;
    final gone = balance['peer_gone'] == true;
    final emptyPad = loaded && ((balance['left'] as num?)?.toInt() ?? 0) == 0 && messages.every((item) => item['kind'] == 'service');
    final quiet = loaded && !gone && !emptyPad && messages.every(_hiddenService);
    final unit = unitOf(balance);
    return Scaffold(
      appBar: AppBar(
        titleSpacing: 0,
        toolbarHeight: 48,
        shape: const Border(bottom: BorderSide(color: lime, width: 2)),
        title: Swap(
          child: picking
              ? Text(uiCopy('${selected.length} selected'), key: const ValueKey('picking'))
              : Pressable(
                  key: const ValueKey('title'),
                  onTap: gone ? null : _openBrowse,
                  child: Row(
                    children: [
                      Flexible(child: Text(who, maxLines: 1, overflow: TextOverflow.ellipsis)),
                      const SizedBox(width: 6),
                      OnlineDot(online: balance['peer_online'] == true),
                    ],
                  ),
                ),
        ),
        actions: [
          Swap(
            child: picking
                ? Row(
                    key: const ValueKey('pick-actions'),
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      if (_pickedHasText) IconButton(onPressed: _copySelected, tooltip: uiCopy('Copy'), icon: const Icon(Icons.copy)),
                      if (_pickedHasMedia) IconButton(onPressed: _downloadSelected, tooltip: uiCopy('Download'), icon: const Icon(Icons.download_outlined)),
                      IconButton(onPressed: _forwardSelected, tooltip: uiCopy('Forward'), icon: const Icon(Icons.shortcut)),
                      IconButton(onPressed: _dropSelected, tooltip: uiCopy('Delete notes'), icon: const Icon(Icons.delete_outline)),
                      IconButton(onPressed: () => setState(() { selected.clear(); picking = false; }), tooltip: uiCopy('Cancel'), icon: const Icon(Icons.close)),
                    ],
                  )
                : IconButton(key: const ValueKey('refill'), onPressed: gone ? null : _refill, tooltip: uiCopy('Add ❍'), icon: const Icon(Icons.bluetooth)),
          ),
        ],
        bottom: PreferredSize(
          preferredSize: const Size.fromHeight(32),
          child: AnimatedOpacity(
            opacity: loaded ? 1 : 0,
            duration: luarMove,
            child: BalanceBar(balance: balance, aside: cost == null ? null : costAside(noteUnits(cost!, unit))),
          ),
        ),
      ),
      body: Stack(
        children: [
          Column(
            children: [
              Reveal(
                show: loaded && emptyPad,
                child: Padding(
                  padding: const EdgeInsets.all(16),
                  child: Text(uiCopy('This chat has no luarzinho yet. Meet again and add some.')),
                ),
              ),
              Reveal(
                show: '${balance['warning'] ?? ''}'.isNotEmpty,
                child: Container(
                  width: double.infinity,
                  padding: const EdgeInsets.all(12),
                  decoration: const BoxDecoration(border: Border(bottom: BorderSide(color: lime, width: 2))),
                  child: Text(uiCopy('${balance['warning']}')),
                ),
              ),
              Reveal(
                show: nudge,
                child: Container(
                  width: double.infinity,
                  padding: const EdgeInsets.all(12),
                  decoration: const BoxDecoration(border: Border(bottom: BorderSide(color: lime, width: 2))),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(uiCopy('Your side has much more luarzinho. A spare block can be handed over.')),
                      const SizedBox(height: 8),
                      OutlinedButton(
                        onPressed: gifting ? null : _gift,
                        child: Swap(
                          child: gifting
                              ? Row(
                                  key: const ValueKey('gifting'),
                                  mainAxisSize: MainAxisSize.min,
                                  children: [
                                    const LuarMotion(size: 16),
                                    const SizedBox(width: 8),
                                    Text(uiCopy('Handing over one block')),
                                  ],
                                )
                              : Text(uiCopy('Hand over one block'), key: const ValueKey('gift')),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
              Reveal(show: error.isNotEmpty, child: Padding(padding: const EdgeInsets.all(12), child: Text(error))),
              Expanded(
                child: RefreshIndicator(
                  color: lime,
                  backgroundColor: ink,
                  onRefresh: _pull,
                  notificationPredicate: (notification) {
                    if (notification.depth != 0) return false;
                    final metrics = notification.metrics;
                    if (metrics.axis != Axis.vertical) return false;
                    return metrics.extentAfter <= 0.0 || metrics.maxScrollExtent <= 0.0;
                  },
                  child: Swap(
                    duration: luarMove,
                    child: !loaded
                    ? ListView(
                        key: const ValueKey('opening'),
                        physics: const AlwaysScrollableScrollPhysics(),
                        children: [SizedBox(height: 160, child: Center(child: LuarMotion(size: 88, label: uiCopy('Opening this chat'))))],
                      )
                    : gone
                    ? ListView(
                        key: const ValueKey('gone'),
                        physics: const AlwaysScrollableScrollPhysics(),
                        children: [
                          Padding(
                            padding: const EdgeInsets.all(24),
                            child: Text(uiCopy('The other phone deleted this chat. Close it, and it will leave this phone too.'), textAlign: TextAlign.center),
                          ),
                        ],
                      )
                    : quiet
                        ? ListView(
                            key: const ValueKey('quiet'),
                            physics: const AlwaysScrollableScrollPhysics(),
                            children: [
                              Padding(padding: const EdgeInsets.all(24), child: Text(uiCopy('No notes in this chat yet.'), textAlign: TextAlign.center)),
                            ],
                          )
                        : ListView.builder(
                            key: const ValueKey('notes'),
                            controller: _list,
                            reverse: true,
                            physics: const AlwaysScrollableScrollPhysics(),
                            padding: const EdgeInsets.symmetric(vertical: 8),
                            itemCount: messages.length,
                            itemBuilder: (context, index) {
                              final message = messages[messages.length - 1 - index];
                              final id = '${message['id']}';
                              final status = '${message['status']}';
                              final inFlight = status == 'sending' || status == 'mailbox' || status == 'pending' || status == 'draft' || status == 'error';
                              return Arrive(
                                key: ValueKey(id),
                                play: _freshNotes.contains(id),
                                child: _Bubble(
                                message: message,
                                media: _media,
                                unit: unit,
                                picked: selected.contains(id),
                                hide: leaving.contains(id),
                                playingVoice: _playingVoice,
                                play: play,
                                playingCircle: _playingCircle,
                                speed: _speed,
                                onSpeed: picking ? null : _cycleSpeed,
                                onSeek: picking ? null : _seekVoice,
                                onCircle: picking ? null : (id) => setState(() => _playingCircle = id),
                                onPress: picking ? () => _toggle(id) : null,
                                onHold: gone ? null : () => _toggle(id),
                                onCancel: !gone && !picking && inFlight ? () => _cancel(id) : null,
                                onOpen: picking ? null : (part) => _openParts(message, part),
                                onVoice: picking ? null : _playVoice,
                                onFile: picking
                                    ? null
                                    : (part) async {
                                        final file = await _media(part);
                                        if (file != null) await openAttachment(file);
                                      },
                              ),
                              );
                            },
                          ),
                  ),
                ),
              ),
              Reveal(
                show: !gone,
                child: Container(
                padding: const EdgeInsets.fromLTRB(12, 8, 12, 12),
                decoration: const BoxDecoration(border: Border(top: BorderSide(color: lime, width: 2))),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Reveal(
                      show: attachments.isNotEmpty,
                      child: Column(
                        children: [
                      const SizedBox(height: 8),
                      SizedBox(
                        height: 96,
                        child: ReorderableListView.builder(
                          scrollDirection: Axis.horizontal,
                          buildDefaultDragHandles: false,
                          itemCount: attachments.length,
                          onReorderItem: (from, to) {
                            setState(() {
                              final shot = attachments.removeAt(from);
                              attachments.insert(to, shot);
                            });
                          },
                          itemBuilder: (context, index) {
                            final shot = attachments[index];
                            return ReorderableDragStartListener(
                              key: ValueKey(shot.id),
                              index: index,
                              child: Padding(
                                padding: const EdgeInsets.only(right: 8),
                                child: Stack(
                                  children: [
                                    _AttachPreview(
                                      shot: shot,
                                      playing: _queuePlaying == 'shot-${shot.id}',
                                      onPlay: () => _playShot(shot),
                                    ),
                                    Positioned(
                                      right: 0,
                                      top: 0,
                                      child: RemoveMark(
                                        enabled: !sending,
                                        onPressed: () {
                                          setState(() => attachments.removeAt(index));
                                          _onCompose();
                                        },
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                            );
                          },
                        ),
                      ),
                        ],
                      ),
                    ),
                    const SizedBox(height: 8),
                    AnimatedSize(
                      duration: luarMove,
                      curve: Curves.easeOutCubic,
                      alignment: Alignment.bottomCenter,
                      child: Swap(
                        child: recordingVoice || recordingCircle
                          ? Row(
                              key: const ValueKey('recording'),
                              children: [
                                TextButton(onPressed: () => recordingCircle ? _stopCircle(keep: false) : _stopVoice(keep: false), child: Text(uiCopy('Cancel'))),
                                const LuarMotion(size: 18),
                                const SizedBox(width: 8),
                                Expanded(child: Text(uiCopy(recordingCircle ? 'Recording a circle ${clockLabel(recordSecs)}' : 'Recording a voice message ${clockLabel(recordSecs)}'), style: const TextStyle(fontFeatures: [FontFeature.tabularFigures()]))),
                                TextButton(onPressed: recordingCircle ? _stopCircle : _stopVoice, child: Text(uiCopy('Done'))),
                              ],
                            )
                          : Row(
                              key: const ValueKey('compose'),
                              crossAxisAlignment: CrossAxisAlignment.end,
                              children: [
                                IconButton(
                                  visualDensity: VisualDensity.compact,
                                  onPressed: sending || compressing ? null : _attachMenu,
                                  tooltip: uiCopy('Attach'),
                                  icon: Swap(
                                    child: compressing
                                        ? const LuarMotion(key: ValueKey('compress'), size: 18)
                                        : const Icon(Icons.attach_file, key: ValueKey('attach'), color: lime),
                                  ),
                                ),
                                Expanded(
                                  child: TextField(
                                    controller: _text,
                                    scrollController: _compose,
                                    minLines: 1,
                                    maxLines: 6,
                                    keyboardType: TextInputType.multiline,
                                    textInputAction: TextInputAction.newline,
                                    textAlignVertical: TextAlignVertical.center,
                                    style: const TextStyle(height: 1.25, fontSize: 16),
                                    decoration: InputDecoration(
                                      hintText: uiCopy('Note'),
                                      hintStyle: TextStyle(color: lime.withValues(alpha: 0.35), height: 1.25, fontSize: 16),
                                      isDense: true,
                                      contentPadding: const EdgeInsets.symmetric(horizontal: 12, vertical: 12),
                                      border: const OutlineInputBorder(borderRadius: luarRadius, borderSide: BorderSide(color: lime, width: 2)),
                                      enabledBorder: const OutlineInputBorder(borderRadius: luarRadius, borderSide: BorderSide(color: lime, width: 2)),
                                      focusedBorder: const OutlineInputBorder(borderRadius: luarRadius, borderSide: BorderSide(color: lime, width: 2)),
                                    ),
                                  ),
                                ),
                                IconButton(
                                  visualDensity: VisualDensity.compact,
                                  onPressed: _canSend ? _sendText : null,
                                  icon: Swap(
                                    child: sending
                                        ? const SizedBox(key: ValueKey('sending'), width: 18, height: 18, child: LuarMotion(size: 18))
                                        : Icon(Icons.send, key: const ValueKey('send'), color: _canSend ? lime : lime.withValues(alpha: 0.35)),
                                  ),
                                ),
                              ],
                            ),
                      ),
                    ),
                  ],
                ),
              ),
              ),
            ],
          ),
          if (recordingCircle && _circleCam != null && _circleCam!.value.isInitialized)
            Positioned.fill(
              child: Arrive(
              child: ColoredBox(
                color: const Color(0xCC1E1E1E),
                child: Center(
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      SizedBox(
                        width: (MediaQuery.sizeOf(context).width - 48).clamp(240.0, 340.0),
                        height: (MediaQuery.sizeOf(context).width - 48).clamp(240.0, 340.0),
                        child: Stack(
                          fit: StackFit.expand,
                          children: [
                            ClipOval(
                              child: _circlePaused && _circleStill != null
                                  ? Image.memory(_circleStill!, fit: BoxFit.cover, gaplessPlayback: true)
                                  : CameraPreview(_circleCam!),
                            ),
                            AnimatedOpacity(
                              opacity: _circlePaused ? 1 : 0,
                              duration: luarQuick,
                              child: const Center(child: Icon(Icons.pause, color: lime, size: 56)),
                            ),
                          ],
                        ),
                      ),
                      const SizedBox(height: 16),
                      SizedBox(
                        width: (MediaQuery.sizeOf(context).width - 48).clamp(240.0, 340.0),
                        child: Row(
                          children: [
                            TextButton(onPressed: () => _stopCircle(keep: false), child: Text(uiCopy('Cancel'))),
                            const Spacer(),
                            IconButton(onPressed: _circlePaused ? null : _flipCircle, tooltip: uiCopy('Switch camera'), icon: Icon(Icons.cameraswitch, color: _circlePaused ? lime.withValues(alpha: 0.35) : lime)),
                            const Spacer(),
                            TextButton(onPressed: _stopCircle, child: Text(uiCopy('Done'))),
                          ],
                        ),
                      ),
                    ],
                  ),
                ),
              ),
              ),
            ),
        ],
      ),
    );
  }
}

class _Shot {
  const _Shot(this.id, this.kind, this.bytes, {this.name = '', this.secs = 0});
  final int id;
  final String kind;
  final Uint8List bytes;
  final String name;
  final int secs;
}

class _AttachPreview extends StatefulWidget {
  const _AttachPreview({required this.shot, required this.playing, required this.onPlay});
  final _Shot shot;
  final bool playing;
  final VoidCallback onPlay;

  @override
  State<_AttachPreview> createState() => _AttachPreviewState();
}

class _AttachPreviewState extends State<_AttachPreview> {
  Uint8List? _thumb;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    if (widget.shot.kind != 'circle' && widget.shot.kind != 'video') return;
    try {
      final dir = await getTemporaryDirectory();
      final file = File('${dir.path}/queue-${widget.shot.id}.mp4');
      if (!await file.exists()) await file.writeAsBytes(widget.shot.bytes, flush: true);
      final thumb = await VideoCompressor.getThumbnail(file.path, maxSide: 160);
      if (mounted) setState(() => _thumb = thumb);
    } catch (_) {}
  }

  @override
  Widget build(BuildContext context) {
    final shot = widget.shot;
    if (shot.kind == 'photo') {
      return ClipRRect(
        borderRadius: luarRadius,
        child: Image.memory(shot.bytes, width: 72, height: 72, fit: BoxFit.cover),
      );
    }
    final playable = shot.kind == 'circle' || shot.kind == 'voice' || shot.kind == 'audio';
    final icon = switch (shot.kind) {
      'video' => Icons.videocam_outlined,
      'circle' => Icons.radio_button_checked,
      'voice' => Icons.mic_none,
      'audio' => Icons.audiotrack,
      'forward' => Icons.shortcut,
      _ => Icons.insert_drive_file_outlined,
    };
    return Pressable(
      onTap: playable ? widget.onPlay : null,
      child: Container(
        width: 72,
        height: 88,
        decoration: BoxDecoration(border: Border.all(color: lime, width: 2), borderRadius: luarRadius),
        clipBehavior: Clip.antiAlias,
        child: Stack(
          fit: StackFit.expand,
          children: [
            if (_thumb != null)
              shot.kind == 'circle'
                  ? ClipOval(child: Image.memory(_thumb!, fit: BoxFit.cover))
                  : Image.memory(_thumb!, fit: BoxFit.cover)
            else
              Column(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  Swap(
                    child: Icon(
                      widget.playing ? Icons.pause : (playable ? Icons.play_arrow : icon),
                      key: ValueKey(widget.playing),
                      color: lime,
                      size: 22,
                    ),
                  ),
                  if (shot.kind == 'file' || shot.kind == 'audio')
                    Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 4),
                      child: Text(shot.name, maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(fontSize: 9)),
                    ),
                ],
              ),
            if (shot.kind == 'circle' || shot.secs > 0)
              Align(
                alignment: Alignment.bottomCenter,
                child: Text(clockLabel(shot.secs), style: const TextStyle(fontSize: 10, fontFeatures: [FontFeature.tabularFigures()])),
              ),
          ],
        ),
      ),
    );
  }
}

class _Bubble extends StatelessWidget {
  const _Bubble({
    required this.message,
    required this.media,
    required this.unit,
    required this.picked,
    required this.hide,
    required this.playingVoice,
    required this.play,
    required this.playingCircle,
    required this.speed,
    this.onSpeed,
    this.onPress,
    this.onHold,
    this.onCancel,
    this.onOpen,
    this.onVoice,
    this.onSeek,
    this.onCircle,
    this.onFile,
  });
  // onOpen receives the tapped photo, video, or circle.
  final Map<String, dynamic> message;
  final Future<File?> Function(ChatPart part) media;
  final int unit;
  final bool picked;
  final bool hide;
  final String? playingVoice;
  final PlayMark play;
  final String? playingCircle;
  final double speed;
  final VoidCallback? onSpeed;
  final VoidCallback? onPress;
  final VoidCallback? onHold;
  final VoidCallback? onCancel;
  final void Function(ChatPart part)? onOpen;
  final Future<void> Function(ChatPart part)? onVoice;
  final Future<void> Function(ChatPart part, double turn)? onSeek;
  final void Function(String id)? onCircle;
  final Future<void> Function(ChatPart part)? onFile;

  @override
  Widget build(BuildContext context) {
    final mine = message['dir'] == 'out';
    final kind = '${message['kind']}';
    final text = '${message['text']}';
    final status = '${message['status']}';
    if (kind == 'service') {
      if (text == 'need-gift' || text.startsWith('nick:') || text.startsWith('drop:')) return const SizedBox.shrink();
      final line = text.startsWith('gift:') ? uiCopy('A block of luarzinho changed hands.') : text;
      return Padding(padding: const EdgeInsets.symmetric(vertical: 8, horizontal: 12), child: Center(child: Text(line, textAlign: TextAlign.center)));
    }
    final foreground = mine ? ink : lime;
    final parts = partsOf(message);
    return Vanish(
      hide: hide,
      child: Semantics(
      selected: picked,
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: onPress,
        onLongPress: onHold,
        child: Stack(
          children: [
            Positioned(
              right: 0,
              top: 0,
              bottom: 0,
              width: 4,
              child: AnimatedOpacity(
                opacity: picked ? 1 : 0,
                duration: luarQuick,
                child: const ColoredBox(color: lime),
              ),
            ),
            Align(
              alignment: mine ? Alignment.centerRight : Alignment.centerLeft,
              child: Container(
                margin: const EdgeInsets.fromLTRB(16, 3, 16, 3),
                constraints: const BoxConstraints(maxWidth: 280),
                child: ChatBalloon(
                  mine: mine,
                  child: DefaultTextStyle(
                    style: TextStyle(color: foreground, fontSize: 16),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        if (kind == 'sticker') StickerMark(id: text, onInk: mine),
                        if (kind == 'image' || kind == 'bundle') _BundleBody(parts: parts, media: media, mine: mine, playingVoice: playingVoice, play: play, playingCircle: playingCircle, speed: speed, onSpeed: onSpeed, onOpen: onOpen, onVoice: onVoice, onSeek: onSeek, onCircle: onCircle, onFile: onFile),
                        if ((kind == 'bundle' || kind == 'image') && text.isNotEmpty) Text(text),
                        if (kind != 'sticker' && kind != 'image' && kind != 'bundle') Text(text),
                        const SizedBox(height: 4),
                        Swap(
                          child: Text(
                            noteMeta(
                              (message['at'] as num?)?.toInt() ?? 0,
                              mine ? status : '',
                              noteUnits((message['cost'] as num?)?.toInt() ?? 0, unit),
                            ),
                            key: ValueKey('$status-${message['at']}'),
                            style: TextStyle(color: foreground, fontSize: 11, fontFeatures: const [FontFeature.tabularFigures()]),
                          ),
                        ),
                        Reveal(
                          show: mine && (status == 'sending' || status == 'pending' || status == 'draft'),
                          child: Padding(padding: const EdgeInsets.only(top: 2), child: LuarMotion(size: 12, color: foreground)),
                        ),
                        Reveal(
                          show: onCancel != null,
                          child: GestureDetector(
                            onTap: onCancel,
                            child: Text(uiCopy('Cancel'), style: TextStyle(color: foreground, fontSize: 11, decoration: TextDecoration.underline)),
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
      ),
    );
  }
}

class _BundleBody extends StatelessWidget {
  const _BundleBody({
    required this.parts,
    required this.media,
    required this.mine,
    required this.playingVoice,
    required this.play,
    required this.playingCircle,
    required this.speed,
    this.onSpeed,
    this.onOpen,
    this.onVoice,
    this.onSeek,
    this.onCircle,
    this.onFile,
  });
  final List<ChatPart> parts;
  final Future<File?> Function(ChatPart part) media;
  final bool mine;
  final String? playingVoice;
  final PlayMark play;
  final String? playingCircle;
  final double speed;
  final VoidCallback? onSpeed;
  final void Function(ChatPart part)? onOpen;
  final Future<void> Function(ChatPart part)? onVoice;
  final Future<void> Function(ChatPart part, double turn)? onSeek;
  final void Function(String id)? onCircle;
  final Future<void> Function(ChatPart part)? onFile;

  @override
  Widget build(BuildContext context) {
    final visual = <int>[];
    for (var i = 0; i < parts.length; i++) {
      if (parts[i].kind == 'photo' || parts[i].kind == 'video') visual.add(i);
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (visual.isNotEmpty)
          Padding(
            padding: const EdgeInsets.only(bottom: 6),
            child: AlbumMosaic(
              count: visual.length,
              tile: (index) {
                final part = parts[visual[index]];
                return _PartThumb(part: part, media: media, onOpen: onOpen == null ? null : () => onOpen!(part));
              },
            ),
          ),
        for (final part in parts)
          if (part.kind == 'circle')
            Padding(
              padding: const EdgeInsets.only(bottom: 6),
              child: _CircleLoader(part: part, media: media, mine: mine, active: playingCircle == part.id, speed: speed, onSpeed: onSpeed, onClaim: onCircle == null ? null : () => onCircle!(part.id)),
            )
          else if (part.kind == 'voice' || part.kind == 'audio')
            _VoiceLoader(part: part, media: media, mine: mine, play: play, speed: speed, onSpeed: onSpeed, onVoice: onVoice, onSeek: onSeek)
          else if (part.kind == 'file')
            FileRow(name: part.name, mine: mine, onOpen: onFile == null ? null : () => onFile!(part))
          else if (part.kind == 'forward')
            _ForwardLoader(part: part, media: media, mine: mine, play: play, speed: speed, onSpeed: onSpeed, playingCircle: playingCircle, onVoice: onVoice, onSeek: onSeek, onCircle: onCircle),
      ],
    );
  }
}

final _thumbs = <String, Future<Uint8List?>>{};

Future<Uint8List?> _thumb(ChatPart part, File file) {
  return _thumbs.putIfAbsent(part.id, () async {
    try {
      return await VideoCompressor.getThumbnail(file.path, maxSide: 512);
    } catch (_) {
      return null;
    }
  });
}

class _PartThumb extends StatelessWidget {
  const _PartThumb({required this.part, required this.media, this.onOpen});
  final ChatPart part;
  final Future<File?> Function(ChatPart part) media;
  final VoidCallback? onOpen;

  @override
  Widget build(BuildContext context) {
    return FutureBuilder<File?>(
      future: media(part),
      builder: (context, snapshot) {
        final file = snapshot.data;
        if (file == null || part.kind == 'photo') {
          return MediaThumb(file: file, kind: part.kind, onOpen: onOpen);
        }
        return FutureBuilder<Uint8List?>(
          future: _thumb(part, file),
          builder: (context, thumb) => MediaThumb(file: file, kind: part.kind, onOpen: onOpen, thumb: thumb.data),
        );
      },
    );
  }
}

class _VoiceLoader extends StatelessWidget {
  const _VoiceLoader({required this.part, required this.media, required this.mine, required this.play, required this.speed, this.onSpeed, this.onVoice, this.onSeek});
  final ChatPart part;
  final Future<File?> Function(ChatPart part) media;
  final bool mine;
  final PlayMark play;
  final double speed;
  final VoidCallback? onSpeed;
  final Future<void> Function(ChatPart part)? onVoice;
  final Future<void> Function(ChatPart part, double turn)? onSeek;

  @override
  Widget build(BuildContext context) {
    return FutureBuilder<File?>(
      future: media(part),
      builder: (context, snapshot) {
        final file = snapshot.data;
        final bytes = file != null && file.existsSync() ? file.lengthSync() : 0;
        return VoiceBar(
          file: file,
          secs: part.secs,
          bytes: bytes,
          mine: mine,
          play: play,
          id: part.id,
          name: part.kind == 'audio' ? part.name : '',
          straight: part.kind == 'audio',
          speed: speed,
          onSpeed: onSpeed,
          onPlay: () => onVoice?.call(part),
          onSeek: (turn) => onSeek?.call(part, turn),
        );
      },
    );
  }
}

class _CircleLoader extends StatelessWidget {
  const _CircleLoader({required this.part, required this.media, required this.mine, required this.active, required this.speed, this.onSpeed, this.onClaim});
  final ChatPart part;
  final Future<File?> Function(ChatPart part) media;
  final bool mine;
  final bool active;
  final double speed;
  final VoidCallback? onSpeed;
  final VoidCallback? onClaim;

  @override
  Widget build(BuildContext context) {
    return FutureBuilder<File?>(
      future: media(part),
      builder: (context, snapshot) {
        final file = snapshot.data;
        if (file == null) {
          return CirclePlayer(file: null, secs: part.secs, mine: mine, active: active, onClaim: onClaim ?? () {}, speed: speed, onSpeed: onSpeed);
        }
        return FutureBuilder<Uint8List?>(
          future: _thumb(part, file),
          builder: (context, thumb) => CirclePlayer(
            file: file,
            secs: part.secs,
            mine: mine,
            active: active,
            thumb: thumb.data,
            speed: speed,
            onSpeed: onSpeed,
            onClaim: onClaim ?? () {},
          ),
        );
      },
    );
  }
}

class _ForwardLoader extends StatefulWidget {
  const _ForwardLoader({
    required this.part,
    required this.media,
    required this.mine,
    required this.play,
    required this.speed,
    this.onSpeed,
    this.playingCircle,
    this.onVoice,
    this.onSeek,
    this.onCircle,
  });
  final ChatPart part;
  final Future<File?> Function(ChatPart part) media;
  final bool mine;
  final PlayMark play;
  final double speed;
  final VoidCallback? onSpeed;
  final String? playingCircle;
  final Future<void> Function(ChatPart part)? onVoice;
  final Future<void> Function(ChatPart part, double turn)? onSeek;
  final void Function(String id)? onCircle;

  @override
  State<_ForwardLoader> createState() => _ForwardLoaderState();
}

class _ForwardLoaderState extends State<_ForwardLoader> {
  late final Future<_ForwardView> _view = _open();

  Future<_ForwardView> _open() async {
    final file = await widget.media(widget.part);
    if (file == null) return const _ForwardView(text: '', parts: []);
    final raw = await file.readAsBytes();
    return _unpackForward(raw, widget.part.id);
  }

  @override
  Widget build(BuildContext context) {
    final color = widget.mine ? ink : lime;
    return FutureBuilder<_ForwardView>(
      future: _view,
      builder: (context, snapshot) {
        final view = snapshot.data;
        if (view == null) return const SizedBox(height: 24, child: LuarMotion(size: 16));
        return Container(
          width: double.infinity,
          margin: const EdgeInsets.only(bottom: 6),
          padding: const EdgeInsets.fromLTRB(8, 6, 8, 6),
          decoration: BoxDecoration(border: Border(left: BorderSide(color: color, width: 2))),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(uiCopy('Forwarded'), style: TextStyle(color: color, fontSize: 12)),
              if (view.text.isNotEmpty) Padding(padding: const EdgeInsets.only(top: 4), child: Text(view.text, style: TextStyle(color: color, fontSize: 14))),
              if (view.parts.isNotEmpty)
                _BundleBody(
                  parts: view.parts,
                  media: (part) async => view.files[part.id],
                  mine: widget.mine,
                  playingVoice: widget.play.id,
                  play: widget.play,
                  playingCircle: widget.playingCircle,
                  speed: widget.speed,
                  onSpeed: widget.onSpeed,
                  onVoice: widget.onVoice,
                  onSeek: widget.onSeek,
                  onCircle: widget.onCircle,
                ),
            ],
          ),
        );
      },
    );
  }
}

class _ForwardView {
  const _ForwardView({required this.text, required this.parts, this.files = const {}});
  final String text;
  final List<ChatPart> parts;
  final Map<String, File> files;
}

Future<_ForwardView> _unpackForward(Uint8List raw, String seed) async {
  if (raw.length < 10 || raw[0] != 0x4c || raw[1] != 0x46 || raw[2] != 0x31) {
    return const _ForwardView(text: '', parts: []);
  }
  final data = ByteData.sublistView(raw);
  final textLen = data.getUint32(4, Endian.little);
  if (raw.length < 10 + textLen) return const _ForwardView(text: '', parts: []);
  final lines = <String>[];
  final own = utf8.decode(raw.sublist(8, 8 + textLen), allowMalformed: true).trim();
  if (own.isNotEmpty) lines.add(own);
  final count = data.getUint16(8 + textLen, Endian.little);
  var at = 10 + textLen;
  final parts = <ChatPart>[];
  final files = <String, File>{};
  final dir = await getTemporaryDirectory();
  for (var i = 0; i < count && at + 5 <= raw.length; i++) {
    final kind = raw[at];
    final len = data.getUint32(at + 1, Endian.little);
    at += 5;
    if (at + len > raw.length) break;
    final body = Uint8List.fromList(raw.sublist(at, at + len));
    at += len;
    if (kind == 1) {
      final line = utf8.decode(body, allowMalformed: true).trim();
      if (line.isNotEmpty) lines.add(line);
    } else if (kind == 6) {
      final nested = await _unpackBundle(body, '$seed-$i', dir.path);
      if (nested.text.isNotEmpty) lines.add(nested.text);
      parts.addAll(nested.parts);
      files.addAll(nested.files);
    }
  }
  return _ForwardView(text: lines.join('\n'), parts: parts, files: files);
}

Future<_ForwardView> _unpackBundle(Uint8List body, String seed, String dir) async {
  if (body.length < 10 || body[0] != 0x4c || body[1] != 0x42) return const _ForwardView(text: '', parts: []);
  final data = ByteData.sublistView(body);
  final textLen = data.getUint32(4, Endian.little);
  if (body.length < 10 + textLen) return const _ForwardView(text: '', parts: []);
  final text = utf8.decode(body.sublist(8, 8 + textLen), allowMalformed: true).trim();
  final count = data.getUint16(8 + textLen, Endian.little);
  var at = 10 + textLen;
  final parts = <ChatPart>[];
  final files = <String, File>{};
  const names = {1: 'photo', 2: 'video', 3: 'voice', 4: 'circle', 5: 'file', 6: 'audio', 7: 'forward'};
  for (var i = 0; i < count && at + 9 <= body.length; i++) {
    final kind = body[at];
    at += 1;
    final nameLen = data.getUint16(at, Endian.little);
    at += 2;
    if (at + nameLen + 6 > body.length) break;
    final name = utf8.decode(body.sublist(at, at + nameLen), allowMalformed: true);
    at += nameLen;
    final secs = data.getUint16(at, Endian.little);
    at += 2;
    final len = data.getUint32(at, Endian.little);
    at += 4;
    if (at + len > body.length) break;
    final bytes = body.sublist(at, at + len);
    at += len;
    final label = names[kind] ?? 'file';
    final id = '$seed-$i';
    if (label == 'forward') {
      final nested = await _unpackForward(Uint8List.fromList(bytes), id);
      if (nested.text.isNotEmpty) {
        parts.add(ChatPart(id: '$id-text', kind: 'file', name: nested.text));
      }
      parts.addAll(nested.parts);
      files.addAll(nested.files);
      continue;
    }
    final ext = label == 'photo' ? 'jpg' : label == 'video' || label == 'circle' ? 'mp4' : 'bin';
    final file = File('$dir/$id.$ext');
    await file.writeAsBytes(bytes, flush: true);
    files[id] = file;
    parts.add(ChatPart(id: id, kind: label, name: name, secs: secs));
  }
  return _ForwardView(text: text, parts: parts, files: files);
}

class _SaveSheet extends StatefulWidget {
  const _SaveSheet({
    required this.parts,
    required this.chosen,
    required this.media,
    required this.player,
    required this.speed,
  });
  final List<ChatPart> parts;
  final Set<String> chosen;
  final Future<File?> Function(ChatPart part) media;
  final AudioPlayer player;
  final double speed;

  @override
  State<_SaveSheet> createState() => _SaveSheetState();
}

class _SaveSheetState extends State<_SaveSheet> {
  String? playing;
  PlayMark mark = const PlayMark();
  StreamSubscription<void>? _done;
  StreamSubscription<Duration>? _pos;
  StreamSubscription<Duration>? _dur;

  @override
  void initState() {
    super.initState();
    _done = widget.player.onPlayerComplete.listen((_) {
      if (!mounted) return;
      setState(() {
        playing = null;
        mark = const PlayMark();
      });
    });
    _pos = widget.player.onPositionChanged.listen((position) {
      if (!mounted || playing == null) return;
      setState(() => mark = PlayMark(id: playing, position: position, duration: mark.duration, playing: true));
    });
    _dur = widget.player.onDurationChanged.listen((duration) {
      if (!mounted || playing == null) return;
      setState(() => mark = PlayMark(id: playing, position: mark.position, duration: duration, playing: mark.playing));
    });
  }

  @override
  void dispose() {
    unawaited(_done?.cancel() ?? Future<void>.value());
    unawaited(_pos?.cancel() ?? Future<void>.value());
    unawaited(_dur?.cancel() ?? Future<void>.value());
    super.dispose();
  }

  Future<void> _play(ChatPart part) async {
    final file = await widget.media(part);
    if (file == null) return;
    if (playing == part.id) {
      await widget.player.stop();
      if (mounted) {
        setState(() {
          playing = null;
          mark = const PlayMark();
        });
      }
      return;
    }
    await widget.player.stop();
    await widget.player.setPlaybackRate(widget.speed);
    await widget.player.play(DeviceFileSource(file.path));
    if (mounted) {
      setState(() {
        playing = part.id;
        mark = PlayMark(id: part.id, playing: true);
      });
    }
  }

  Future<void> _seek(ChatPart part, double turn) async {
    final total = mark.duration.inMilliseconds > 0 ? mark.duration : Duration(seconds: part.secs < 1 ? 1 : part.secs);
    await widget.player.seek(total * turn.clamp(0.0, 1.0));
  }

  @override
  Widget build(BuildContext context) {
    return SafeArea(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(uiCopy('Choose what to save')),
            const SizedBox(height: 12),
            SizedBox(
              height: MediaQuery.sizeOf(context).height * 0.55,
              child: _SaveMasonry(
                parts: widget.parts,
                chosen: widget.chosen,
                media: widget.media,
                play: mark,
                onToggle: (id) => setState(() {
                  if (widget.chosen.contains(id)) {
                    widget.chosen.remove(id);
                  } else {
                    widget.chosen.add(id);
                  }
                }),
                onPlay: _play,
                onSeek: _seek,
              ),
            ),
            const SizedBox(height: 12),
            FilledButton(
              onPressed: widget.chosen.isEmpty ? null : () => Navigator.pop(context, true),
              child: Text(uiCopy('Save chosen')),
            ),
            TextButton(
              onPressed: () {
                widget.chosen
                  ..clear()
                  ..addAll(widget.parts.map((part) => part.id));
                Navigator.pop(context, true);
              },
              child: Text(uiCopy('Save all')),
            ),
          ],
        ),
      ),
    );
  }
}

class _SaveMasonry extends StatelessWidget {
  const _SaveMasonry({
    required this.parts,
    required this.chosen,
    required this.media,
    required this.play,
    required this.onToggle,
    required this.onPlay,
    required this.onSeek,
  });
  final List<ChatPart> parts;
  final Set<String> chosen;
  final Future<File?> Function(ChatPart part) media;
  final PlayMark play;
  final void Function(String id) onToggle;
  final Future<void> Function(ChatPart part) onPlay;
  final Future<void> Function(ChatPart part, double turn) onSeek;

  double _height(ChatPart part) {
    return switch (part.kind) {
      'voice' || 'audio' => 118,
      'file' => 92,
      'circle' => 132,
      _ => 148,
    };
  }

  @override
  Widget build(BuildContext context) {
    final left = <ChatPart>[];
    final right = <ChatPart>[];
    var leftH = 0.0;
    var rightH = 0.0;
    for (final part in parts) {
      if (leftH <= rightH) {
        left.add(part);
        leftH += _height(part) + 8;
      } else {
        right.add(part);
        rightH += _height(part) + 8;
      }
    }
    Widget column(List<ChatPart> items) => Column(
          children: [
            for (final part in items)
              Padding(
                padding: const EdgeInsets.only(bottom: 8),
                child: _SaveTile(
                  part: part,
                  height: _height(part),
                  on: chosen.contains(part.id),
                  media: media,
                  play: play,
                  onToggle: () => onToggle(part.id),
                  onPlay: () => onPlay(part),
                  onSeek: (turn) => onSeek(part, turn),
                ),
              ),
          ],
        );
    return SingleChildScrollView(
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Expanded(child: column(left)),
          const SizedBox(width: 8),
          Expanded(child: column(right)),
        ],
      ),
    );
  }
}

class _SaveTile extends StatelessWidget {
  const _SaveTile({
    required this.part,
    required this.height,
    required this.on,
    required this.media,
    required this.play,
    required this.onToggle,
    required this.onPlay,
    required this.onSeek,
  });
  final ChatPart part;
  final double height;
  final bool on;
  final Future<File?> Function(ChatPart part) media;
  final PlayMark play;
  final VoidCallback onToggle;
  final VoidCallback onPlay;
  final ValueChanged<double> onSeek;

  @override
  Widget build(BuildContext context) {
    final audio = part.kind == 'voice' || part.kind == 'audio';
    final photo = part.kind == 'photo';
    return Pressable(
      onTap: onToggle,
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 120),
        height: height,
        decoration: BoxDecoration(
          border: photo ? null : Border.all(color: lime, width: 2),
          borderRadius: photo ? null : luarRadius,
          color: ink,
        ),
        clipBehavior: photo ? Clip.none : Clip.antiAlias,
        child: FutureBuilder<File?>(
          future: media(part),
          builder: (context, snapshot) {
            final file = snapshot.data;
            final bytes = file != null && file.existsSync() ? file.lengthSync() : 0;
            return Stack(
              fit: StackFit.expand,
              children: [
                if (file != null && photo)
                  Image.file(file, fit: BoxFit.cover)
                else if (file != null && (part.kind == 'circle' || part.kind == 'video'))
                  FutureBuilder<Uint8List?>(
                    future: _thumb(part, file),
                    builder: (context, thumb) => thumb.data == null
                        ? const ColoredBox(color: ink)
                        : part.kind == 'circle'
                            ? Center(child: ClipOval(child: Image.memory(thumb.data!, width: height - 16, height: height - 16, fit: BoxFit.cover)))
                            : Image.memory(thumb.data!, fit: BoxFit.cover),
                  )
                else if (audio)
                  Center(
                    child: LayoutBuilder(
                      builder: (context, box) => VoiceBar(
                        file: file,
                        secs: part.secs,
                        bytes: bytes,
                        mine: false,
                        play: play,
                        id: part.id,
                        name: part.kind == 'audio' ? part.name : '',
                        straight: part.kind == 'audio',
                        width: box.maxWidth,
                        onPlay: onPlay,
                        onSeek: onSeek,
                      ),
                    ),
                  )
                else
                  Center(
                    child: Text(
                      part.name.isEmpty ? uiCopy(part.kind) : part.name,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      textAlign: TextAlign.center,
                      style: const TextStyle(color: lime, fontSize: 12),
                    ),
                  ),
                if (part.kind == 'circle' && part.secs > 0)
                  Align(
                    alignment: Alignment.bottomCenter,
                    child: Text(clockLabel(part.secs), style: const TextStyle(color: lime, fontSize: 11)),
                  ),
                AnimatedOpacity(
                  opacity: on ? 1 : 0,
                  duration: luarQuick,
                  child: const Align(
                    alignment: Alignment.topRight,
                    child: Padding(
                      padding: EdgeInsets.all(6),
                      child: DecoratedBox(
                        decoration: BoxDecoration(color: ink, shape: BoxShape.circle),
                        child: Icon(Icons.check_circle, color: lime, size: 22),
                      ),
                    ),
                  ),
                ),
              ],
            );
          },
        ),
      ),
    );
  }
}
