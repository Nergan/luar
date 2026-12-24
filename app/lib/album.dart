import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:open_filex/open_filex.dart';
import 'package:video_player/video_player.dart';

import 'format.dart';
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

class VoiceBar extends StatefulWidget {
  const VoiceBar({super.key, required this.file, required this.secs, required this.mine, required this.playingId, required this.id, required this.onPlay});
  final File? file;
  final int secs;
  final bool mine;
  final String? playingId;
  final String id;
  final VoidCallback onPlay;

  @override
  State<VoiceBar> createState() => _VoiceBarState();
}

class _VoiceBarState extends State<VoiceBar> {
  @override
  Widget build(BuildContext context) {
    final color = widget.mine ? ink : lime;
    final playing = widget.playingId == widget.id;
    return SizedBox(
      width: 220,
      height: 44,
      child: Row(
        children: [
          IconButton(
            onPressed: widget.file == null ? null : widget.onPlay,
            icon: Icon(playing ? Icons.pause : Icons.play_arrow, color: color),
          ),
          Expanded(
            child: Container(
              height: 3,
              decoration: BoxDecoration(color: color.withValues(alpha: 0.35), borderRadius: BorderRadius.circular(2)),
            ),
          ),
          const SizedBox(width: 8),
          Text(clockLabel(widget.secs), style: TextStyle(color: color, fontSize: 12, fontFeatures: const [FontFeature.tabularFigures()])),
        ],
      ),
    );
  }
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

  @override
  void initState() {
    super.initState();
    _index = widget.start.clamp(0, widget.files.length - 1);
    _pages = PageController(initialPage: _index);
    _openVideo();
  }

  @override
  void dispose() {
    _video?.dispose();
    _pages.dispose();
    super.dispose();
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
    await controller.play();
    if (mounted) setState(() {});
  }

  @override
  Widget build(BuildContext context) {
    final kind = widget.kinds[_index];
    return Scaffold(
      backgroundColor: Colors.black,
      body: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: () => setState(() => _chrome = !_chrome),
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
                    child: SizedBox.expand(child: Image.file(file, fit: BoxFit.contain)),
                  );
                }
                final video = index == _index ? _video : null;
                if (video == null || !video.value.isInitialized) {
                  return const Center(child: LuarMotion(size: 36));
                }
                final player = VideoPlayer(video);
                if (itemKind == 'circle') {
                  return Center(
                    child: ClipOval(
                      child: SizedBox(width: 280, height: 280, child: FittedBox(fit: BoxFit.cover, child: SizedBox(width: video.value.size.width, height: video.value.size.height, child: player))),
                    ),
                  );
                }
                return Center(child: AspectRatio(aspectRatio: video.value.aspectRatio == 0 ? 1 : video.value.aspectRatio, child: player));
              },
            ),
            IgnorePointer(
              ignoring: !_chrome,
              child: AnimatedOpacity(
                opacity: _chrome ? 1 : 0,
                duration: const Duration(milliseconds: 140),
                child: SafeArea(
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
                        const SizedBox(height: 24),
                    ],
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
