import 'dart:async';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';

import 'format.dart';
import 'online_dot.dart';
import 'theme.dart';

/// System insets that the app shell already applied as padding.
class ScreenPad extends InheritedWidget {
  const ScreenPad({super.key, required this.inset, required super.child});
  final EdgeInsets inset;

  static EdgeInsets of(BuildContext context) => context.dependOnInheritedWidgetOfExactType<ScreenPad>()?.inset ?? EdgeInsets.zero;

  @override
  bool updateShouldNotify(ScreenPad old) => old.inset != inset;
}

class QrView extends StatelessWidget {
  const QrView({super.key, required this.modules, required this.width, this.light = lime, this.dark = ink});
  final List<int> modules;
  final int width;
  final Color light;
  final Color dark;

  @override
  Widget build(BuildContext context) {
    final dpr = MediaQuery.devicePixelRatioOf(context);
    return Center(
      child: AspectRatio(
        aspectRatio: 1,
        child: ClipRRect(
          borderRadius: luarRadius,
          child: ColoredBox(
            color: light,
            child: Padding(
              padding: const EdgeInsets.all(8),
              child: CustomPaint(painter: _QrPainter(modules, width, light, dark, dpr)),
            ),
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
  const BalanceBar({super.key, required this.balance, this.dense = false, this.aside});
  final Map<String, dynamic> balance;
  final bool dense;
  /// A cost line that stays on this fixed row, so the composer does not grow.
  final String? aside;

  @override
  Widget build(BuildContext context) {
    final fill = stockFill(balance);
    final stock = stockLabel(balance);
    final label = aside == null || aside!.isEmpty ? stock : '$stock · $aside';
    final height = dense ? 16.0 : 22.0;
    final font = dense ? 10.0 : 12.0;
    Widget letters(Color color) => Center(
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 6),
            child: FittedBox(
              fit: BoxFit.scaleDown,
              child: Text(
                label,
                maxLines: 1,
                style: TextStyle(color: color, fontSize: font, fontWeight: FontWeight.w600, fontFeatures: const [FontFeature.tabularFigures()]),
              ),
            ),
          ),
        );
    return Padding(
      padding: EdgeInsets.fromLTRB(dense ? 0 : 16, dense ? 6 : 2, dense ? 0 : 16, dense ? 0 : 6),
      child: ClipRRect(
        borderRadius: luarRadius,
        child: SizedBox(
          height: height,
          width: double.infinity,
          child: SoftAmount(
            value: fill,
            builder: (context, shown) => Stack(
              fit: StackFit.expand,
              children: [
                const ColoredBox(color: ink),
                letters(lime),
                if (shown > 0)
                  ClipRect(
                    clipper: _LeftClip(shown),
                    child: Stack(
                      fit: StackFit.expand,
                      children: [
                        const ColoredBox(color: lime),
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
        ),
      ),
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
    const thickness = 6.0;
    final loop = roundEdgeLoop(size, thickness / 2 + 8, 28, padding);
    if (loop.computeMetrics().isEmpty) return;
    final metric = loop.computeMetrics().first;
    final walked = metric.extractPath(0, metric.length * progress);
    canvas.drawPath(
      walked,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = thickness
        ..strokeCap = StrokeCap.round
        ..strokeJoin = StrokeJoin.round
        ..isAntiAlias = true
        ..color = lime,
    );
  }

  @override
  bool shouldRepaint(covariant _EdgePainter old) => old.progress != progress || old.padding != padding;
}

/// A rounded screen loop. It starts at the top center and walks clockwise.
Path roundEdgeLoop(Size size, double inset, double radius, [EdgeInsets padding = EdgeInsets.zero]) {
  final left = inset + padding.left;
  final top = inset + padding.top;
  final right = size.width - inset - padding.right;
  final bottom = size.height - inset - padding.bottom;
  final mid = size.width / 2;
  final bend = radius.clamp(0.0, math.min((right - left) / 2, (bottom - top) / 2)).toDouble();
  return Path()
    ..moveTo(mid, top)
    ..lineTo(right - bend, top)
    ..arcToPoint(Offset(right, top + bend), radius: Radius.circular(bend))
    ..lineTo(right, bottom - bend)
    ..arcToPoint(Offset(right - bend, bottom), radius: Radius.circular(bend))
    ..lineTo(left + bend, bottom)
    ..arcToPoint(Offset(left, bottom - bend), radius: Radius.circular(bend))
    ..lineTo(left, top + bend)
    ..arcToPoint(Offset(left + bend, top), radius: Radius.circular(bend))
    ..lineTo(mid, top);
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
              child: Text(uiCopy(widget.text), textAlign: TextAlign.center, style: const TextStyle(color: lime, fontSize: 18)),
            ),
          ),
        ),
      ),
    );
  }
}

enum LuarMotionKind { seek, answer, turn }

/// A fixed-size lime mark. [seek] is two phones looking, [answer] is one phone
/// waiting on the other, and [turn] is work still in progress. The box does not
/// change size while it plays, so the words around it stay where they are.
class LuarMotion extends StatefulWidget {
  const LuarMotion({super.key, this.kind = LuarMotionKind.turn, this.size = 88, this.color = lime, this.label = ''});
  final LuarMotionKind kind;
  final double size;
  final Color color;
  final String label;

  @override
  State<LuarMotion> createState() => _LuarMotionState();
}

class _LuarMotionState extends State<LuarMotion> with SingleTickerProviderStateMixin {
  late final AnimationController _play;
  final _stroke = Paint()
    ..style = PaintingStyle.stroke
    ..strokeCap = StrokeCap.round;
  final _fill = Paint()..style = PaintingStyle.fill;

  @override
  void initState() {
    super.initState();
    _play = AnimationController(vsync: this, duration: const Duration(milliseconds: 1600))..repeat();
  }

  @override
  void dispose() {
    _play.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final box = SizedBox(
      width: widget.size,
      height: widget.size,
      child: AnimatedBuilder(
        animation: _play,
        builder: (context, _) {
          return CustomPaint(
            painter: _MotionPainter(kind: widget.kind, t: _play.value, color: widget.color, stroke: _stroke, fill: _fill),
          );
        },
      ),
    );
    final framed = RepaintBoundary(child: box);
    if (widget.label.isEmpty) return framed;
    return Semantics(label: widget.label, child: framed);
  }
}

class _MotionPainter extends CustomPainter {
  _MotionPainter({required this.kind, required this.t, required this.color, required this.stroke, required this.fill});
  final LuarMotionKind kind;
  final double t;
  final Color color;
  final Paint stroke;
  final Paint fill;

  @override
  void paint(Canvas canvas, Size size) {
    final width = (size.shortestSide * 0.045).clamp(1.6, 3.0);
    stroke.strokeWidth = width;
    fill.color = color;
    switch (kind) {
      case LuarMotionKind.seek:
        _seek(canvas, size);
        break;
      case LuarMotionKind.answer:
        _answer(canvas, size, width);
        break;
      case LuarMotionKind.turn:
        _turn(canvas, size, width);
        break;
    }
  }

  void _seek(Canvas canvas, Size size) {
    final center = Offset(size.width / 2, size.height / 2);
    final orbit = size.shortestSide * 0.28;
    final angle = t * math.pi * 2;
    final ripple = size.shortestSide * (0.1 + 0.26 * t);
    final fade = (170 * (1 - t)).round();
    stroke.color = color.withAlpha(fade < 0 ? 0 : (fade > 255 ? 255 : fade));
    canvas.drawCircle(center, ripple, stroke);
    final dot = size.shortestSide * 0.055;
    canvas.drawCircle(center + Offset(math.cos(angle), math.sin(angle)) * orbit, dot, fill);
    canvas.drawCircle(center + Offset(math.cos(angle + math.pi), math.sin(angle + math.pi)) * orbit, dot, fill);
  }

  void _answer(Canvas canvas, Size size, double width) {
    final y = size.height / 2;
    final left = Offset(size.width * 0.3, y);
    final right = Offset(size.width * 0.7, y);
    final radius = size.shortestSide * 0.13;
    canvas.drawCircle(left, radius, fill);
    stroke.color = color;
    canvas.drawArc(Rect.fromCircle(center: right, radius: radius), -math.pi / 2, math.pi * 2 * t, false, stroke);
    final head = left + (right - left) * t;
    canvas.drawCircle(head, math.max(width, radius * 0.38), fill);
  }

  void _turn(Canvas canvas, Size size, double width) {
    final center = Offset(size.width / 2, size.height / 2);
    final radius = size.shortestSide * 0.34;
    final rect = Rect.fromCircle(center: center, radius: radius);
    stroke.color = color.withAlpha(70);
    canvas.drawCircle(center, radius, stroke);
    stroke.color = color;
    final start = -math.pi / 2 + t * math.pi * 2;
    const sweep = math.pi * 1.15;
    canvas.drawArc(rect, start, sweep, false, stroke);
    final head = start + sweep;
    canvas.drawCircle(center + Offset(math.cos(head), math.sin(head)) * radius, width, fill);
  }

  @override
  bool shouldRepaint(_MotionPainter old) => old.t != t || old.kind != kind || old.color != color;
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
        child: SoftAmount(
          value: fraction,
          builder: (context, shown) => Stack(
            fit: StackFit.expand,
            children: [
              const ColoredBox(color: ink),
              letters(lime),
              if (shown > 0)
                ClipRect(
                  clipper: _LeftClip(shown),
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
      ),
    );
  }
}

Future<bool> confirmForgetChat(BuildContext context, String name) {
  final who = name.trim().isEmpty ? uiCopy('This chat') : name.trim();
  return showDialog<bool>(
    context: context,
    builder: (context) => _ForgetChatDialog(who: who),
  ).then((yes) => yes == true);
}

class _ForgetChatDialog extends StatefulWidget {
  const _ForgetChatDialog({required this.who});
  final String who;

  @override
  State<_ForgetChatDialog> createState() => _ForgetChatDialogState();
}

class _ForgetChatDialogState extends State<_ForgetChatDialog> {
  int left = 5;
  Timer? _tick;

  @override
  void initState() {
    super.initState();
    _tick = Timer.periodic(const Duration(seconds: 1), (_) {
      if (!mounted) return;
      if (left <= 1) {
        _tick?.cancel();
        setState(() => left = 0);
        return;
      }
      setState(() => left -= 1);
    });
  }

  @override
  void dispose() {
    _tick?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final ready = left == 0;
    return AlertDialog(
      title: Text(uiCopy('Delete this chat?')),
      content: Text('${widget.who} ${uiCopy('leaves this phone now. The other phone will see that this chat was deleted.')}'),
      actions: [
        TextButton(onPressed: () => Navigator.pop(context, false), child: Text(uiCopy('Keep'))),
        SizedBox(
          width: 108,
          child: TextButton(
            onPressed: ready ? () => Navigator.pop(context, true) : null,
            child: Text(ready ? uiCopy('Delete') : uiCopy('Delete in $left')),
          ),
        ),
      ],
    );
  }
}

/// Moves the drawn fraction toward a real one. It never runs ahead of [aim].
class Glide {
  double shown = 0;
  double target = 0;
  Timer? _timer;

  void aim(double next, void Function(double shown) apply) {
    target = next.clamp(0.0, 1.0);
    if ((target - shown).abs() < 0.004) {
      shown = target;
      apply(shown);
      _timer?.cancel();
      _timer = null;
      return;
    }
    _timer ??= Timer.periodic(const Duration(milliseconds: 16), (_) {
      final gap = target - shown;
      shown = gap.abs() < 0.008 ? target : shown + gap * 0.18;
      apply(shown);
      if (shown == target) {
        _timer?.cancel();
        _timer = null;
      }
    });
  }

  void stop() {
    _timer?.cancel();
    _timer = null;
  }
}

/// Live pad fill: bytes already ready, then the agreed total, on three lines.
class PadCount extends StatelessWidget {
  const PadCount({super.key, required this.have, required this.goal});
  final int have;
  final int goal;

  @override
  Widget build(BuildContext context) {
    const figures = TextStyle(fontSize: 22, fontWeight: FontWeight.w600, fontFeatures: [FontFeature.tabularFigures()]);
    return SizedBox(
      height: 84,
      child: Column(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          Text(groupedCount(have), style: figures),
          Text(uiCopy('out of'), style: const TextStyle(fontSize: 14, height: 1.2)),
          Text(groupedCount(goal), style: figures),
        ],
      ),
    );
  }
}

/// Enough on the pad screen. It fills when the other phone has already pressed it.
class EnoughMark extends StatelessWidget {
  const EnoughMark({super.key, required this.remote, required this.waiting, this.onPressed});
  final bool remote;
  final bool waiting;
  final VoidCallback? onPressed;

  @override
  Widget build(BuildContext context) {
    final label = uiCopy(waiting ? 'Waiting for enough' : 'Enough');
    final inkOnLime = remote;
    return AnimatedContainer(
      duration: luarQuick,
      curve: Curves.easeOut,
      width: 240,
      height: 48,
      decoration: BoxDecoration(
        color: remote ? lime : const Color(0x00000000),
        borderRadius: luarRadius,
        border: Border.all(color: remote ? lime : const Color(0x00000000), width: 2),
      ),
      child: TextButton(
        onPressed: onPressed,
        style: TextButton.styleFrom(
          foregroundColor: inkOnLime ? ink : lime,
          disabledForegroundColor: inkOnLime ? ink : lime,
          minimumSize: const Size(240, 48),
          padding: EdgeInsets.zero,
          shape: const RoundedRectangleBorder(borderRadius: luarRadius),
        ),
        child: Swap(child: Text(label, key: ValueKey(label))),
      ),
    );
  }
}

class RoundMark extends StatelessWidget {
  const RoundMark({super.key, required this.icon, required this.active, this.onPressed});
  final IconData icon;
  final bool active;
  final VoidCallback? onPressed;

  @override
  Widget build(BuildContext context) {
    return AnimatedContainer(
      duration: luarQuick,
      curve: Curves.easeOut,
      decoration: BoxDecoration(
        color: active ? lime : const Color(0x00000000),
        shape: BoxShape.circle,
        border: Border.all(color: lime, width: 2),
      ),
      child: Material(
        color: const Color(0x00000000),
        shape: const CircleBorder(),
        child: InkWell(
          customBorder: const CircleBorder(),
          onTap: onPressed,
          child: SizedBox(
            width: 84,
            height: 84,
            child: Swap(child: Icon(icon, key: ValueKey(active), color: active ? ink : lime, size: 36)),
          ),
        ),
      ),
    );
  }
}

/// The meeting slider and, later, its progress. Both walk the same rounded edge.
class BorderDial extends StatefulWidget {
  const BorderDial({
    super.key,
    required this.progress,
    required this.maxBytes,
    required this.child,
    this.floor = 0,
    this.live = false,
    this.frame = false,
    this.onChanged,
  });
  final double progress;
  final int maxBytes;
  final int floor;
  final Widget child;
  final bool live;
  final bool frame;
  final ValueChanged<int>? onChanged;

  @override
  State<BorderDial> createState() => _BorderDialState();
}

class _BorderDialState extends State<BorderDial> with SingleTickerProviderStateMixin {
  late final AnimationController _ease;
  double _from = 0;
  double _to = 0;
  double? _finger;

  @override
  void initState() {
    super.initState();
    _to = widget.progress;
    _from = _to;
    _ease = AnimationController(vsync: this, duration: const Duration(milliseconds: 140))..addListener(_painted);
  }

  @override
  void didUpdateWidget(BorderDial old) {
    super.didUpdateWidget(old);
    if (_finger != null || widget.progress == _to) return;
    final next = widget.progress;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || _finger != null) return;
      setState(() {
        _from = _shown;
        _to = next;
      });
      _ease.forward(from: 0);
    });
  }

  @override
  void dispose() {
    _ease.removeListener(_painted);
    _ease.dispose();
    super.dispose();
  }

  void _painted() {
    if (mounted) setState(() {});
  }

  double get _shown {
    final finger = _finger;
    if (finger != null) return finger.clamp(0.0, 1.0);
    final t = Curves.easeOut.transform(_ease.value);
    return (_from + (_to - _from) * t).clamp(0.0, 1.0);
  }

  void _drag(double fraction) {
    setState(() => _finger = fraction);
  }

  void _release() {
    final at = _finger ?? _shown;
    setState(() {
      _finger = null;
      _from = at;
      _to = widget.progress;
    });
    _ease.forward(from: 0);
  }

  @override
  Widget build(BuildContext context) {
    final padding = MediaQuery.paddingOf(context);
    final live = widget.live;
    final maxBytes = widget.maxBytes;
    final onChanged = widget.onChanged;
    return LayoutBuilder(
      builder: (context, constraints) {
        final size = Size(constraints.maxWidth, constraints.maxHeight);
        final loop = roundEdgeLoop(size, _dialInset, _dialBend, padding);
        final metric = loop.computeMetrics().isEmpty ? null : loop.computeMetrics().first;
        final marks = <Widget>[];
        if (live && metric != null && maxBytes >= meetingPair) {
          for (final tick in padTicks(maxBytes)) {
            if (tick < meetingPair) continue;
            final t = dialFraction(floor: widget.floor, size: tick, maxBytes: maxBytes);
            final point = metric.getTangentForOffset(_along(metric.length, t))?.position;
            if (point == null) continue;
            marks.add(Positioned(
              left: point.dx - 18,
              top: point.dy - 18,
              width: 36,
              height: 36,
              child: GestureDetector(
                key: Key('mark-$tick'),
                behavior: HitTestBehavior.opaque,
                onTap: onChanged == null ? null : () => onChanged(tick),
                child: Center(
                  child: Container(
                    width: 10,
                    height: 10,
                    decoration: BoxDecoration(
                      color: ink,
                      shape: BoxShape.circle,
                      border: Border.all(color: lime, width: 2),
                    ),
                  ),
                ),
              ),
            ));
          }
        }
        return Stack(
          fit: StackFit.expand,
          children: [
            CustomPaint(painter: _DialPainter(_shown, padding, widget.frame), child: const SizedBox.expand()),
            widget.child,
            if (onChanged != null) _EdgeSlide(padding: padding, maxBytes: maxBytes, floor: widget.floor, onChanged: onChanged, onFraction: _drag, onRelease: _release),
            ...marks,
          ],
        );
      },
    );
  }
}

const _dialInset = 20.0;
const _dialBend = 36.0;

class _DialPainter extends CustomPainter {
  _DialPainter(this.progress, this.padding, this.thumb);
  final double progress;
  final EdgeInsets padding;
  final bool thumb;

  @override
  void paint(Canvas canvas, Size size) {
    if (size.width <= 40 || size.height <= 40) return;
    final loop = roundEdgeLoop(size, _dialInset, _dialBend, padding);
    if (loop.computeMetrics().isEmpty) return;
    final metric = loop.computeMetrics().first;
    final shell = Paint()
      ..style = PaintingStyle.stroke
      ..strokeCap = StrokeCap.round
      ..strokeJoin = StrokeJoin.round
      ..isAntiAlias = true
      ..strokeWidth = 14
      ..color = lime;
    canvas.drawPath(loop, shell);
    final groove = Paint()
      ..style = PaintingStyle.stroke
      ..strokeCap = StrokeCap.round
      ..strokeJoin = StrokeJoin.round
      ..isAntiAlias = true
      ..strokeWidth = 8
      ..color = ink;
    canvas.drawPath(loop, groove);
    final clamped = progress.clamp(0.0, 1.0);
    final end = metric.length * clamped;
    if (end > 1) {
      final fill = Paint()
        ..style = PaintingStyle.stroke
        ..strokeCap = StrokeCap.round
        ..strokeJoin = StrokeJoin.round
        ..isAntiAlias = true
        ..strokeWidth = 8
        ..color = lime;
      canvas.drawPath(metric.extractPath(0, end > metric.length ? metric.length : end), fill);
    }
    if (thumb) {
      final tangent = metric.getTangentForOffset(_along(metric.length, clamped));
      if (tangent != null) {
        canvas.drawCircle(tangent.position, 9, Paint()..color = lime..isAntiAlias = true);
        canvas.drawCircle(tangent.position, 4, Paint()..color = ink..isAntiAlias = true);
      }
    }
  }

  @override
  bool shouldRepaint(covariant _DialPainter old) => old.progress != progress || old.padding != padding || old.thumb != thumb;
}

/// A finger on the rounded edge. The center of the screen is left for the buttons.
class _EdgeSlide extends LeafRenderObjectWidget {
  const _EdgeSlide({required this.padding, required this.maxBytes, required this.floor, required this.onChanged, required this.onFraction, required this.onRelease});
  final EdgeInsets padding;
  final int maxBytes;
  final int floor;
  final ValueChanged<int> onChanged;
  final ValueChanged<double> onFraction;
  final VoidCallback onRelease;

  @override
  RenderObject createRenderObject(BuildContext context) => _EdgeSlideBox(padding, maxBytes, floor, onChanged, onFraction, onRelease);

  @override
  void updateRenderObject(BuildContext context, _EdgeSlideBox renderObject) {
    renderObject
      ..padding = padding
      ..maxBytes = maxBytes
      ..floor = floor
      ..onChanged = onChanged
      ..onFraction = onFraction
      ..onRelease = onRelease;
  }
}

class _EdgeSlideBox extends RenderBox {
  _EdgeSlideBox(this._padding, this._maxBytes, this._floor, this._onChanged, this._onFraction, this._onRelease);
  EdgeInsets _padding;
  int _maxBytes;
  int _floor;
  ValueChanged<int> _onChanged;
  ValueChanged<double> _onFraction;
  VoidCallback _onRelease;
  ui.PathMetric? _metric;
  int? _reported;

  set padding(EdgeInsets value) {
    if (_padding == value) return;
    _padding = value;
    markNeedsLayout();
  }

  set maxBytes(int value) {
    _maxBytes = value;
  }

  set floor(int value) {
    _floor = value;
  }

  set onChanged(ValueChanged<int> value) {
    _onChanged = value;
  }

  set onFraction(ValueChanged<double> value) {
    _onFraction = value;
  }

  set onRelease(VoidCallback value) {
    _onRelease = value;
  }

  @override
  void performLayout() {
    size = constraints.biggest;
    final loop = roundEdgeLoop(size, _dialInset, _dialBend, _padding);
    _metric = loop.computeMetrics().isEmpty ? null : loop.computeMetrics().first;
  }

  @override
  bool hitTest(BoxHitTestResult result, {required Offset position}) {
    final metric = _metric;
    if (metric == null || !size.contains(position) || !_near(metric, position)) return false;
    result.add(BoxHitTestEntry(this, position));
    return true;
  }

  bool _near(ui.PathMetric metric, Offset position) {
    const steps = 80;
    var best = double.infinity;
    for (var i = 0; i <= steps; i++) {
      final point = metric.getTangentForOffset(_along(metric.length, i / steps))?.position;
      if (point == null) continue;
      final dist = (point - position).distance;
      if (dist < best) best = dist;
    }
    return best <= 64;
  }

  @override
  void handleEvent(PointerEvent event, BoxHitTestEntry entry) {
    if (event is PointerDownEvent) _reported = null;
    if (event is PointerDownEvent || event is PointerMoveEvent) _pick(event.localPosition);
    if (event is PointerUpEvent || event is PointerCancelEvent) _onRelease();
  }

  void _pick(Offset local) {
    final metric = _metric;
    if (metric == null || _maxBytes <= meetingPair) return;
    var best = double.infinity;
    var chosen = 0.0;
    const steps = 160;
    for (var i = 0; i <= steps; i++) {
      final t = i / steps;
      final point = metric.getTangentForOffset(_along(metric.length, t))?.position;
      if (point == null) continue;
      final dist = (point - local).distance;
      if (dist < best) {
        best = dist;
        chosen = t;
      }
    }
    if (best > 64) return;
    _onFraction(chosen);
    final snapped = dialSize(fraction: chosen, floor: _floor, maxBytes: _maxBytes);
    if (snapped == _reported) return;
    _reported = snapped;
    _onChanged(snapped);
  }
}

double _along(double length, double t) {
  if (length <= 1) return 0;
  final at = length * t.clamp(0.0, 1.0);
  if (at <= 0) return 0;
  if (at >= length) return length - 0.05;
  return at;
}

class _LeftClip extends CustomClipper<Rect> {
  _LeftClip(this.fraction);
  final double fraction;

  @override
  Rect getClip(Size size) => Rect.fromLTWH(0, 0, size.width * fraction, size.height);

  @override
  bool shouldReclip(covariant _LeftClip old) => old.fraction != fraction;
}

/// The name in the title, with the online dot immediately after it.
/// A name that does not fit stays inside the title and scrolls.
class NickTitle extends StatefulWidget {
  const NickTitle({super.key, required this.controller, required this.online, required this.onSubmitted});
  final TextEditingController controller;
  final bool online;
  final VoidCallback onSubmitted;

  @override
  State<NickTitle> createState() => _NickTitleState();
}

class _NickTitleState extends State<NickTitle> with SingleTickerProviderStateMixin {
  late final FocusNode _focus;
  late final AnimationController _marquee;
  bool _editing = false;

  @override
  void initState() {
    super.initState();
    _focus = FocusNode()..addListener(_paint);
    widget.controller.addListener(_paint);
    _marquee = AnimationController(vsync: this, duration: const Duration(milliseconds: 2800));
  }

  @override
  void didUpdateWidget(NickTitle old) {
    super.didUpdateWidget(old);
    if (old.controller != widget.controller) {
      old.controller.removeListener(_paint);
      widget.controller.addListener(_paint);
    }
  }

  @override
  void dispose() {
    widget.controller.removeListener(_paint);
    _focus.removeListener(_paint);
    _focus.dispose();
    _marquee.dispose();
    super.dispose();
  }

  void _paint() {
    if (_editing && !_focus.hasFocus) _editing = false;
    if (mounted) setState(() {});
  }

  void _edit() {
    setState(() => _editing = true);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _focus.requestFocus();
    });
  }

  @override
  Widget build(BuildContext context) {
    const style = TextStyle(color: lime, fontSize: 20, fontWeight: FontWeight.w600);
    return LayoutBuilder(
      builder: (context, constraints) {
        final limit = constraints.maxWidth;
        final bounded = limit.isFinite && limit > 0;
        final slot = bounded ? (limit - 18).clamp(0.0, limit) : double.infinity;
        final sample = widget.controller.text.isEmpty ? uiCopy('Your name') : widget.controller.text;
        final painter = TextPainter(
          text: TextSpan(text: sample, style: style),
          textScaler: MediaQuery.textScalerOf(context),
          maxLines: 1,
          textDirection: Directionality.of(context),
        )..layout(maxWidth: double.infinity);
        final textWidth = painter.width;
        painter.dispose();
        final overflow = bounded && textWidth + 2 > slot;
        final fieldWidth = overflow ? slot : textWidth + 2;
        final editing = _editing;
        final shouldRun = overflow && !editing;
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (!mounted) return;
          if (shouldRun) {
            if (!_marquee.isAnimating) _marquee.repeat(reverse: true);
          } else if (_marquee.isAnimating) {
            _marquee.stop();
            _marquee.value = 0;
          }
        });
        return Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            SizedBox(
              width: editing && bounded ? slot : fieldWidth,
              height: 32,
              child: Swap(
                duration: luarMove,
                child: editing
                  ? TextField(
                      key: const ValueKey('edit'),
                      focusNode: _focus,
                      controller: widget.controller,
                      style: style,
                      cursorColor: lime,
                      textInputAction: TextInputAction.done,
                      decoration: InputDecoration(
                        hintText: uiCopy('Your name'),
                        isDense: true,
                        contentPadding: EdgeInsets.zero,
                        filled: false,
                        border: InputBorder.none,
                        enabledBorder: InputBorder.none,
                        focusedBorder: InputBorder.none,
                      ),
                      onSubmitted: (_) => widget.onSubmitted(),
                    )
                  : GestureDetector(
                      key: const ValueKey('name'),
                      onTap: _edit,
                      child: ClipRect(
                        child: AnimatedBuilder(
                          animation: _marquee,
                          builder: (context, _) {
                            final resting = !overflow || _marquee.value < 0.02;
                            if (resting) {
                              return Align(
                                alignment: Alignment.centerLeft,
                                child: Text(sample, style: style, maxLines: 1, overflow: overflow ? TextOverflow.ellipsis : TextOverflow.clip),
                              );
                            }
                            return Align(
                              alignment: Alignment.centerLeft,
                              child: Transform.translate(
                                offset: Offset(-(textWidth - fieldWidth) * _marquee.value, 0),
                                child: Text(sample, style: style, maxLines: 1, softWrap: false),
                              ),
                            );
                          },
                        ),
                      ),
                    ),
              ),
            ),
            const SizedBox(width: 8),
            OnlineDot(online: widget.online),
          ],
        );
      },
    );
  }
}

/// A rounded rectangle. The same shape for both speakers.
Path chatBalloonPath(Size size) {
  const inset = 1.2;
  var radius = 14.0;
  final rect = Rect.fromLTRB(inset, inset, math.max(inset + 8, size.width - inset), math.max(inset + 8, size.height - inset));
  final span = math.min(rect.width, rect.height);
  if (radius * 2 > span) radius = span / 2;
  return Path()..addRRect(RRect.fromRectAndRadius(rect, Radius.circular(radius)));
}

class ChatBalloon extends StatelessWidget {
  const ChatBalloon({super.key, required this.mine, required this.child});
  final bool mine;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final fill = mine ? lime : ink;
    return CustomPaint(
      painter: _BalloonPainter(fill: fill, border: lime, mine: mine),
      child: ClipPath(
        clipper: _BalloonClipper(mine: mine),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
          child: child,
        ),
      ),
    );
  }
}

const luarQuick = Duration(milliseconds: 160);
const luarMove = Duration(milliseconds: 220);

/// Cross-fade between two states of the same control. The child needs a key.
class Swap extends StatelessWidget {
  const Swap({super.key, required this.child, this.duration = luarQuick});
  final Widget child;
  final Duration duration;

  @override
  Widget build(BuildContext context) {
    return AnimatedSwitcher(
      duration: duration,
      switchInCurve: Curves.easeOut,
      switchOutCurve: Curves.easeIn,
      transitionBuilder: (child, animation) => FadeTransition(
        opacity: animation,
        child: ScaleTransition(scale: Tween<double>(begin: 0.96, end: 1).animate(animation), child: child),
      ),
      child: child,
    );
  }
}

/// Opens and closes a banner without a sudden jump.
class Reveal extends StatelessWidget {
  const Reveal({super.key, required this.show, required this.child});
  final bool show;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    return AnimatedSize(
      duration: luarMove,
      curve: Curves.easeOutCubic,
      alignment: Alignment.topCenter,
      child: AnimatedOpacity(
        duration: luarQuick,
        opacity: show ? 1 : 0,
        child: show ? child : const SizedBox(width: double.infinity, height: 0),
      ),
    );
  }
}

/// A first appearance. Later rebuilds of the same state stay still.
class Arrive extends StatefulWidget {
  const Arrive({super.key, required this.child, this.play = true});
  final Widget child;
  final bool play;

  @override
  State<Arrive> createState() => _ArriveState();
}

class _ArriveState extends State<Arrive> with SingleTickerProviderStateMixin {
  late final AnimationController _enter;
  late final Animation<double> _curve;

  @override
  void initState() {
    super.initState();
    _enter = AnimationController(vsync: this, duration: luarMove);
    _curve = CurvedAnimation(parent: _enter, curve: Curves.easeOutCubic);
    if (widget.play) {
      _enter.forward();
    } else {
      _enter.value = 1;
    }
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
        position: Tween<Offset>(begin: const Offset(0, 0.04), end: Offset.zero).animate(_curve),
        child: widget.child,
      ),
    );
  }
}

/// A fill that stays put on the first frame and then eases to the next value.
class SoftAmount extends ImplicitlyAnimatedWidget {
  const SoftAmount({super.key, required this.value, required this.builder, super.duration = luarMove, super.curve = Curves.easeOutCubic});
  final double value;
  final Widget Function(BuildContext context, double value) builder;

  @override
  AnimatedWidgetBaseState<SoftAmount> createState() => _SoftAmountState();
}

class _SoftAmountState extends AnimatedWidgetBaseState<SoftAmount> {
  Tween<double>? _value;

  @override
  void forEachTween(TweenVisitor<dynamic> visitor) {
    _value = visitor(_value, widget.value, (dynamic value) => Tween<double>(begin: value as double)) as Tween<double>?;
  }

  @override
  Widget build(BuildContext context) => widget.builder(context, _value!.evaluate(animation));
}

/// A short fade and collapse for a row that is leaving.
class Vanish extends StatelessWidget {
  const Vanish({super.key, required this.hide, required this.child});
  final bool hide;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    return AnimatedSize(
      duration: const Duration(milliseconds: 180),
      curve: Curves.easeOut,
      alignment: Alignment.topCenter,
      child: AnimatedOpacity(
        duration: const Duration(milliseconds: 140),
        opacity: hide ? 0 : 1,
        child: hide ? const SizedBox(width: double.infinity, height: 0) : child,
      ),
    );
  }
}

class _BalloonPainter extends CustomPainter {
  const _BalloonPainter({required this.fill, required this.border, required this.mine});
  final Color fill;
  final Color border;
  final bool mine;

  @override
  void paint(Canvas canvas, Size size) {
    final path = chatBalloonPath(size);
    canvas.drawPath(path, Paint()..color = fill..isAntiAlias = true);
    canvas.drawPath(
      path,
      Paint()
        ..color = border
        ..style = PaintingStyle.stroke
        ..strokeWidth = 2
        ..strokeJoin = StrokeJoin.round
        ..isAntiAlias = true,
    );
  }

  @override
  bool shouldRepaint(covariant _BalloonPainter old) => old.fill != fill || old.border != border || old.mine != mine;
}

class _BalloonClipper extends CustomClipper<Path> {
  const _BalloonClipper({required this.mine});
  final bool mine;

  @override
  Path getClip(Size size) => chatBalloonPath(size);

  @override
  bool shouldReclip(covariant _BalloonClipper old) => old.mine != mine;
}
