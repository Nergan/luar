import 'dart:io';
import 'dart:math';
import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter/services.dart';
import 'package:open_filex/open_filex.dart';
import 'package:video_player/video_player.dart';

import 'format.dart';
import 'sound.dart';
import 'theme.dart';
import 'widgets.dart';

class ChatPart {
  const ChatPart({required this.id, required this.kind, this.name = '', this.secs = 0});
  final String id;
  final String kind;
  final String name;
  final int secs;
}

List<ChatPart> partsOf(Map<String, dynamic> message) {
  final raw = message['parts'];
  if (raw is List && raw.isNotEmpty) {
    return raw.whereType<Map>().map((item) {
      return ChatPart(
        id: '${item['id'] ?? ''}',
        kind: '${item['kind'] ?? 'photo'}',
        name: '${item['name'] ?? ''}',
        secs: (item['secs'] as num?)?.toInt() ?? 0,
      );
    }).where((part) => part.id.isNotEmpty).toList();
  }
  final photos = message['photos'];
  if (photos is List) {
    return photos.map((item) => ChatPart(id: '$item', kind: 'photo')).where((part) => part.id.isNotEmpty).toList();
  }
  final media = '${message['media'] ?? ''}';
  if (media.isNotEmpty && '${message['kind']}' == 'image') {
    return [ChatPart(id: media, kind: 'photo')];
  }
  return const [];
}

String mediaExt(ChatPart part) {
  switch (part.kind) {
    case 'photo':
      return 'jpg';
    case 'video':
    case 'circle':
      return 'mp4';
    case 'voice':
      return 'm4a';
    case 'audio':
      final dot = part.name.lastIndexOf('.');
      if (dot >= 0 && dot < part.name.length - 1) {
        return part.name.substring(dot + 1).replaceAll(RegExp(r'[^A-Za-z0-9]'), '');
      }
      return 'm4a';
    case 'forward':
      return 'fwd';
    default:
      final dot = part.name.lastIndexOf('.');
      if (dot >= 0 && dot < part.name.length - 1) {
        return part.name.substring(dot + 1).replaceAll(RegExp(r'[^A-Za-z0-9]'), '');
      }
      return 'bin';
  }
}

class RemoveMark extends StatelessWidget {
  const RemoveMark({super.key, required this.onPressed, this.enabled = true});
  final VoidCallback onPressed;
  final bool enabled;

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      width: 28,
      height: 28,
      child: IconButton(
        padding: EdgeInsets.zero,
        visualDensity: VisualDensity.compact,
        onPressed: enabled ? onPressed : null,
        tooltip: uiCopy('Remove attachment'),
        icon: Container(
          width: 20,
          height: 20,
          decoration: BoxDecoration(
            color: ink,
            shape: BoxShape.circle,
            border: Border.all(color: ink, width: 1),
          ),
          foregroundDecoration: BoxDecoration(
            shape: BoxShape.circle,
            border: Border.all(color: lime, width: 1),
          ),
          child: const Stack(
            alignment: Alignment.center,
            children: [
              Icon(Icons.close, color: ink, size: 14),
              Icon(Icons.close, color: lime, size: 12),
            ],
          ),
        ),
      ),
    );
  }
}

/// Telegram-like mosaic. Sizes stay fixed so a late thumbnail does not move the bubble.
class AlbumMosaic extends StatelessWidget {
  const AlbumMosaic({super.key, required this.count, required this.tile, this.width = 248});
  final int count;
  final Widget Function(int index) tile;
  final double width;

  @override
  Widget build(BuildContext context) {
    if (count <= 0) return const SizedBox.shrink();
    const gap = 2.0;
    if (count == 1) {
      return SizedBox(width: width, height: 180, child: tile(0));
    }
    if (count == 2) {
      final side = (width - gap) / 2;
      return SizedBox(
        width: width,
        height: side,
        child: Row(children: [
          SizedBox(width: side, height: side, child: tile(0)),
          const SizedBox(width: gap),
          SizedBox(width: side, height: side, child: tile(1)),
        ]),
      );
    }
    if (count == 3) {
      final left = width * 0.62;
      final right = width - left - gap;
      const height = 180.0;
      final half = (height - gap) / 2;
      return SizedBox(
        width: width,
        height: height,
        child: Row(children: [
          SizedBox(width: left, height: height, child: tile(0)),
          const SizedBox(width: gap),
          SizedBox(
            width: right,
            height: height,
            child: Column(children: [
              SizedBox(width: right, height: half, child: tile(1)),
              const SizedBox(height: gap),
              SizedBox(width: right, height: half, child: tile(2)),
            ]),
          ),
        ]),
      );
    }
    if (count == 4) {
      final side = (width - gap) / 2;
      return SizedBox(
        width: width,
        height: side * 2 + gap,
        child: Column(children: [
          Row(children: [
            SizedBox(width: side, height: side, child: tile(0)),
            const SizedBox(width: gap),
            SizedBox(width: side, height: side, child: tile(1)),
          ]),
          const SizedBox(height: gap),
          Row(children: [
            SizedBox(width: side, height: side, child: tile(2)),
            const SizedBox(width: gap),
            SizedBox(width: side, height: side, child: tile(3)),
          ]),
        ]),
      );
    }
    const cols = 3;
    final rows = (count + cols - 1) ~/ cols;
    final side = (width - gap * (cols - 1)) / cols;
    return SizedBox(
      width: width,
      height: side * rows + gap * (rows - 1),
      child: Column(
        children: [
          for (var row = 0; row < rows; row++) ...[
            if (row > 0) const SizedBox(height: gap),
            Row(
              children: [
                for (var col = 0; col < cols; col++) ...[
                  if (col > 0) const SizedBox(width: gap),
                  SizedBox(
                    width: side,
                    height: side,
                    child: row * cols + col < count ? tile(row * cols + col) : const SizedBox.shrink(),
                  ),
                ],
              ],
            ),
          ],
        ],
      ),
    );
  }
}

class MediaThumb extends StatelessWidget {
  const MediaThumb({
    super.key,
    required this.file,
    required this.kind,
    this.onOpen,
    this.circle = false,
    this.thumb,
  });
  final File? file;
  final String kind;
  final VoidCallback? onOpen;
  final bool circle;
  final Uint8List? thumb;

  @override
  Widget build(BuildContext context) {
    final child = file == null
        ? const ColoredBox(color: ink, child: Center(child: LuarMotion(size: 18)))
        : kind == 'photo'
            ? Image.file(file!, fit: BoxFit.cover, gaplessPlayback: true, width: double.infinity, height: double.infinity)
            : Stack(
                fit: StackFit.expand,
                children: [
                  if (thumb != null)
                    Image.memory(thumb!, fit: BoxFit.cover, gaplessPlayback: true)
                  else
                    const ColoredBox(color: ink),
                  Center(child: Icon(kind == 'circle' ? Icons.radio_button_checked : Icons.play_circle_outline, color: lime, size: 36)),
                ],
              );
    final clipped = circle ? ClipOval(child: child) : ClipRRect(borderRadius: BorderRadius.circular(4), child: child);
    return GestureDetector(onTap: onOpen, child: clipped);
  }
}

class PlayMark {
  const PlayMark({this.id, this.position = Duration.zero, this.duration = Duration.zero, this.playing = false});
  final String? id;
  final Duration position;
  final Duration duration;
  final bool playing;
}

class VoiceBar extends StatefulWidget {
  const VoiceBar({
    super.key,
    required this.file,
    required this.secs,
    required this.bytes,
    required this.mine,
    required this.play,
    required this.id,
    required this.onPlay,
    required this.onSeek,
    this.name = '',
    this.straight = false,
    this.speed = 1,
    this.onSpeed,
    this.width = 248,
  });
  final File? file;
  final int secs;
  final int bytes;
  final bool mine;
  final PlayMark play;
  final String id;
  final VoidCallback onPlay;
  final ValueChanged<double> onSeek;
  final String name;
  final bool straight;
  final double speed;
  final VoidCallback? onSpeed;
  final double width;

  @override
  State<VoiceBar> createState() => _VoiceBarState();
}

class _VoiceBarState extends State<VoiceBar> {
  List<int> peaks = const [];

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void didUpdateWidget(VoiceBar old) {
    super.didUpdateWidget(old);
    if (old.file?.path != widget.file?.path) _load();
  }

  Future<void> _load() async {
    final file = widget.file;
    if (file == null || widget.straight) return;
    final next = await soundPeaks(file.path);
    if (mounted) setState(() => peaks = next);
  }

  @override
  Widget build(BuildContext context) {
    final color = widget.mine ? ink : lime;
    final active = widget.play.id == widget.id;
    final duration = active && widget.play.duration > Duration.zero
        ? widget.play.duration
        : Duration(seconds: widget.secs < 1 ? 1 : widget.secs);
    final progress = active && duration.inMilliseconds > 0
        ? (widget.play.position.inMilliseconds / duration.inMilliseconds).clamp(0.0, 1.0)
        : 0.0;
    final shown = active ? widget.play.position.inSeconds : widget.secs;
    final size = widget.bytes > 0 ? _sizeLabel(widget.bytes) : '';
    return SizedBox(
      width: widget.width,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (widget.name.isNotEmpty)
            Padding(
              padding: const EdgeInsets.only(left: 8, bottom: 2),
              child: Text(widget.name, maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(color: color, fontSize: 13)),
            ),
          Row(
            children: [
              IconButton(
                onPressed: widget.file == null ? null : widget.onPlay,
                icon: Swap(
                  child: Icon(
                    active && widget.play.playing ? Icons.pause : Icons.play_arrow,
                    key: ValueKey(active && widget.play.playing),
                    color: color,
                  ),
                ),
              ),
              Expanded(
                child: SizedBox(
                  height: 36,
                  child: _ScrubTrack(
                    progress: progress,
                    color: color,
                    peaks: widget.straight ? const [] : peaks,
                    straight: widget.straight,
                    onSeek: widget.file == null ? null : widget.onSeek,
                  ),
                ),
              ),
            ],
          ),
          Padding(
            padding: const EdgeInsets.only(left: 12, bottom: 2),
            child: Row(
              children: [
                Text(
                  size.isEmpty ? clockLabel(shown) : '${clockLabel(shown)}, $size',
                  style: TextStyle(color: color, fontSize: 12, fontFeatures: const [FontFeature.tabularFigures()]),
                ),
                if (widget.onSpeed != null) ...[
                  const SizedBox(width: 8),
                  GestureDetector(
                    onTap: widget.onSpeed,
                    child: Text(speedLabel(widget.speed), style: TextStyle(color: color, fontSize: 12, fontWeight: FontWeight.w600)),
                  ),
                ],
              ],
            ),
          ),
        ],
      ),
    );
  }
}

String _sizeLabel(int bytes) {
  if (bytes < 1024) return '$bytes B';
  final kb = bytes / 1024;
  return '${kb.toStringAsFixed(kb >= 10 ? 0 : 1).replaceAll('.', ',')} KB';
}

class _ScrubTrack extends StatelessWidget {
  const _ScrubTrack({required this.progress, required this.color, required this.peaks, required this.straight, this.onSeek});
  final double progress;
  final Color color;
  final List<int> peaks;
  final bool straight;
  final ValueChanged<double>? onSeek;

  void _at(Offset local, double width) {
    if (onSeek == null || width <= 0) return;
    onSeek!((local.dx / width).clamp(0.0, 1.0));
  }

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (context, box) {
        return GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTapDown: (details) => _at(details.localPosition, box.maxWidth),
          onHorizontalDragUpdate: (details) => _at(details.localPosition, box.maxWidth),
          child: CustomPaint(
            painter: _TrackPainter(progress: progress, color: color, peaks: peaks, straight: straight),
            child: const SizedBox.expand(),
          ),
        );
      },
    );
  }
}

class _TrackPainter extends CustomPainter {
  const _TrackPainter({required this.progress, required this.color, required this.peaks, required this.straight});
  final double progress;
  final Color color;
  final List<int> peaks;
  final bool straight;

  @override
  void paint(Canvas canvas, Size size) {
    final played = Paint()..color = color;
    final rest = Paint()..color = color.withValues(alpha: 0.35);
    if (straight || peaks.isEmpty) {
      final y = size.height / 2;
      canvas.drawRRect(RRect.fromLTRBR(0, y - 2, size.width, y + 2, const Radius.circular(2)), rest);
      canvas.drawRRect(RRect.fromLTRBR(0, y - 2, size.width * progress, y + 2, const Radius.circular(2)), played);
    } else {
      final count = peaks.length;
      final gap = 2.0;
      final bar = max(1.5, (size.width - gap * (count - 1)) / count);
      for (var i = 0; i < count; i++) {
        final h = size.height * (peaks[i] / 100);
        final x = i * (bar + gap);
        final top = (size.height - h) / 2;
        final paint = (i + 0.5) / count <= progress ? played : rest;
        canvas.drawRRect(RRect.fromLTRBR(x, top, x + bar, top + h, const Radius.circular(1)), paint);
      }
    }
    final knob = Offset(size.width * progress, size.height / 2);
    canvas.drawCircle(knob, 6, Paint()..color = color);
  }

  @override
  bool shouldRepaint(covariant _TrackPainter old) => old.progress != progress || old.peaks != peaks || old.color != color;
}

class CirclePlayer extends StatefulWidget {
  const CirclePlayer({
    super.key,
    required this.file,
    required this.secs,
    required this.mine,
    required this.active,
    required this.onClaim,
    this.thumb,
    this.speed = 1,
    this.onSpeed,
  });
  final File? file;
  final int secs;
  final bool mine;
  final bool active;
  final VoidCallback onClaim;
  final Uint8List? thumb;
  final double speed;
  final VoidCallback? onSpeed;

  @override
  State<CirclePlayer> createState() => _CirclePlayerState();
}

class _CirclePlayerState extends State<CirclePlayer> with SingleTickerProviderStateMixin {
  VideoPlayerController? _video;
  bool _ready = false;
  int _shownMs = -1;
  bool _playing = false;
  Ticker? _ticker;

  @override
  void didUpdateWidget(CirclePlayer old) {
    super.didUpdateWidget(old);
    if (old.file?.path != widget.file?.path) {
      _drop();
    } else if (!widget.active && _video?.value.isPlaying == true) {
      _video?.pause();
    } else if (old.speed != widget.speed && _video != null) {
      _video!.setPlaybackSpeed(widget.speed);
    }
  }

  Future<void> _drop() async {
    await _video?.dispose();
    _video = null;
    _ready = false;
    _shownMs = -1;
    _playing = false;
    _ticker?.stop();
    if (mounted) setState(() {});
  }

  Future<void> _open() async {
    final file = widget.file;
    if (file == null || _video != null) return;
    final controller = VideoPlayerController.file(file);
    _video = controller;
    await controller.initialize();
    await controller.setLooping(false);
    await controller.setPlaybackSpeed(widget.speed);
    controller.addListener(_tick);
    if (mounted) setState(() => _ready = true);
  }

  void _tick() {
    final video = _video;
    if (!mounted || video == null) return;
    final ms = video.value.position.inMilliseconds;
    final playing = video.value.isPlaying;
    if (playing) {
      _ticker ??= createTicker((_) {
        if (mounted) setState(() {});
      });
      if (_ticker?.isActive != true) _ticker!.start();
    } else {
      _ticker?.stop();
    }
    if (playing == _playing && ms == _shownMs) return;
    _playing = playing;
    _shownMs = ms;
    setState(() {});
  }

  @override
  void dispose() {
    _ticker?.dispose();
    _video?.removeListener(_tick);
    _video?.dispose();
    super.dispose();
  }

  Future<void> _toggle() async {
    widget.onClaim();
    if (_video == null) await _open();
    final video = _video;
    if (video == null || !_ready) return;
    if (video.value.isPlaying) {
      await video.pause();
    } else {
      await video.play();
    }
    if (mounted) setState(() {});
  }

  Future<void> _seek(double turn) async {
    if (_video == null) await _open();
    final video = _video;
    if (video == null || !_ready) return;
    widget.onClaim();
    final total = video.value.duration;
    await video.seekTo(total * turn.clamp(0.0, 1.0));
    await video.play();
    if (mounted) setState(() {});
  }

  @override
  Widget build(BuildContext context) {
    final color = widget.mine ? ink : lime;
    final video = _video;
    final total = video?.value.duration ?? Duration(seconds: widget.secs);
    final position = video?.value.position ?? Duration.zero;
    final progress = total.inMilliseconds <= 0 ? 0.0 : (position.inMilliseconds / total.inMilliseconds).clamp(0.0, 1.0);
    final shown = video != null && _ready ? position.inSeconds : widget.secs;
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        SizedBox(
          width: 196,
          height: 196,
          child: GestureDetector(
            onTap: _toggle,
            onPanUpdate: (details) {
              final box = context.findRenderObject() as RenderBox?;
              if (box == null) return;
              final local = box.globalToLocal(details.globalPosition);
              final center = Offset(box.size.width / 2, box.size.height / 2);
              final angle = atan2(local.dy - center.dy, local.dx - center.dx);
              var turn = (angle + pi / 2) / (2 * pi);
              if (turn < 0) turn += 1;
              _seek(turn);
            },
            child: CustomPaint(
              painter: _RingPainter(progress: progress, color: color),
              child: Padding(
                padding: const EdgeInsets.all(10),
                child: ClipOval(
                  child: video == null || !_ready
                      ? Stack(
                          fit: StackFit.expand,
                          children: [
                            if (widget.thumb != null)
                              Image.memory(widget.thumb!, fit: BoxFit.cover, gaplessPlayback: true)
                            else
                              const ColoredBox(color: ink),
                            const Center(child: Icon(Icons.play_arrow, color: lime, size: 36)),
                          ],
                        )
                      : Stack(
                          fit: StackFit.expand,
                          children: [
                            FittedBox(
                              fit: BoxFit.cover,
                              child: SizedBox(width: video.value.size.width, height: video.value.size.height, child: VideoPlayer(video)),
                            ),
                            AnimatedOpacity(
                              opacity: _playing ? 0 : 1,
                              duration: luarQuick,
                              child: const Center(child: Icon(Icons.play_arrow, color: lime, size: 36)),
                            ),
                          ],
                        ),
                ),
              ),
            ),
          ),
        ),
        Padding(
          padding: const EdgeInsets.only(top: 4, left: 8),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(clockLabel(shown < 1 ? widget.secs : shown), style: TextStyle(color: color, fontSize: 12, fontFeatures: const [FontFeature.tabularFigures()])),
              if (widget.onSpeed != null) ...[
                const SizedBox(width: 8),
                GestureDetector(
                  onTap: widget.onSpeed,
                  child: Text(speedLabel(widget.speed), style: TextStyle(color: color, fontSize: 12, fontWeight: FontWeight.w600)),
                ),
              ],
            ],
          ),
        ),
      ],
    );
  }
}

class _RingPainter extends CustomPainter {
  const _RingPainter({required this.progress, required this.color});
  final double progress;
  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    final center = Offset(size.width / 2, size.height / 2);
    final radius = size.width / 2 - 4;
    final track = Paint()
      ..color = color.withValues(alpha: 0.28)
      ..style = PaintingStyle.stroke
      ..strokeWidth = 3;
    final played = Paint()
      ..color = color
      ..style = PaintingStyle.stroke
      ..strokeWidth = 3
      ..strokeCap = StrokeCap.round;
    canvas.drawCircle(center, radius, track);
    canvas.drawArc(Rect.fromCircle(center: center, radius: radius), -pi / 2, 2 * pi * progress, false, played);
    final angle = -pi / 2 + 2 * pi * progress;
    final knob = Offset(center.dx + radius * cos(angle), center.dy + radius * sin(angle));
    canvas.drawCircle(knob, 7, Paint()..color = color);
  }

  @override
  bool shouldRepaint(covariant _RingPainter old) => old.progress != progress || old.color != color;
}

class FileRow extends StatelessWidget {
  const FileRow({super.key, required this.name, required this.mine, required this.onOpen});
  final String name;
  final bool mine;
  final VoidCallback? onOpen;

  @override
  Widget build(BuildContext context) {
    final color = mine ? ink : lime;
    return InkWell(
      onTap: onOpen,
      child: SizedBox(
        width: 220,
        height: 44,
        child: Row(
          children: [
            Icon(Icons.insert_drive_file_outlined, color: color),
            const SizedBox(width: 8),
            Expanded(child: Text(name.isEmpty ? uiCopy('file') : name, maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(color: color, fontSize: 14))),
          ],
        ),
      ),
    );
  }
}

Future<void> openAttachment(File file) async {
  await OpenFilex.open(file.path);
}

class MediaViewer extends StatefulWidget {
  const MediaViewer({
    super.key,
    required this.files,
    required this.kinds,
    required this.start,
    required this.who,
    required this.when,
  });
  final List<File> files;
  final List<String> kinds;
  final int start;
  final String who;
  final String when;

  @override
  State<MediaViewer> createState() => _MediaViewerState();
}

class _MediaViewerState extends State<MediaViewer> {
  late final PageController _pages;
  late int _index;
  bool _chrome = true;
  VideoPlayerController? _video;
  double _speed = 1;

  @override
  void initState() {
    super.initState();
    _index = widget.start.clamp(0, widget.files.length - 1);
    _pages = PageController(initialPage: _index);
    _openVideo();
  }

  @override
  void dispose() {
    SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge);
    _video?.dispose();
    _pages.dispose();
    super.dispose();
  }

  void _setChrome(bool show) {
    setState(() => _chrome = show);
    SystemChrome.setEnabledSystemUIMode(show ? SystemUiMode.edgeToEdge : SystemUiMode.immersiveSticky);
  }

  Future<void> _openVideo() async {
    await _video?.dispose();
    _video = null;
    final kind = widget.kinds[_index];
    if (kind != 'video' && kind != 'circle') {
      if (mounted) setState(() {});
      return;
    }
    final controller = VideoPlayerController.file(widget.files[_index]);
    _video = controller;
    await controller.initialize();
    await controller.setLooping(kind == 'circle');
    await controller.setPlaybackSpeed(_speed);
    await controller.play();
    if (mounted) setState(() {});
  }

  Future<void> _cycleSpeed() async {
    setState(() => _speed = nextSpeed(_speed));
    await _video?.setPlaybackSpeed(_speed);
  }

  @override
  Widget build(BuildContext context) {
    final kind = widget.kinds[_index];
    final inset = ScreenPad.of(context);
    final size = MediaQuery.sizeOf(context);
    return OverflowBox(
      alignment: Alignment.topLeft,
      minWidth: size.width + inset.horizontal,
      maxWidth: size.width + inset.horizontal,
      minHeight: size.height + inset.vertical,
      maxHeight: size.height + inset.vertical,
      child: Transform.translate(
        offset: Offset(-inset.left, -inset.top),
        child: SizedBox(
          width: size.width + inset.horizontal,
          height: size.height + inset.vertical,
          child: Scaffold(
            backgroundColor: Colors.black,
            body: GestureDetector(
              behavior: HitTestBehavior.opaque,
              onTap: () => _setChrome(!_chrome),
              child: Stack(
                fit: StackFit.expand,
                children: [
                  PageView.builder(
                    controller: _pages,
                    itemCount: widget.files.length,
                    onPageChanged: (index) {
                      setState(() => _index = index);
                      _openVideo();
                    },
                    itemBuilder: (context, index) {
                      final file = widget.files[index];
                      final itemKind = widget.kinds[index];
                      if (itemKind == 'photo') {
                        return InteractiveViewer(
                          minScale: 1,
                          maxScale: 4,
                          child: SizedBox.expand(child: Image.file(file, fit: BoxFit.contain, width: double.infinity, height: double.infinity)),
                        );
                      }
                      final video = index == _index ? _video : null;
                      if (video == null || !video.value.isInitialized) {
                        return const Center(child: LuarMotion(size: 36));
                      }
                      final player = VideoPlayer(video);
                      if (itemKind == 'circle') {
                        final side = MediaQuery.sizeOf(context).shortestSide;
                        return Center(
                          child: ClipOval(
                            child: SizedBox(width: side, height: side, child: FittedBox(fit: BoxFit.cover, child: SizedBox(width: video.value.size.width, height: video.value.size.height, child: player))),
                          ),
                        );
                      }
                      return SizedBox.expand(
                        child: FittedBox(
                          fit: BoxFit.contain,
                          child: SizedBox(width: video.value.size.width, height: video.value.size.height, child: player),
                        ),
                      );
                    },
                  ),
                  IgnorePointer(
                    ignoring: !_chrome,
                    child: AnimatedOpacity(
                      opacity: _chrome ? 1 : 0,
                      duration: const Duration(milliseconds: 140),
                      child: Padding(
                        padding: inset,
                        child: Column(
                          children: [
                            Container(
                              color: const Color(0xCC1E1E1E),
                              padding: const EdgeInsets.fromLTRB(4, 4, 4, 8),
                              child: Row(
                                children: [
                                  IconButton(
                                    tooltip: uiCopy('Back'),
                                    onPressed: () => Navigator.of(context).pop(),
                                    icon: const Icon(Icons.arrow_back, color: lime),
                                  ),
                                  Expanded(
                                    child: Column(
                                      crossAxisAlignment: CrossAxisAlignment.start,
                                      children: [
                                        Text(widget.who, maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(color: lime, fontSize: 16)),
                                        Text(widget.when, maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(color: lime, fontSize: 12)),
                                      ],
                                    ),
                                  ),
                                  IconButton(
                                    tooltip: uiCopy('Close'),
                                    onPressed: () => Navigator.of(context).pop(),
                                    icon: const Icon(Icons.close, color: lime),
                                  ),
                                ],
                              ),
                            ),
                            const Spacer(),
                            if (kind == 'video' || kind == 'circle')
                              Padding(
                                padding: const EdgeInsets.only(bottom: 16),
                                child: GestureDetector(
                                  onTap: _cycleSpeed,
                                  child: Text(speedLabel(_speed), style: const TextStyle(color: lime, fontSize: 16, fontWeight: FontWeight.w600)),
                                ),
                              ),
                          ],
                        ),
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}
