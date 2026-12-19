import 'dart:math' as math;

import 'package:flutter/material.dart';

import 'format.dart';
import 'theme.dart';

class QrView extends StatelessWidget {
  const QrView({super.key, required this.modules, required this.width, this.light = lime, this.dark = ink});
  final List<int> modules;
  final int width;
  final Color light;
  final Color dark;

  @override
  Widget build(BuildContext context) {
    final dpr = MediaQuery.devicePixelRatioOf(context);
    return ClipRRect(
      borderRadius: luarRadius,
      child: ColoredBox(
        color: light,
        child: Padding(
          padding: const EdgeInsets.all(4),
          child: AspectRatio(
            aspectRatio: 1,
            child: CustomPaint(painter: _QrPainter(modules, width, light, dark, dpr)),
          ),
        ),
      ),
    );
  }
}

class _QrPainter extends CustomPainter {
  _QrPainter(this.modules, this.width, this.light, this.dark, this.dpr);
  final List<int> modules;
  final int width;
  final Color light;
  final Color dark;
  final double dpr;

  @override
  void paint(Canvas canvas, Size size) {
    const quiet = 4;
    final cells = width + quiet * 2;
    if (cells <= 0 || size.shortestSide <= 0) return;
    final scale = dpr <= 0 ? 1.0 : dpr;
    final physical = size.shortestSide * scale;
    final cellPx = math.max(1, (physical / cells).floor());
    final cell = cellPx / scale;
    final side = cells * cell;
    final origin = Offset(((size.width - side) / 2 * scale).round() / scale, ((size.height - side) / 2 * scale).round() / scale);
    final fill = Paint()
      ..color = light
      ..isAntiAlias = false;
    final mark = Paint()
      ..color = dark
      ..isAntiAlias = false;
    canvas.drawRect(origin & Size(side, side), fill);
    for (var y = 0; y < width; y++) {
      for (var x = 0; x < width; x++) {
        final index = y * width + x;
        if (index >= modules.length || modules[index] == 0) continue;
        canvas.drawRect(origin + Offset((x + quiet) * cell, (y + quiet) * cell) & Size(cell, cell), mark);
      }
    }
  }

  @override
  bool shouldRepaint(covariant _QrPainter old) => old.modules != modules || old.width != width || old.dpr != dpr;
}

class BalanceBar extends StatelessWidget {
  const BalanceBar({super.key, required this.balance});
  final Map<String, dynamic> balance;

  @override
  Widget build(BuildContext context) {
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
      decoration: const BoxDecoration(border: Border(bottom: BorderSide(color: lime, width: 2))),
      child: Text(paceLabel(balance), style: const TextStyle(fontSize: 13)),
    );
  }
}

class StickerMark extends StatelessWidget {
  const StickerMark({super.key, required this.id, this.onInk = false});
  final String id;
  final bool onInk;

  @override
  Widget build(BuildContext context) {
    final color = onInk ? ink : lime;
    return SizedBox(width: 72, height: 72, child: CustomPaint(painter: _StickerPainter(id, color)));
  }
}

class _StickerPainter extends CustomPainter {
  _StickerPainter(this.id, this.color);
  final String id;
  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    final paint = Paint()
      ..color = color
      ..style = PaintingStyle.stroke
      ..strokeWidth = 3;
    final fill = Paint()..color = color;
    final rect = Offset.zero & size;
    canvas.drawRect(rect.deflate(2), paint);
    final name = id.split(':').last;
    switch (name) {
      case 'sun':
        canvas.drawCircle(size.center(Offset.zero), size.width * 0.18, fill);
        for (var i = 0; i < 8; i++) {
          final angle = i * 3.14159 / 4;
          final inner = Offset(size.width / 2 + 16 * math.cos(angle), size.height / 2 + 16 * math.sin(angle));
          final outer = Offset(size.width / 2 + 28 * math.cos(angle), size.height / 2 + 28 * math.sin(angle));
          canvas.drawLine(inner, outer, paint);
        }
      case 'wave':
        final path = Path()..moveTo(10, size.height * 0.55);
        path.cubicTo(24, 20, 40, size.height - 10, size.width - 10, size.height * 0.4);
        canvas.drawPath(path, paint);
      case 'star':
        final path = Path();
        for (var i = 0; i < 10; i++) {
          final angle = -3.14159 / 2 + i * 3.14159 / 5;
          final radius = i.isEven ? 26.0 : 12.0;
          final point = Offset(size.width / 2 + radius * math.cos(angle), size.height / 2 + radius * math.sin(angle));
          if (i == 0) {
            path.moveTo(point.dx, point.dy);
          } else {
            path.lineTo(point.dx, point.dy);
          }
        }
        path.close();
        canvas.drawPath(path, paint);
      case 'arrow':
        canvas.drawLine(Offset(14, size.height / 2), Offset(size.width - 16, size.height / 2), paint);
        canvas.drawLine(Offset(size.width - 28, size.height / 2 - 12), Offset(size.width - 16, size.height / 2), paint);
        canvas.drawLine(Offset(size.width - 28, size.height / 2 + 12), Offset(size.width - 16, size.height / 2), paint);
      default:
        canvas.drawLine(Offset(18, size.height / 2), Offset(32, size.height - 22), paint);
        canvas.drawLine(Offset(32, size.height - 22), Offset(size.width - 16, 18), paint);
    }
  }

  @override
  bool shouldRepaint(covariant _StickerPainter old) => old.id != id || old.color != color;
}

/// Sizes [child] so it covers the parent, then clips the overflow.
///
/// A [FittedBox] would scale a camera texture with a transform. Android then
/// keeps the preview surface at the child's raw size, which here would be a
/// sliver, so the screen stays blank while frames still arrive.
class FrameCover extends StatelessWidget {
  const FrameCover({super.key, required this.aspect, required this.child});

  /// Width divided by height of [child] in the current orientation.
  final double aspect;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final safe = aspect <= 0 ? 1.0 : aspect;
    return ClipRect(
      child: LayoutBuilder(
        builder: (context, constraints) {
          final maxWidth = constraints.maxWidth;
          final maxHeight = constraints.maxHeight;
          if (!maxWidth.isFinite || !maxHeight.isFinite || maxWidth <= 0 || maxHeight <= 0) {
            return const SizedBox.shrink();
          }
          var width = maxWidth;
          var height = width / safe;
          if (height < maxHeight) {
            height = maxHeight;
            width = height * safe;
          }
          return OverflowBox(
            alignment: Alignment.center,
            minWidth: width,
            maxWidth: width,
            minHeight: height,
            maxHeight: height,
            child: SizedBox(width: width, height: height, child: child),
          );
        },
      ),
    );
  }
}

class PadSlider extends StatelessWidget {
  const PadSlider({super.key, required this.value, required this.maxBytes, required this.onChanged});
  final int value;
  final int maxBytes;
  final ValueChanged<int> onChanged;

  @override
  Widget build(BuildContext context) {
    final maxBytes = this.maxBytes < meetingPair ? meetingPair : this.maxBytes;
    final current = value.clamp(meetingPair, maxBytes);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        DecoratedBox(
          decoration: BoxDecoration(border: Border.all(color: lime, width: 2), borderRadius: luarRadius),
          child: SliderTheme(
            data: const SliderThemeData(
              activeTrackColor: lime,
              inactiveTrackColor: ink,
              thumbColor: lime,
              overlayColor: ink,
              trackHeight: 4,
            ),
            child: Slider(
              min: meetingPair.toDouble(),
              max: maxBytes.toDouble(),
              value: current.toDouble(),
              onChanged: maxBytes == meetingPair ? null : (raw) => onChanged(snapMeeting(raw.round(), maxBytes)),
            ),
          ),
        ),
        const SizedBox(height: 8),
        SizedBox(height: 36, child: _TickRow(maxBytes: maxBytes, onChanged: onChanged)),
      ],
    );
  }
}

class _TickRow extends StatelessWidget {
  const _TickRow({required this.maxBytes, required this.onChanged});
  final int maxBytes;
  final ValueChanged<int> onChanged;

  @override
  Widget build(BuildContext context) {
    final ticks = padTicks(maxBytes);
    return LayoutBuilder(
      builder: (context, box) {
        final span = (maxBytes - meetingPair).toDouble();
        var lastLabel = -80.0;
        final marks = <Widget>[];
        final limit = math.max(0.0, box.maxWidth - 56);
        for (final tick in ticks) {
          final x = span <= 0 ? 0.0 : (tick - meetingPair) / span * box.maxWidth;
          final showLabel = x - lastLabel >= 56;
          if (showLabel) lastLabel = x;
          marks.add(Positioned(
            left: (x - 28).clamp(0.0, limit).toDouble(),
            width: 56,
            child: GestureDetector(
              behavior: HitTestBehavior.opaque,
              onTap: () => onChanged(tick),
              child: Column(
                children: [
                  Container(width: 2, height: 8, color: lime),
                  if (showLabel) Text(bytesLabel(tick), style: const TextStyle(fontSize: 10), textAlign: TextAlign.center),
                ],
              ),
            ),
          ));
        }
        return Stack(clipBehavior: Clip.none, children: marks);
      },
    );
  }
}

/// A thick stroke that starts at the top center and walks clockwise around
/// the screen. [progress] is 0 to 1.
class EdgeProgress extends StatelessWidget {
  const EdgeProgress({super.key, required this.progress, required this.child});
  final double progress;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    return CustomPaint(
      foregroundPainter: _EdgePainter(progress.clamp(0.0, 1.0), MediaQuery.paddingOf(context)),
      child: child,
    );
  }
}

class _EdgePainter extends CustomPainter {
  _EdgePainter(this.progress, this.padding);
  final double progress;
  final EdgeInsets padding;

  @override
  void paint(Canvas canvas, Size size) {
    if (progress <= 0 || size.width <= 20 || size.height <= 20) return;
    const thickness = 18.0;
    final loop = edgeLoop(size, thickness / 2, padding);
    if (loop.computeMetrics().isEmpty) return;
    final metric = loop.computeMetrics().first;
    final walked = metric.extractPath(0, metric.length * progress);
    canvas.drawPath(
      walked,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = thickness
        ..strokeCap = StrokeCap.butt
        ..color = lime,
    );
  }

  @override
  bool shouldRepaint(covariant _EdgePainter old) => old.progress != progress || old.padding != padding;
}

Path edgeLoop(Size size, double inset, [EdgeInsets padding = EdgeInsets.zero]) {
  final left = inset + padding.left;
  final top = inset + padding.top;
  final right = size.width - inset - padding.right;
  final bottom = size.height - inset - padding.bottom;
  final mid = size.width / 2;
  return Path()
    ..moveTo(mid, top)
    ..lineTo(right, top)
    ..lineTo(right, bottom)
    ..lineTo(left, bottom)
    ..lineTo(left, top)
    ..lineTo(mid, top);
}

/// A centered note for an ordinary mismatch, faded in rather than flashed as a fault.
class CalmNotice extends StatefulWidget {
  const CalmNotice({super.key, required this.text});
  final String text;

  @override
  State<CalmNotice> createState() => _CalmNoticeState();
}

class _CalmNoticeState extends State<CalmNotice> with SingleTickerProviderStateMixin {
  late final AnimationController _enter;
  late final Animation<double> _curve;
  late final Animation<Offset> _slide;

  @override
  void initState() {
    super.initState();
    _enter = AnimationController(vsync: this, duration: const Duration(milliseconds: 480))..forward();
    _curve = CurvedAnimation(parent: _enter, curve: Curves.easeOutCubic);
    _slide = Tween<Offset>(begin: const Offset(0, 0.05), end: Offset.zero).animate(_curve);
  }

  @override
  void dispose() {
    _enter.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return FadeTransition(
      opacity: _curve,
      child: SlideTransition(
        position: _slide,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 28),
          child: DecoratedBox(
            decoration: BoxDecoration(
              color: ink,
              borderRadius: luarRadius,
              border: Border.all(color: lime, width: 2),
            ),
            child: Padding(
              padding: const EdgeInsets.all(20),
              child: Text(widget.text, textAlign: TextAlign.center, style: const TextStyle(color: lime, fontSize: 18)),
            ),
          ),
        ),
      ),
    );
  }
}

class MeetIcon extends StatelessWidget {
  const MeetIcon({super.key, required this.icon, required this.tooltip, this.onPressed});
  final IconData icon;
  final String tooltip;
  final VoidCallback? onPressed;

  @override
  Widget build(BuildContext context) {
    return Tooltip(
      message: tooltip,
      child: Material(
        color: ink,
        shape: const RoundedRectangleBorder(borderRadius: luarRadius, side: BorderSide(color: lime, width: 2)),
        child: InkWell(
          onTap: onPressed,
          borderRadius: const BorderRadius.all(Radius.circular(16)),
          child: SizedBox(height: 52, child: Icon(icon, color: lime)),
        ),
      ),
    );
  }
}

class DownloadFill extends StatelessWidget {
  const DownloadFill({super.key, required this.label, required this.progress});
  final String label;
  final double progress;

  @override
  Widget build(BuildContext context) {
    final fraction = progress.clamp(0.0, 1.0);
    const style = TextStyle(fontWeight: FontWeight.w600, fontSize: 16);
    Widget letters(Color color) => Center(child: Text(label, style: style.copyWith(color: color)));
    return ClipRRect(
      borderRadius: luarRadius,
      child: SizedBox(
        height: 52,
        width: double.infinity,
        child: Stack(
          fit: StackFit.expand,
          children: [
            const ColoredBox(color: ink),
            letters(lime),
            if (fraction > 0)
              ClipRect(
                clipper: _LeftClip(fraction),
                child: Stack(
                  fit: StackFit.expand,
                  children: [
                    const ColoredBox(key: Key('download-fill'), color: lime),
                    letters(ink),
                  ],
                ),
              ),
            DecoratedBox(
              decoration: BoxDecoration(
                border: Border.all(color: lime, width: 2),
                borderRadius: luarRadius,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

Future<bool> confirmForgetChat(BuildContext context, String name) {
  final who = name.trim().isEmpty ? 'This chat' : name.trim();
  return showDialog<bool>(
    context: context,
    builder: (context) => AlertDialog(
      title: const Text('Delete this chat?'),
      content: Text('$who stays on the other phone. This phone forgets it.'),
      actions: [
        TextButton(onPressed: () => Navigator.pop(context, false), child: const Text('Keep')),
        TextButton(onPressed: () => Navigator.pop(context, true), child: const Text('Delete')),
      ],
    ),
  ).then((yes) => yes == true);
}

class _LeftClip extends CustomClipper<Rect> {
  _LeftClip(this.fraction);
  final double fraction;

  @override
  Rect getClip(Size size) => Rect.fromLTWH(0, 0, size.width * fraction, size.height);

  @override
  bool shouldReclip(covariant _LeftClip old) => old.fraction != fraction;
}
