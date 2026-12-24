import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:audioplayers/audioplayers.dart';
import 'package:camera/camera.dart';
import 'package:file_selector/file_selector.dart';
import 'package:flutter/material.dart';
import 'package:flutter_image_compress/flutter_image_compress.dart';
import 'package:image_picker/image_picker.dart';
import 'package:path_provider/path_provider.dart';
import 'package:permission_handler/permission_handler.dart';
import 'package:record/record.dart';
import 'package:video_compress_next/video_compress_next.dart';

import '../album.dart';
import '../format.dart';
import '../online_dot.dart';
import '../session.dart';
import '../theme.dart';
import '../widgets.dart';

class ChatPage extends StatefulWidget {
  const ChatPage({super.key, required this.session, required this.conv, required this.name});
  final Session session;
  final String conv;
  final String name;

  @override
  State<ChatPage> createState() => _ChatPageState();
}

class _ChatPageState extends State<ChatPage> {
  final _text = TextEditingController();
  Timer? _poll;
  Timer? _recordTick;
  Map<String, dynamic> balance = {};
  List<Map<String, dynamic>> messages = [];
  String error = '';
  String title = '';
  String mineName = '';
  int? cost;
  bool rename = false;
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
  final _recorder = AudioRecorder();
  bool recordingVoice = false;
  bool recordingCircle = false;
  int recordSecs = 0;
  CameraController? _circleCam;
  DateTime? _recordStarted;
  bool _holdVoice = false;
  bool _holdCircle = false;

  @override
  void initState() {
    super.initState();
    title = widget.name;
    _text.addListener(_onCompose);
    unawaited(widget.session.command({'op': 'hold', 'conv': widget.conv}));
    unawaited(_loadMine());
    _refresh();
    _poll = Timer.periodic(const Duration(seconds: 1), (_) => _refresh(quiet: true));
    _voice.onPlayerComplete.listen((_) {
      if (mounted) setState(() => _playingVoice = null);
    });
  }

  @override
  void dispose() {
    _poll?.cancel();
    _recordTick?.cancel();
    _text.dispose();
    unawaited(_voice.dispose());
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

  void _onCompose() {
    final generation = ++_previewGen;
    final body = _text.text;
    if (body.isEmpty && attachments.isEmpty) {
      setState(() => cost = null);
      return;
    }
    unawaited(_quote(generation, body, List<_Shot>.of(attachments)));
  }

  Future<void> _quote(int generation, String body, List<_Shot> shots) async {
    final kind = shots.isEmpty ? 'text' : 'bundle';
    final len = shots.isEmpty
        ? utf8.encode(body).length
        : bundleLen(
            utf8.encode(body).length,
            shots.map((shot) => BundlePartLen(kind: shot.kind, nameLen: utf8.encode(shot.name).length, bytes: shot.bytes.length)).toList(),
          );
    final reply = await widget.session.command({'op': 'preview', 'conv': widget.conv, 'kind': kind, 'len': len});
    if (!mounted || generation != _previewGen) return;
    if (reply['ok'] != true) {
      setState(() {
        error = uiCopy('${reply['error'] ?? ''}');
        cost = null;
      });
      return;
    }
    setState(() {
      cost = (reply['cost'] as num?)?.toInt() ?? 0;
      rename = reply['rename'] == true;
      error = '';
    });
  }

  Future<void> _refresh({bool quiet = false, bool again = false}) async {
    if (widget.session.meeting) return;
    await widget.session.command({'op': 'sync', 'conv': widget.conv});
    if (again) await widget.session.command({'op': 'sync', 'conv': widget.conv});
    await _showLocal(quiet: quiet);
    if (!mounted) return;
    await widget.session.command({'op': 'read', 'conv': widget.conv});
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
        balance['name'] == next['name'] &&
        balance['peer_online'] == next['peer_online'] &&
        balance['warning'] == next['warning'] &&
        balance['gift_nudge'] == next['gift_nudge'] &&
        balance['peer_gone'] == next['peer_gone'] &&
        balance['notes'] == next['notes'];
  }

  Future<void> _showLocal({bool quiet = false}) async {
    final reply = await widget.session.command({'op': 'messages', 'conv': widget.conv});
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
    setState(() {
      messages = nextMessages;
      balance = nextBalance;
      if (nextTitle.isNotEmpty) title = nextTitle;
      loaded = nextLoaded;
      _dropOnLeave = nextDrop;
      selected.removeWhere((id) => !messages.any((item) => item['id'] == id));
      if (selected.isEmpty) picking = false;
      error = '';
    });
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
    await _refresh();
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
    if (shots.isNotEmpty) {
      if (cost == null) {
        await _quote(_previewGen, body, shots);
        if (!mounted || cost == null) return;
      }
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
      unawaited(_refresh(quiet: true, again: true));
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

  bool _canAttach() {
    if (sending || compressing) return false;
    if (attachments.length >= bundleMaxParts) {
      setState(() => error = uiCopy('Keep a message to ten attachments.'));
      return false;
    }
    return true;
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
          ],
        ),
      ),
    );
    if (choice == 'photo') await _attachPhotos();
    if (choice == 'video') await _attachVideo();
    if (choice == 'file') await _attachFiles();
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

  Future<void> _attachFiles() async {
    if (!_canAttach()) return;
    final picked = await openFiles();
    if (picked.isEmpty || !mounted) return;
    final ready = <_Shot>[];
    for (final file in picked) {
      if (attachments.length + ready.length >= bundleMaxParts) break;
      final size = await file.length();
      if (size > _roomLeft()) {
        if (mounted) setState(() => error = uiCopy('That file is too large for one send.'));
        continue;
      }
      final bytes = await file.readAsBytes();
      if (bytes.isEmpty) continue;
      if (bytes.length > _roomLeft()) {
        if (mounted) setState(() => error = uiCopy('That file is too large for one send.'));
        continue;
      }
      ready.add(_Shot(_shotSeq++, 'file', bytes, name: file.name));
    }
    _addShots(ready);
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
      if (info.fileSize <= room && info.fileSize <= bundleMaxBytes) {
        final bytes = await File(path).readAsBytes();
        return _Shot(_shotSeq++, circle ? 'circle' : 'video', bytes, secs: secs, name: circle ? '' : path.split(RegExp(r'[\\/]')).last);
      }
    } catch (_) {}
    for (final side in [720, 480, 360, 240]) {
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
      if (recordSecs >= 60) unawaited(_stopVoice());
    });
  }

  Future<void> _stopVoice() async {
    _holdVoice = false;
    if (!recordingVoice) return;
    _recordTick?.cancel();
    final path = await _recorder.stop();
    final started = _recordStarted;
    setState(() {
      recordingVoice = false;
      recordSecs = 0;
    });
    if (path == null) return;
    final bytes = await File(path).readAsBytes();
    final secs = started == null ? 1 : DateTime.now().difference(started).inSeconds.clamp(1, 60);
    if (bytes.isEmpty) return;
    _addShots([_Shot(_shotSeq++, 'voice', bytes, secs: secs)]);
  }

  Future<void> _startCircle() async {
    if (!_canAttach() || recordingVoice || recordingCircle) return;
    _holdCircle = true;
    final cam = await Permission.camera.request();
    final mic = await Permission.microphone.request();
    if (!cam.isGranted || !mic.isGranted) {
      if (mounted) setState(() => error = uiCopy('luar needs the camera and the microphone for a circle.'));
      return;
    }
    final cameras = await availableCameras();
    if (cameras.isEmpty) {
      if (mounted) setState(() => error = uiCopy('This phone has no camera luar can use.'));
      return;
    }
    final front = cameras.cast<CameraDescription?>().firstWhere(
          (item) => item?.lensDirection == CameraLensDirection.front,
          orElse: () => cameras.first,
        ) ??
        cameras.first;
    final controller = CameraController(front, ResolutionPreset.medium, enableAudio: true);
    await controller.initialize();
    await controller.startVideoRecording();
    if (!_holdCircle) {
      try {
        await controller.stopVideoRecording();
      } catch (_) {}
      await controller.dispose();
      return;
    }
    _circleCam = controller;
    _recordStarted = DateTime.now();
    setState(() {
      recordingCircle = true;
      recordSecs = 0;
    });
    _recordTick?.cancel();
    _recordTick = Timer.periodic(const Duration(seconds: 1), (_) {
      if (!mounted) return;
      setState(() => recordSecs += 1);
      if (recordSecs >= 60) unawaited(_stopCircle());
    });
  }

  Future<void> _stopCircle() async {
    _holdCircle = false;
    if (!recordingCircle) return;
    _recordTick?.cancel();
    final controller = _circleCam;
    setState(() {
      recordingCircle = false;
      recordSecs = 0;
    });
    if (controller == null) return;
    XFile? clip;
    try {
      clip = await controller.stopVideoRecording();
    } catch (_) {}
    await controller.dispose();
    _circleCam = null;
    if (clip == null || !mounted) return;
    setState(() => compressing = true);
    try {
      final packed = await _fitVideo(clip.path, circle: true);
      if (packed != null) _addShots([packed]);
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
    await _refresh();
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
    await _refresh();
    if (mounted) setState(leaving.clear);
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
    if (_playingVoice == part.id) {
      await _voice.pause();
      if (mounted) setState(() => _playingVoice = null);
      return;
    }
    await _voice.stop();
    await _voice.play(DeviceFileSource(file.path));
    if (mounted) setState(() => _playingVoice = part.id);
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
        title: picking
            ? Text(uiCopy('${selected.length} selected'))
            : Row(
                children: [
                  Flexible(child: Text(who, maxLines: 1, overflow: TextOverflow.ellipsis)),
                  const SizedBox(width: 8),
                  OnlineDot(online: balance['peer_online'] == true),
                ],
              ),
        actions: picking
            ? [
                IconButton(onPressed: () => setState(() { selected.clear(); picking = false; }), tooltip: uiCopy('Cancel'), icon: const Icon(Icons.close)),
                IconButton(onPressed: _dropSelected, tooltip: uiCopy('Delete notes'), icon: const Icon(Icons.delete_outline)),
              ]
            : null,
        bottom: loaded
            ? PreferredSize(
                preferredSize: const Size.fromHeight(44),
                child: BalanceBar(balance: balance, aside: cost == null ? null : costAside(noteUnits(cost!, unit))),
              )
            : null,
      ),
      body: Stack(
        children: [
          Column(
            children: [
              if (loaded && emptyPad)
                Padding(
                  padding: const EdgeInsets.all(16),
                  child: Text(uiCopy('This chat has no luarzinho yet. Meet again and add some.')),
                ),
              if ('${balance['warning'] ?? ''}'.isNotEmpty)
                Container(
                  width: double.infinity,
                  padding: const EdgeInsets.all(12),
                  decoration: const BoxDecoration(border: Border(bottom: BorderSide(color: lime, width: 2))),
                  child: Text(uiCopy('${balance['warning']}')),
                ),
              if (nudge)
                Container(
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
                        child: gifting
                            ? Row(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  const LuarMotion(size: 16),
                                  const SizedBox(width: 8),
                                  Text(uiCopy('Handing over one block')),
                                ],
                              )
                            : Text(uiCopy('Hand over one block')),
                      ),
                    ],
                  ),
                ),
              if (error.isNotEmpty) Padding(padding: const EdgeInsets.all(12), child: Text(error)),
              Expanded(
                child: RefreshIndicator(
                  color: lime,
                  backgroundColor: ink,
                  onRefresh: () => _refresh(),
                  notificationPredicate: (notification) {
                    if (notification.depth != 0) return false;
                    final metrics = notification.metrics;
                    if (metrics.axis != Axis.vertical) return false;
                    return metrics.extentAfter <= 0.0 || metrics.maxScrollExtent <= 0.0;
                  },
                  child: !loaded
                    ? ListView(
                        physics: const AlwaysScrollableScrollPhysics(),
                        children: [SizedBox(height: 160, child: Center(child: LuarMotion(size: 88, label: uiCopy('Opening this chat'))))],
                      )
                    : gone
                    ? ListView(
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
                            physics: const AlwaysScrollableScrollPhysics(),
                            children: [
                              Padding(padding: const EdgeInsets.all(24), child: Text(uiCopy('No notes in this chat yet.'), textAlign: TextAlign.center)),
                            ],
                          )
                        : ListView.builder(
                            reverse: true,
                            physics: const AlwaysScrollableScrollPhysics(),
                            padding: const EdgeInsets.symmetric(vertical: 8),
                            itemCount: messages.length,
                            itemBuilder: (context, index) {
                              final message = messages[messages.length - 1 - index];
                              final id = '${message['id']}';
                              final status = '${message['status']}';
                              final inFlight = status == 'sending' || status == 'mailbox' || status == 'pending' || status == 'draft' || status == 'error';
                              return _Bubble(
                                key: ValueKey(id),
                                message: message,
                                media: _media,
                                unit: unit,
                                picked: selected.contains(id),
                                hide: leaving.contains(id),
                                playingVoice: _playingVoice,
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
                              );
                            },
                          ),
                ),
              ),
              if (gone)
                const SizedBox.shrink()
              else
              Container(
                padding: const EdgeInsets.fromLTRB(12, 8, 12, 12),
                decoration: const BoxDecoration(border: Border(top: BorderSide(color: lime, width: 2))),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    if (attachments.isNotEmpty) ...[
                      const SizedBox(height: 8),
                      SizedBox(
                        height: 88,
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
                                    _AttachPreview(shot: shot),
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
                    const SizedBox(height: 8),
                    SizedBox(
                      height: 56,
                      child: recordingVoice || recordingCircle
                          ? Row(
                              children: [
                                const LuarMotion(size: 18),
                                const SizedBox(width: 8),
                                Expanded(child: Text(uiCopy(recordingCircle ? 'Recording a circle ${clockLabel(recordSecs)}' : 'Recording a voice message ${clockLabel(recordSecs)}'), style: const TextStyle(fontFeatures: [FontFeature.tabularFigures()]))),
                                TextButton(onPressed: recordingCircle ? _stopCircle : _stopVoice, child: Text(uiCopy('Done'))),
                              ],
                            )
                          : Row(
                              children: [
                                IconButton(
                                  visualDensity: VisualDensity.compact,
                                  onPressed: sending || compressing ? null : _attachMenu,
                                  tooltip: uiCopy('Attach'),
                                  icon: compressing ? const LuarMotion(size: 18) : const Icon(Icons.attach_file, color: lime),
                                ),
                                GestureDetector(
                                  onLongPressStart: sending || compressing ? null : (_) { _holdCircle = true; _startCircle(); },
                                  onLongPressEnd: sending || compressing ? null : (_) => _stopCircle(),
                                  child: IconButton(
                                    visualDensity: VisualDensity.compact,
                                    onPressed: sending || compressing ? null : _startCircle,
                                    tooltip: uiCopy('Circle'),
                                    icon: const Icon(Icons.radio_button_checked, color: lime),
                                  ),
                                ),
                                Expanded(child: TextField(controller: _text, minLines: 1, maxLines: 4, decoration: InputDecoration(hintText: uiCopy('Note')))),
                                GestureDetector(
                                  onLongPressStart: sending || compressing ? null : (_) { _holdVoice = true; _startVoice(); },
                                  onLongPressEnd: sending || compressing ? null : (_) => _stopVoice(),
                                  child: IconButton(
                                    visualDensity: VisualDensity.compact,
                                    onPressed: sending || compressing ? null : _startVoice,
                                    tooltip: uiCopy('Voice'),
                                    icon: const Icon(Icons.mic_none, color: lime),
                                  ),
                                ),
                                IconButton(
                                  visualDensity: VisualDensity.compact,
                                  onPressed: sending || compressing ? null : _sendText,
                                  icon: sending
                                      ? const SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2, color: lime))
                                      : const Icon(Icons.send, color: lime),
                                ),
                              ],
                            ),
                    ),
                  ],
                ),
              ),
            ],
          ),
          if (recordingCircle && _circleCam != null && _circleCam!.value.isInitialized)
            Positioned.fill(
              child: ColoredBox(
                color: const Color(0xCC1E1E1E),
                child: Center(
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      ClipOval(
                        child: SizedBox(width: 240, height: 240, child: CameraPreview(_circleCam!)),
                      ),
                      const SizedBox(height: 16),
                      TextButton(onPressed: _stopCircle, child: Text(uiCopy('Done'))),
                    ],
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

class _AttachPreview extends StatelessWidget {
  const _AttachPreview({required this.shot});
  final _Shot shot;

  @override
  Widget build(BuildContext context) {
    if (shot.kind == 'photo') {
      return ClipRRect(
        borderRadius: luarRadius,
        child: Image.memory(shot.bytes, width: 72, height: 72, fit: BoxFit.cover),
      );
    }
    final icon = switch (shot.kind) {
      'video' => Icons.videocam_outlined,
      'circle' => Icons.radio_button_checked,
      'voice' => Icons.mic_none,
      _ => Icons.insert_drive_file_outlined,
    };
    return Container(
      width: 72,
      height: 72,
      decoration: BoxDecoration(border: Border.all(color: lime, width: 2), borderRadius: luarRadius),
      child: Column(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          Icon(icon, color: lime, size: 22),
          if (shot.kind == 'file')
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 4),
              child: Text(shot.name, maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(fontSize: 9)),
            ),
        ],
      ),
    );
  }
}

Widget _statusMark(String status, Color color) {
  final style = TextStyle(color: color, fontSize: 11);
  switch (status) {
    case 'sending':
    case 'pending':
    case 'draft':
      return LuarMotion(size: 12, color: color);
    case 'error':
      return Text(uiCopy('not delivered'), style: style);
    case 'mailbox':
      return Text(uiCopy('at the mailbox'), style: style);
    case 'sent':
      return Text(uiCopy('sent'), style: style);
    case 'held':
      return Text(uiCopy('on this phone'), style: style);
    case 'read':
      return Text(uiCopy('seen'), style: style);
    default:
      return const SizedBox.shrink();
  }
}

class _Bubble extends StatelessWidget {
  const _Bubble({
    super.key,
    required this.message,
    required this.media,
    required this.unit,
    required this.picked,
    required this.hide,
    required this.playingVoice,
    this.onPress,
    this.onHold,
    this.onCancel,
    this.onOpen,
    this.onVoice,
    this.onFile,
  });
  // onOpen receives the tapped photo, video, or circle.
  final Map<String, dynamic> message;
  final Future<File?> Function(ChatPart part) media;
  final int unit;
  final bool picked;
  final bool hide;
  final String? playingVoice;
  final VoidCallback? onPress;
  final VoidCallback? onHold;
  final VoidCallback? onCancel;
  final void Function(ChatPart part)? onOpen;
  final Future<void> Function(ChatPart part)? onVoice;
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
            if (picked)
              Positioned(
                left: mine ? null : 0,
                right: mine ? 0 : null,
                top: 0,
                bottom: 0,
                width: 4,
                child: const ColoredBox(color: lime),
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
                        if (kind == 'image' || kind == 'bundle') _BundleBody(parts: parts, media: media, mine: mine, playingVoice: playingVoice, onOpen: onOpen, onVoice: onVoice, onFile: onFile),
                        if ((kind == 'bundle' || kind == 'image') && text.isNotEmpty) Text(text),
                        if (kind != 'sticker' && kind != 'image' && kind != 'bundle') Text(text),
                        const SizedBox(height: 4),
                        if (mine)
                          Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              _statusMark(status, foreground),
                              if (onCancel != null && noteUnits((message['cost'] as num?)?.toInt() ?? 0, unit) > 0) ...[
                                const SizedBox(width: 8),
                                Text(notesLabel(noteUnits((message['cost'] as num?)?.toInt() ?? 0, unit)), style: TextStyle(color: foreground, fontSize: 11)),
                              ],
                              if (onCancel != null) ...[
                                const SizedBox(width: 8),
                                GestureDetector(
                                  onTap: onCancel,
                                  child: Text(uiCopy('Cancel'), style: TextStyle(color: foreground, fontSize: 11, decoration: TextDecoration.underline)),
                                ),
                              ],
                            ],
                          )
                        else if (noteUnits((message['cost'] as num?)?.toInt() ?? 0, unit) > 0)
                          Text(notesLabel(noteUnits((message['cost'] as num?)?.toInt() ?? 0, unit)), style: TextStyle(color: foreground, fontSize: 11)),
                        if (mine && onCancel == null && noteUnits((message['cost'] as num?)?.toInt() ?? 0, unit) > 0)
                          Text(notesLabel(noteUnits((message['cost'] as num?)?.toInt() ?? 0, unit)), style: TextStyle(color: foreground, fontSize: 11)),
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
  const _BundleBody({required this.parts, required this.media, required this.mine, required this.playingVoice, this.onOpen, this.onVoice, this.onFile});
  final List<ChatPart> parts;
  final Future<File?> Function(ChatPart part) media;
  final bool mine;
  final String? playingVoice;
  final void Function(ChatPart part)? onOpen;
  final Future<void> Function(ChatPart part)? onVoice;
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
              child: SizedBox(
                width: 168,
                height: 168,
                child: _PartThumb(part: part, media: media, circle: true, onOpen: onOpen == null ? null : () => onOpen!(part)),
              ),
            )
          else if (part.kind == 'voice')
            _VoiceLoader(part: part, media: media, mine: mine, playingVoice: playingVoice, onVoice: onVoice)
          else if (part.kind == 'file')
            FileRow(name: part.name, mine: mine, onOpen: onFile == null ? null : () => onFile!(part)),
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
  const _PartThumb({required this.part, required this.media, this.onOpen, this.circle = false});
  final ChatPart part;
  final Future<File?> Function(ChatPart part) media;
  final VoidCallback? onOpen;
  final bool circle;

  @override
  Widget build(BuildContext context) {
    return FutureBuilder<File?>(
      future: media(part),
      builder: (context, snapshot) {
        final file = snapshot.data;
        if (file == null || part.kind == 'photo') {
          return MediaThumb(file: file, kind: part.kind, onOpen: onOpen, circle: circle);
        }
        return FutureBuilder<Uint8List?>(
          future: _thumb(part, file),
          builder: (context, thumb) => MediaThumb(file: file, kind: part.kind, onOpen: onOpen, circle: circle, thumb: thumb.data),
        );
      },
    );
  }
}

class _VoiceLoader extends StatelessWidget {
  const _VoiceLoader({required this.part, required this.media, required this.mine, required this.playingVoice, this.onVoice});
  final ChatPart part;
  final Future<File?> Function(ChatPart part) media;
  final bool mine;
  final String? playingVoice;
  final Future<void> Function(ChatPart part)? onVoice;

  @override
  Widget build(BuildContext context) {
    return FutureBuilder<File?>(
      future: media(part),
      builder: (context, snapshot) => VoiceBar(
        file: snapshot.data,
        secs: part.secs,
        mine: mine,
        playingId: playingVoice,
        id: part.id,
        onPlay: () => onVoice?.call(part),
      ),
    );
  }
}
