import 'dart:async';
import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';

import 'package:camera/camera.dart';
import 'package:flutter/material.dart';
import 'package:permission_handler/permission_handler.dart';
import 'package:sensors_plus/sensors_plus.dart';

import '../format.dart';
import '../scan_frame.dart';
import '../session.dart';
import '../theme.dart';
import '../widgets.dart';
import 'chat.dart';

enum _Step { pick, size, request, scanRequest, confirm, entropy, show, scanPad, matched }

class MeetPage extends StatefulWidget {
  const MeetPage({super.key, required this.session, this.conv = ''});
  final Session session;
  final String conv;

  @override
  State<MeetPage> createState() => _MeetPageState();
}

class _MeetPageState extends State<MeetPage> {
  _Step step = _Step.pick;
  String error = '';
  List<Map<String, dynamic>> presets = [];
  final _custom = TextEditingController();
  int chosen = 0;
  int seconds = 0;
  Uint8List? requestBytes;
  List<int> requestModules = const [];
  int requestWidth = 0;
  CameraController? camera;
  Timer? pump;
  Timer? frames;
  CameraLuma? pending;
  bool closing = false;
  int done = 0;
  int total = 0;
  int round = 0;
  int segment = 0;
  List<int> liveModules = const [];
  int liveWidth = 0;
  bool scanningPad = false;
  String matchedConv = '';

  @override
  void initState() {
    super.initState();
    unawaited(_loadPresets());
  }

  Future<void> _loadPresets() async {
    final reply = await widget.session.command({'op': 'presets'});
    final raw = reply['presets'];
    if (!mounted || raw is! List) return;
    setState(() {
      presets = raw.whereType<Map>().map((item) => Map<String, dynamic>.from(item)).toList();
    });
  }

  @override
  void dispose() {
    pump?.cancel();
    frames?.cancel();
    camera?.dispose();
    _custom.dispose();
    unawaited(widget.session.command({'op': 'cancel'}));
    widget.session.setMeeting(false);
    super.dispose();
  }

  Future<void> _beginReceive(int size) async {
    final reply = await widget.session.command({
      'op': 'start_receive',
      'size': size,
      'conv': widget.conv,
    });
    if (reply['ok'] != true) {
      setState(() => error = '${reply['error']}');
      return;
    }
    final modules = base64Decode('${reply['modules_b64']}');
    widget.session.setMeeting(true);
    setState(() {
      chosen = (reply['bytes'] as num?)?.toInt() ?? size;
      seconds = (reply['seconds'] as num?)?.toInt() ?? 0;
      requestModules = modules;
      requestWidth = (reply['width'] as num).toInt();
      step = _Step.request;
      error = '';
    });
  }

  Future<void> _openCamera({required bool pad}) async {
    try {
      await _openCameraInner(pad: pad);
    } catch (_) {
      if (mounted) setState(() => error = 'The camera did not start.');
    }
  }

  Future<void> _openCameraInner({required bool pad}) async {
    final allowed = await Permission.camera.request();
    if (!allowed.isGranted) {
      setState(() => error = 'Luar needs the camera for this meeting.');
      return;
    }
    final cameras = await availableCameras();
    if (cameras.isEmpty) {
      setState(() => error = 'This phone has no camera Luar can use.');
      return;
    }
    final back = cameras.cast<CameraDescription?>().firstWhere(
          (item) => item?.lensDirection == CameraLensDirection.back,
          orElse: () => cameras.first,
        ) ??
        cameras.first;
    final controller = CameraController(back, ResolutionPreset.veryHigh, enableAudio: false, imageFormatGroup: ImageFormatGroup.yuv420);
    await controller.initialize();
    await widget.session.bridge?.resetScan();
    scanningPad = pad;
    closing = false;
    camera = controller;
    widget.session.setMeeting(true);
    setState(() {
      step = pad ? _Step.scanPad : _Step.scanRequest;
      error = '';
      done = 0;
      total = 0;
    });
    await controller.startImageStream(_onCamera);
    pump?.cancel();
    pump = Timer.periodic(const Duration(milliseconds: 80), (_) => _pump());
  }

  void _onCamera(CameraImage image) {
    if (image.planes.isEmpty) return;
    final plane = image.planes.first;
    final luma = cameraLuma(
      bytes: plane.bytes,
      width: image.width,
      height: image.height,
      bytesPerRow: plane.bytesPerRow,
      bytesPerPixel: plane.bytesPerPixel ?? 1,
    );
    if (luma == null) return;
    pending = luma;
  }

  void _pump() {
    try {
      _readPending();
    } catch (_) {
      if (mounted) setState(() => error = 'The camera frame could not be read.');
    }
  }

  void _readPending() {
    final frame = pending;
    pending = null;
    final current = widget.session.bridge;
    if (current == null) return;
    if (frame != null) {
      current.submitFrame(frame.bytes, frame.width, frame.height, frame.stride, frame.pixel, scanningPad);
    }
    final result = current.pollScan();
    if (!mounted || closing) return;
    if (scanningPad) {
      setState(() {
        done = result.done;
        total = result.total;
      });
      if (result.complete) {
        closing = true;
        unawaited(_finishPad());
      }
      return;
    }
    final found = result.request;
    if (found != null && found.length == 42 && found[5] == 0) {
      closing = true;
      requestBytes = found;
      final size = found[22] | (found[23] << 8) | (found[24] << 16) | (found[25] << 24);
      unawaited(_stopCamera());
      setState(() {
        chosen = size;
        step = _Step.confirm;
      });
    }
  }

  Future<void> _finishPad() async {
    await _stopCamera();
    final reply = await widget.session.command({'op': 'finish_receive'});
    if (!mounted) return;
    if (reply['ok'] == true) {
      matchedConv = '${reply['conv']}';
      setState(() => step = _Step.matched);
    } else {
      closing = false;
      setState(() => error = '${reply['error']}');
    }
  }

  Future<void> _stopCamera() async {
    pump?.cancel();
    pump = null;
    final controller = camera;
    camera = null;
    if (mounted) setState(() {});
    if (controller == null) return;
    await Future<void>.delayed(Duration.zero);
    if (controller.value.isStreamingImages) {
      await controller.stopImageStream();
    }
    await controller.dispose();
  }

  Future<void> _confirmShow() async {
    final request = requestBytes;
    if (request == null) return;
    setState(() => step = _Step.entropy);
    final entropy = BytesBuilder();
    StreamSubscription<AccelerometerEvent>? motion;
    try {
      motion = accelerometerEventStream(samplingPeriod: SensorInterval.uiInterval).listen((event) {
        if (entropy.length > 4000) return;
        entropy.addByte((event.x * 16).round() & 0xff);
        entropy.addByte((event.y * 16).round() & 0xff);
        entropy.addByte((event.z * 16).round() & 0xff);
      });
    } catch (_) {}
    await Future<void>.delayed(const Duration(seconds: 2));
    await motion?.cancel();
    entropy.add(List<int>.generate(32, (_) => Random.secure().nextInt(256)));
    final reply = await widget.session.command({
      'op': 'start_show',
      'request_b64': base64Encode(request),
      'entropy_b64': base64Encode(entropy.toBytes()),
    });
    if (reply['ok'] != true) {
      setState(() {
        error = '${reply['error']}';
        step = _Step.confirm;
      });
      return;
    }
    final summary = Map<String, dynamic>.from(reply['summary'] as Map? ?? {});
    widget.session.setMeeting(true);
    setState(() {
      chosen = (summary['bytes'] as num?)?.toInt() ?? chosen;
      seconds = (summary['seconds'] as num?)?.toInt() ?? 0;
      step = _Step.show;
      error = '';
    });
    frames?.cancel();
    frames = Timer.periodic(const Duration(milliseconds: 80), (_) {
      unawaited(_tick());
    });
  }

  bool ticking = false;

  Future<void> _tick() async {
    if (ticking) return;
    ticking = true;
    try {
      final frame = await widget.session.bridge?.nextFrame();
      if (frame == null || !mounted) return;
      setState(() {
        liveModules = frame.modules;
        liveWidth = frame.width;
        segment = frame.segment;
        total = frame.total;
        round = frame.round;
      });
    } catch (_) {
      // The previous code stays up. The next tick tries again.
    } finally {
      ticking = false;
    }
  }

  Future<void> _finishShow() async {
    frames?.cancel();
    final reply = await widget.session.command({'op': 'finish_show'});
    widget.session.setMeeting(false);
    if (reply['ok'] != true) {
      setState(() => error = '${reply['error']}');
      return;
    }
    if (!mounted) return;
    _openChat('${reply['conv']}', '${reply['name'] ?? 'In person'}');
  }

  void _openChat(String conv, String name) {
    if (widget.conv.isNotEmpty) {
      Navigator.pop(context);
      return;
    }
    Navigator.pushReplacement(
      context,
      MaterialPageRoute(builder: (_) => ChatPage(session: widget.session, conv: conv, name: name.isEmpty ? 'In person' : name)),
    );
  }

  @override
  Widget build(BuildContext context) {
    if (step == _Step.show || step == _Step.scanPad || step == _Step.scanRequest) {
      return _cameraOrBoard();
    }
    return Scaffold(
      appBar: AppBar(title: const Text('Meet')),
      body: ListView(
        padding: const EdgeInsets.all(20),
        children: [
          if (error.isNotEmpty) ...[Text(error), const SizedBox(height: 12)],
          ..._body(),
        ],
      ),
    );
  }

  List<Widget> _body() {
    switch (step) {
      case _Step.pick:
        return [
          const Text('Stand close. One phone shows a still code, the other reads it, then the first phone shows the moving code.'),
          const SizedBox(height: 16),
          FilledButton(onPressed: () => setState(() => step = _Step.size), child: const Text('I will show the still code')),
          const SizedBox(height: 8),
          OutlinedButton(onPressed: () => _openCamera(pad: false), child: const Text('I will read their still code')),
        ];
      case _Step.size:
        return [
          const Text('You choose how much Luarzinho to record. The other phone can refuse.'),
          const SizedBox(height: 12),
          for (final preset in presets) ...[
            OutlinedButton(
              onPressed: () => _beginReceive((preset['bytes'] as num).toInt()),
              child: Text('${preset['label']} · ${meetingTime((preset['seconds'] as num).toInt())} · about ${preset['notes']} short notes'),
            ),
            const SizedBox(height: 8),
          ],
          TextField(controller: _custom, keyboardType: const TextInputType.numberWithOptions(decimal: true), decoration: const InputDecoration(labelText: 'Custom size in MB')),
          const SizedBox(height: 8),
          FilledButton(
            onPressed: () {
              final size = snapSize(_custom.text);
              if (size == null) {
                setState(() => error = 'Use a size from 0.25 MB to 25 MB. Luar snaps it to pairs of 128 KB.');
                return;
              }
              _beginReceive(size);
            },
            child: const Text('Use this size'),
          ),
        ];
      case _Step.request:
        return [
          Text('Hold this still. ${bytesLabel(chosen)}, ${meetingTime(seconds)}.'),
          const SizedBox(height: 12),
          ColoredBox(
            color: paper,
            child: Padding(
              padding: const EdgeInsets.all(16),
              child: QrView(modules: requestModules, width: requestWidth),
            ),
          ),
          const SizedBox(height: 12),
          const Text('When their screen starts moving, scan it. Do not photograph this code.'),
          const SizedBox(height: 12),
          FilledButton(onPressed: () => _openCamera(pad: true), child: const Text('Scan their moving code')),
        ];
      case _Step.confirm:
        return [
          Text('They asked for ${bytesLabel(chosen)}.'),
          const SizedBox(height: 8),
          const Text('Both phones will keep this pad. A photo of the next screen would copy it, so stay close and do not record it.'),
          const SizedBox(height: 12),
          FilledButton(onPressed: _confirmShow, child: const Text('Show the moving code')),
          const SizedBox(height: 8),
          OutlinedButton(
            onPressed: () {
              requestBytes = null;
              setState(() => step = _Step.pick);
            },
            child: const Text('Decline'),
          ),
        ];
      case _Step.entropy:
        return const [
          Text('Move the phone a little.'),
          SizedBox(height: 8),
          Text('Luar mixes that motion with the phone’s random generator. The microphone stays off.'),
        ];
      case _Step.matched:
        return [
          const Text('Luarzinho matches.', style: TextStyle(fontSize: 28, fontWeight: FontWeight.w600)),
          const SizedBox(height: 8),
          const Text('Ask them to tap Finish. The pad is already on this phone.'),
          const SizedBox(height: 16),
          FilledButton(
            onPressed: () async {
              widget.session.setMeeting(false);
              final conv = matchedConv.isEmpty ? await _latestConv() : matchedConv;
              if (!mounted) return;
              _openChat(conv, 'In person');
            },
            child: const Text('Open the chat'),
          ),
        ];
      default:
        return const [];
    }
  }

  Future<String> _latestConv() async {
    final reply = await widget.session.command({'op': 'list'});
    final raw = reply['chats'];
    if (raw is List && raw.isNotEmpty && raw.first is Map) {
      return '${(raw.first as Map)['conv']}';
    }
    return widget.conv;
  }

  Widget _cameraOrBoard() {
    if (step == _Step.show) {
      return Scaffold(
        backgroundColor: paper,
        body: SafeArea(
          child: Column(
            children: [
              const Padding(
                padding: EdgeInsets.all(16),
                child: Text('Keep this facing their camera. Tap Finish when they show a check.', style: TextStyle(color: black)),
              ),
              Expanded(
                child: liveWidth == 0
                    ? const Center(child: Text('Drawing the first code…', style: TextStyle(color: black)))
                    : QrView(modules: liveModules, width: liveWidth, light: paper, dark: black),
              ),
              Padding(
                padding: const EdgeInsets.all(16),
                child: Column(
                  children: [
                    Text('Block $segment of $total · pass $round', style: const TextStyle(color: black)),
                    const SizedBox(height: 8),
                    FilledButton(onPressed: _finishShow, child: const Text('Finish')),
                    if (error.isNotEmpty) Text(error, style: const TextStyle(color: black)),
                  ],
                ),
              ),
            ],
          ),
        ),
      );
    }
    final preview = camera;
    return Scaffold(
      backgroundColor: black,
      body: Stack(
        children: [
          if (preview != null && preview.value.isInitialized) CameraPreview(preview),
          Positioned(
            left: 16,
            right: 16,
            bottom: 24,
            child: Column(
              children: [
                Text(
                  scanningPad ? 'Read $done of $total blocks' : 'Looking for their still code',
                  style: const TextStyle(color: paper, fontSize: 18),
                ),
                if (error.isNotEmpty) ...[
                  const SizedBox(height: 8),
                  Text(error, style: const TextStyle(color: paper)),
                ],
                const SizedBox(height: 8),
                OutlinedButton(
                  onPressed: () async {
                    await _stopCamera();
                    await widget.session.command({'op': 'cancel'});
                    widget.session.setMeeting(false);
                    if (mounted) setState(() => step = _Step.pick);
                  },
                  child: const Text('Cancel'),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}
