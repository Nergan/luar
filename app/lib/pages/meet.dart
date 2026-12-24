import 'dart:async';
import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';

import 'package:camera/camera.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:permission_handler/permission_handler.dart';
import 'package:sensors_plus/sensors_plus.dart';

import '../format.dart';
import '../scan_frame.dart';
import '../session.dart';
import '../theme.dart';
import '../update.dart';
import '../widgets.dart';
import 'chat.dart';

enum _Phase { choose, show, scan, holdCheck, scanCheck, holdKept, scanKept }

enum _Look { pad, check, kept }

class MeetPage extends StatefulWidget {
  const MeetPage({super.key, required this.session, this.conv = '', this.size = 0, this.show = false, this.freeBytes = 0});
  final Session session;
  final String conv;
  final int size;
  final bool show;
  final int freeBytes;

  @override
  State<MeetPage> createState() => _MeetPageState();
}

class _MeetPageState extends State<MeetPage> {
  _Phase phase = _Phase.choose;
  String error = '';
  int ceiling = meetingCap;
  int chosen = 1024 * 1024;
  int free = 0;
  CameraController? camera;
  Timer? pump;
  Timer? frames;
  CameraLuma? pending;
  bool closing = false;
  bool ticking = false;
  int done = 0;
  int total = 0;
  int symbols = 0;
  int round = 0;
  int segment = 0;
  int holdMs = 280;
  double meter = 0;
  final scanGlide = Glide();
  String notice = '';
  List<int> liveModules = const [];
  int liveWidth = 0;
  _Look look = _Look.pad;

  @override
  void initState() {
    super.initState();
    free = widget.freeBytes;
    chosen = widget.size;
    if (widget.size > 0) {
      unawaited(widget.show ? _startShow() : _startScan());
    } else {
      unawaited(_prepareChooser());
    }
  }

  @override
  void dispose() {
    pump?.cancel();
    frames?.cancel();
    scanGlide.stop();
    camera?.dispose();
    unawaited(widget.session.command({'op': 'cancel'}));
    widget.session.setMeeting(false);
    super.dispose();
  }

  Future<void> _prepareChooser() async {
    final bytes = free > 0 ? free : await deviceFreeBytes();
    if (!mounted) return;
    final cap = meetingCeiling(bytes);
    setState(() {
      free = bytes;
      ceiling = cap;
      chosen = cap == 0 ? 0 : defaultMeeting(cap);
    });
  }

  Future<String> _nick() async {
    final reply = await widget.session.command({'op': 'profile'});
    final stored = '${reply['nick'] ?? ''}'.trim();
    if (!needsGuestName(stored)) return stored;
    final nick = guestName(Random().nextInt(1 << 31));
    await widget.session.command({'op': 'set_profile', 'nick': nick});
    return nick;
  }

  Future<Uint8List> _entropy() async {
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
    await Future<void>.delayed(const Duration(milliseconds: 400));
    await motion?.cancel();
    entropy.add(List<int>.generate(32, (_) => Random.secure().nextInt(256)));
    return entropy.toBytes();
  }

  Future<void> _startShow() async {
    frames?.cancel();
    setState(() {
      phase = _Phase.show;
      error = '';
      liveWidth = 0;
    });
    final entropy = await _entropy();
    final nick = await _nick();
    final reply = await widget.session.command({
      'op': 'start_show',
      'size': chosen,
      'conv': widget.conv,
      'nick': nick,
      'free': free,
      'entropy_b64': base64Encode(entropy),
    });
    if (!mounted) return;
    if (reply['ok'] != true) {
      setState(() => error = uiCopy('${reply['error']}'));
      return;
    }
    final summary = Map<String, dynamic>.from(reply['summary'] as Map? ?? {});
    widget.session.setMeeting(true);
    setState(() {
      chosen = (summary['bytes'] as num?)?.toInt() ?? chosen;
      total = 1 + chosen ~/ (64 * 1024);
    });
    frames = Timer.periodic(const Duration(milliseconds: 80), (_) {
      unawaited(_tick());
    });
    await _tick();
  }

  Future<void> _startScan() async {
    final nick = await _nick();
    final reply = await widget.session.command({
      'op': 'start_receive',
      'size': chosen,
      'conv': widget.conv,
      'nick': nick,
      'free': free,
    });
    if (!mounted) return;
    if (reply['ok'] != true) {
      setState(() {
        phase = _Phase.scan;
        error = '${reply['error']}';
      });
      return;
    }
    widget.session.setMeeting(true);
    setState(() {
      chosen = (reply['bytes'] as num?)?.toInt() ?? chosen;
      total = (reply['total'] as num?)?.toInt() ?? (1 + chosen ~/ (64 * 1024));
      done = 0;
      symbols = 0;
      error = '';
    });
    await _openCamera(_Look.pad);
  }

  Future<void> _openCamera(_Look next) async {
    try {
      await _openCameraInner(next);
    } catch (_) {
      if (mounted) setState(() => error = uiCopy('The camera did not start.'));
    }
  }

  Future<void> _openCameraInner(_Look next) async {
    frames?.cancel();
    await _stopCamera();
    final allowed = await Permission.camera.request();
    if (!allowed.isGranted) {
      setState(() => error = uiCopy('luar needs the camera for this meeting.'));
      return;
    }
    final cameras = await availableCameras();
    if (cameras.isEmpty) {
      setState(() => error = uiCopy('This phone has no camera luar can use.'));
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
    closing = false;
    look = next;
    camera = controller;
    widget.session.setMeeting(true);
    setState(() {
      phase = switch (next) {
        _Look.pad => _Phase.scan,
        _Look.check => _Phase.scanCheck,
        _Look.kept => _Phase.scanKept,
      };
      error = '';
    });
    await WidgetsBinding.instance.endOfFrame;
    if (!mounted || camera != controller) return;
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
      if (mounted) setState(() => error = uiCopy('The camera frame could not be read.'));
    }
  }

  void _readPending() {
    final frame = pending;
    pending = null;
    final current = widget.session.bridge;
    if (current == null || closing) return;
    if (frame != null) {
      current.submitFrame(frame.bytes, frame.width, frame.height, frame.stride, frame.pixel, look == _Look.pad);
    }
    final result = current.pollScan();
    if (!mounted || closing) return;
    if (result.failed) {
      closing = true;
      final text = uiCopy(result.error.isEmpty ? 'The meeting stopped.' : result.error);
      setState(() {
        if (text.contains('same mark')) {
          notice = text;
          error = '';
        } else {
          error = text;
          notice = '';
        }
      });
      unawaited(_stopCamera());
      return;
    }
    if (look == _Look.pad) {
      if (result.total > 0) total = result.total;
      done = result.done;
      symbols = result.symbols;
      if (mounted) setState(() {});
      scanGlide.aim(savedFraction(done, total), (value) {
        if (!mounted || phase != _Phase.scan || (meter - value).abs() < 0.001) return;
        setState(() => meter = value);
      });
      if (result.complete) {
        closing = true;
        unawaited(_showCheck());
      }
      return;
    }
    final found = result.payload;
    if (found == null || found.length < 6 || !_luar(found)) return;
    if (look == _Look.check && found[5] == 2) {
      closing = true;
      unawaited(_acceptCheck(found));
    } else if (look == _Look.kept && found[5] == 3) {
      closing = true;
      unawaited(_acceptKept(found));
    }
  }

  bool _luar(Uint8List bytes) {
    return bytes[0] == 0x4c && bytes[1] == 0x55 && bytes[2] == 0x41 && bytes[3] == 0x52;
  }

  Future<void> _showCheck() async {
    await _stopCamera();
    final reply = await widget.session.command({'op': 'check_qr'});
    if (!mounted) return;
    if (reply['ok'] != true) {
      closing = false;
      setState(() => error = uiCopy('${reply['error']}'));
      return;
    }
    final modules = base64Decode('${reply['modules_b64']}');
    setState(() {
      liveModules = modules;
      liveWidth = (reply['width'] as num).toInt();
      phase = _Phase.holdCheck;
      error = '';
    });
  }

  Future<void> _acceptCheck(Uint8List bytes) async {
    await _stopCamera();
    final reply = await widget.session.command({'op': 'finish_show', 'check_b64': base64Encode(bytes)});
    if (!mounted) return;
    if (reply['ok'] != true) {
      closing = false;
      setState(() => error = uiCopy('${reply['error']}'));
      return;
    }
    final modules = base64Decode('${reply['modules_b64']}');
    setState(() {
      liveModules = modules;
      liveWidth = (reply['width'] as num).toInt();
      phase = _Phase.holdKept;
      error = '';
      matchedName = '${reply['name'] ?? 'in person'}';
      matchedConv = '${reply['conv'] ?? widget.conv}';
    });
  }

  String matchedConv = '';
  String matchedName = 'in person';

  Future<void> _acceptKept(Uint8List bytes) async {
    await _stopCamera();
    final reply = await widget.session.command({'op': 'finish_receive', 'kept_b64': base64Encode(bytes)});
    if (!mounted) return;
    if (reply['ok'] != true) {
      closing = false;
      setState(() => error = uiCopy('${reply['error']}'));
      return;
    }
    widget.session.setMeeting(false);
    _openChat('${reply['conv']}', '${reply['name'] ?? 'in person'}');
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

  Future<void> _tick() async {
    if (ticking || phase != _Phase.show) return;
    ticking = true;
    try {
      final frame = await widget.session.bridge?.nextFrame();
      if (frame == null || !mounted || phase != _Phase.show) return;
      setState(() {
        liveModules = frame.modules;
        liveWidth = frame.width;
        segment = frame.segment;
        total = frame.total;
        round = frame.round;
        meter = 0;
      });
    } catch (_) {
      // The previous code stays up. The next tick tries again.
    } finally {
      ticking = false;
    }
  }

  void _openChat(String conv, String name) {
    if (widget.conv.isNotEmpty) {
      Navigator.pop(context);
      return;
    }
    Navigator.pushReplacement(
      context,
      MaterialPageRoute(builder: (_) => ChatPage(session: widget.session, conv: conv, name: name.isEmpty ? 'in person' : name)),
    );
  }

  Future<void> _begin(bool show) async {
    if (ceiling < meetingPair) {
      setState(() => error = uiCopy('Free some space. luar needs at least 256 kb plus a little left over.'));
      return;
    }
    if (show) {
      await _startShow();
    } else {
      await _startScan();
    }
  }

  @override
  Widget build(BuildContext context) {
    final page = phase == _Phase.show || phase == _Phase.holdCheck || phase == _Phase.holdKept
        ? _board()
        : phase == _Phase.scan || phase == _Phase.scanCheck || phase == _Phase.scanKept
            ? _camera()
            : _choose();
    final slot = phase == _Phase.show || phase == _Phase.holdCheck || phase == _Phase.holdKept
        ? 'board'
        : phase == _Phase.scan || phase == _Phase.scanCheck || phase == _Phase.scanKept
            ? 'camera'
            : 'choose';
    return Swap(duration: luarMove, child: KeyedSubtree(key: ValueKey(slot), child: page));
  }

  Widget _choose() {
    final room = ceiling >= meetingPair;
    return Scaffold(
      appBar: AppBar(title: Text(uiCopy(widget.conv.isEmpty ? 'New chat' : 'Add luarzinho'))),
      body: ListView(
        padding: const EdgeInsets.all(20),
        children: [
          Reveal(show: error.isNotEmpty, child: Padding(padding: const EdgeInsets.only(bottom: 12), child: Text(error))),
          if (room) ...[
            Text(uiCopy('${bytesLabel(chosen)} · ${meetingTime(meetingSeconds(chosen))} standing close.')),
            const SizedBox(height: 8),
            PadSlider(value: chosen, maxBytes: ceiling, onChanged: (value) => setState(() => chosen = value)),
            const SizedBox(height: 8),
            Text(uiCopy('Both phones must pick the same amount. The first block stops the meeting if they differ.')),
            const SizedBox(height: 16),
            Row(
              children: [
                Expanded(child: MeetIcon(icon: Icons.qr_code_2, tooltip: uiCopy('Show a code'), onPressed: () => _begin(true))),
                const SizedBox(width: 12),
                Expanded(child: MeetIcon(icon: Icons.photo_camera_outlined, tooltip: uiCopy('Scan a code'), onPressed: () => _begin(false))),
              ],
            ),
          ] else
            Text(uiCopy('Free some space. luar needs at least 256 kb plus a little left over.')),
        ],
      ),
    );
  }

  Widget _board() {
    final caption = switch (phase) {
      _Phase.holdCheck => uiCopy('Hold this still. When their screen shows a saved mark, scan it. The chat is not written on this phone yet.'),
      _Phase.holdKept => uiCopy('This phone has saved the pad. Keep this up until their chat opens.'),
      _ => '',
    };
    final pace = ((800 - holdMs) / (800 - 160)).clamp(0.0, 1.0);
    return EdgeProgress(
      progress: 0,
      child: Scaffold(
        backgroundColor: ink,
        body: SafeArea(
          child: Padding(
            padding: const EdgeInsets.fromLTRB(20, 16, 20, 12),
            child: Column(
              children: [
                Expanded(
                  child: Center(
                    child: SizedBox(
                      width: 240,
                      height: 240,
                      child: Swap(
                        duration: luarMove,
                        child: liveWidth == 0
                          ? Center(key: const ValueKey('drawing'), child: Text(uiCopy('Drawing the first code…'), style: const TextStyle(color: lime)))
                          : QrView(key: const ValueKey('code'), modules: liveModules, width: liveWidth),
                      ),
                    ),
                  ),
                ),
                Reveal(show: caption.isNotEmpty, child: Padding(padding: const EdgeInsets.only(top: 8), child: Text(caption, style: const TextStyle(color: lime)))),
                Reveal(
                  show: phase == _Phase.show,
                  child: Column(
                    children: [
                  const SizedBox(height: 4),
                  Text(uiCopy('Each code stays ${(holdMs / 1000).toStringAsFixed(2)} s'), style: const TextStyle(color: lime, fontSize: 12)),
                  SliderTheme(
                    data: const SliderThemeData(
                      activeTrackColor: lime,
                      inactiveTrackColor: ink,
                      thumbColor: lime,
                      overlayColor: ink,
                      trackHeight: 4,
                    ),
                    child: Slider(
                      min: 0,
                      max: 1,
                      value: pace,
                      onChanged: (next) {
                        final ms = (800 - next * (800 - 160)).round();
                        setState(() => holdMs = ms);
                        unawaited(widget.session.command({'op': 'set_hold', 'ms': ms}));
                      },
                    ),
                  ),
                  const Row(
                    children: [
                      Text('slower', style: TextStyle(color: lime, fontSize: 12)),
                      Spacer(),
                      Text('faster', style: TextStyle(color: lime, fontSize: 12)),
                    ],
                  ),
                    ],
                  ),
                ),
                const SizedBox(height: 8),
                Reveal(
                  show: phase == _Phase.show && total > 0,
                  child: FilledButton(onPressed: () => _openCamera(_Look.check), child: Text(uiCopy('Scan their check'))),
                ),
                Reveal(
                  show: phase == _Phase.holdCheck,
                  child: FilledButton(onPressed: () => _openCamera(_Look.kept), child: Text(uiCopy('Scan their saved mark'))),
                ),
                Reveal(
                  show: phase == _Phase.holdKept,
                  child: FilledButton(
                    onPressed: () {
                      widget.session.setMeeting(false);
                      _openChat(matchedConv, matchedName);
                    },
                    child: Text(uiCopy('Open the chat')),
                  ),
                ),
                Reveal(show: error.isNotEmpty, child: Padding(padding: const EdgeInsets.only(top: 8), child: Text(error, style: const TextStyle(color: lime)))),
                const SizedBox(height: 8),
                OutlinedButton(onPressed: () => Navigator.pop(context), child: Text(uiCopy('Cancel'))),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _camera() {
    final preview = camera;
    final live = preview != null && preview.value.isInitialized && notice.isEmpty ? preview : null;
    final turned = live?.value.deviceOrientation ?? DeviceOrientation.portraitUp;
    final landscape = turned == DeviceOrientation.landscapeLeft || turned == DeviceOrientation.landscapeRight;
    final buffer = live?.value.aspectRatio ?? 0.0;
    final picture = buffer <= 0 ? 1.0 : (landscape ? buffer : 1 / buffer);
    return EdgeProgress(
      progress: meter,
      child: Scaffold(
        backgroundColor: ink,
        body: Stack(
          fit: StackFit.expand,
          children: [
            if (live != null) Positioned.fill(child: FrameCover(aspect: picture, child: CameraPreview(live))),
            if (notice.isNotEmpty) Center(child: CalmNotice(text: notice)),
            AnimatedOpacity(
              opacity: error.isNotEmpty && notice.isEmpty ? 1 : 0,
              duration: luarMove,
              child: Center(child: Padding(padding: const EdgeInsets.all(28), child: Text(error, textAlign: TextAlign.center, style: const TextStyle(color: lime, fontSize: 18)))),
            ),
            Positioned(
              left: 24,
              right: 24,
              bottom: 44 + MediaQuery.paddingOf(context).bottom,
              child: OutlinedButton(
                style: OutlinedButton.styleFrom(
                  backgroundColor: const Color(0x00000000),
                  foregroundColor: lime,
                  side: const BorderSide(color: lime, width: 2),
                ),
                onPressed: () => Navigator.pop(context),
                child: Text(uiCopy('Cancel')),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
