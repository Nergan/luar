import 'dart:math' as math;

import 'package:flutter/material.dart';

import 'format.dart';
import 'theme.dart';

class QrView extends StatelessWidget {
  const QrView({super.key, required this.modules, required this.width, this.light = paper, this.dark = black});
  final List<int> modules;
  final int width;
  final Color light;
  final Color dark;

  @override
  Widget build(BuildContext context) {
    final dpr = MediaQuery.devicePixelRatioOf(context);
    return AspectRatio(
      aspectRatio: 1,
      child: CustomPaint(painter: _QrPainter(modules, width, light, dark, dpr)),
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

const stickerIds = ['luar:sun', 'luar:wave', 'luar:star', 'luar:arrow', 'luar:check'];
