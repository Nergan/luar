import 'package:flutter/material.dart';

import 'theme.dart';

/// A 10px mark beside the Luar title. Filled and glowing when the mailbox
/// answers, a thin ring when it does not. No caption.
class OnlineDot extends StatefulWidget {
  const OnlineDot({super.key, required this.online});
  final bool online;

  @override
  State<OnlineDot> createState() => _OnlineDotState();
}

class _OnlineDotState extends State<OnlineDot> with SingleTickerProviderStateMixin {
  late final AnimationController _glow;

  @override
  void initState() {
    super.initState();
    _glow = AnimationController(vsync: this, duration: const Duration(milliseconds: 1600));
    _follow();
  }

  @override
  void didUpdateWidget(OnlineDot old) {
    super.didUpdateWidget(old);
    if (old.online != widget.online) _follow();
  }

  void _follow() {
    if (widget.online) {
      if (!_glow.isAnimating) _glow.repeat(reverse: true);
    } else {
      _glow.stop();
    }
  }

  @override
  void dispose() {
    _glow.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      width: 10,
      height: 10,
      child: AnimatedBuilder(
        animation: _glow,
        builder: (context, _) {
          final strength = widget.online ? 0.45 + 0.55 * Curves.easeInOut.transform(_glow.value) : 0.0;
          return DecoratedBox(
            decoration: BoxDecoration(
              shape: BoxShape.circle,
              color: widget.online ? lime : const Color(0x00000000),
              border: widget.online ? null : Border.all(color: lime, width: 1),
              boxShadow: widget.online
                  ? [BoxShadow(color: lime.withValues(alpha: strength), blurRadius: 8, spreadRadius: 0)]
                  : const [],
            ),
          );
        },
      ),
    );
  }
}
