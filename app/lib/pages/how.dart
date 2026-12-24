import 'package:flutter/material.dart';

import '../format.dart';
import '../theme.dart';

class HowPage extends StatelessWidget {
  const HowPage({super.key});

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: Text(uiCopy('How luar works'))),
      body: ListView(
        padding: const EdgeInsets.all(20),
        children: [
          Text(uiCopy('Two phones, one pad'), style: const TextStyle(fontSize: 22, fontWeight: FontWeight.w600)),
          const SizedBox(height: 12),
          _Sketch(
            caption: uiCopy('In person. The phone that asks builds the pad and sends those bytes over bluetooth.'),
            child: Row(
              mainAxisAlignment: MainAxisAlignment.spaceEvenly,
              children: [
                _Handset(uiCopy('Asks')),
                const Icon(Icons.bluetooth, color: lime, size: 28),
                _Handset(uiCopy('Accepts')),
              ],
            ),
          ),
          const SizedBox(height: 8),
          Text(uiCopy('You meet in person. One phone picks the other from the nearby list and sends a request. The other accepts or declines. Both phones then choose the same amount of luarzinho on a shared slider. The phone that asked builds the pad and sends it over bluetooth. The chat opens only after both phones have the same bytes.')),
          const SizedBox(height: 16),
          Text(uiCopy('Sending spends it'), style: const TextStyle(fontSize: 18, fontWeight: FontWeight.w600)),
          const SizedBox(height: 8),
          _Sketch(
            caption: uiCopy('One stretch seals one note. Those bytes are then gone.'),
            child: const Row(
              children: [
                Expanded(child: _Pad()),
                SizedBox(width: 10),
                Text('→', style: TextStyle(fontSize: 18)),
                SizedBox(width: 10),
                _Seal(),
              ],
            ),
          ),
          const SizedBox(height: 8),
          Text(uiCopy('A note is hidden by xor and sealed with a one-time tag. Those bytes are then punched out of the pad. They cannot hide a second note. The bar is the unused luarzinho left on both phones, counted one byte at a time. Sending spends those bytes, and the other phone erases the same bytes when the note arrives. The bar tells you the cost in luarzinho before you send. A note says sending as soon as you send it, and not delivered if the mailbox refuses it. The cost sits beside that status. Cancel stops a note that has not arrived, and the luarzinho it spent stay spent. It says sent once the other phone has it, and seen once that phone opens the chat. Hold the row a note sits on to select it. Photos stay attached until you send them, and several photos travel as one message. Tap a photo to open it. Several notes can be selected, and delete removes them on both phones. Deleting the chat removes it here and tells the other phone. Their copy stays until they leave it or tap it in the list.')),
          const SizedBox(height: 16),
          Text(uiCopy('Within a week of each other'), style: const TextStyle(fontSize: 18, fontWeight: FontWeight.w600)),
          const SizedBox(height: 8),
          _Sketch(
            caption: uiCopy('Both online inside this week: the server still holds the sealed copy.'),
            child: const _Span(late: false),
          ),
          const SizedBox(height: 8),
          _Sketch(
            caption: uiCopy('Further apart: the server has dropped it. This phone still has it and sends the same sealed blob again once you are both online within a week.'),
            child: const _Span(late: true),
          ),
          const SizedBox(height: 8),
          Text(uiCopy('A note arrives only if both phones come online no more than a week apart. The sealed blob stays on this phone until the other one has it. A copy sits on the server for seven days, then the server deletes it. The server cannot read the note and cannot prove who wrote it.')),
          const SizedBox(height: 16),
          Text(uiCopy('What this lock is not'), style: const TextStyle(fontSize: 18, fontWeight: FontWeight.w600)),
          const SizedBox(height: 8),
          Text(uiCopy('If the pad file is gone, the notes that used it are gone too. Cancelling a note that has not arrived does not give those luarzinho back.')),
          const SizedBox(height: 16),
          const Divider(color: lime, thickness: 2),
          const SizedBox(height: 16),
          Text(uiCopy('Keep the phones near each other. Read the name before you accept.')),
        ],
      ),
    );
  }
}

class _Sketch extends StatelessWidget {
  const _Sketch({required this.child, required this.caption});
  final Widget child;
  final String caption;

  @override
  Widget build(BuildContext context) {
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.fromLTRB(12, 14, 12, 12),
      decoration: BoxDecoration(border: Border.all(color: lime, width: 2), borderRadius: luarRadius),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          child,
          const SizedBox(height: 10),
          Text(caption, style: const TextStyle(fontSize: 13)),
        ],
      ),
    );
  }
}

class _Handset extends StatelessWidget {
  const _Handset(this.caption);
  final String caption;

  @override
  Widget build(BuildContext context) {
    return Column(
      children: [
        Container(
          width: 52,
          height: 84,
          padding: const EdgeInsets.all(6),
          decoration: BoxDecoration(border: Border.all(color: lime, width: 2), borderRadius: luarRadius),
          child: DecoratedBox(decoration: BoxDecoration(border: Border.all(color: lime, width: 2))),
        ),
        const SizedBox(height: 6),
        Text(caption, style: const TextStyle(fontSize: 12)),
      ],
    );
  }
}

class _Pad extends StatelessWidget {
  const _Pad();

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      height: 22,
      child: Row(
        children: [
          Expanded(child: Container(decoration: BoxDecoration(border: Border.all(color: lime, width: 2)))),
          const SizedBox(width: 8),
          Expanded(flex: 2, child: Container(decoration: BoxDecoration(border: Border.all(color: lime, width: 2)))),
        ],
      ),
    );
  }
}

class _Seal extends StatelessWidget {
  const _Seal();

  @override
  Widget build(BuildContext context) {
    return Container(
      width: 36,
      height: 36,
      alignment: Alignment.center,
      decoration: BoxDecoration(border: Border.all(color: lime, width: 2)),
      child: Text(uiCopy('seal'), style: const TextStyle(fontSize: 11)),
    );
  }
}

class _Span extends StatelessWidget {
  const _Span({required this.late});
  final bool late;

  @override
  Widget build(BuildContext context) {
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        _Mark(uiCopy('You')),
        Expanded(
          child: Padding(
            padding: const EdgeInsets.only(top: 4),
            child: Column(
              children: [
                Container(height: 2, color: lime),
                const SizedBox(height: 14),
                Text(uiCopy('7 days'), style: const TextStyle(fontSize: 12)),
              ],
            ),
          ),
        ),
        if (late) const SizedBox(width: 36),
        _Mark(uiCopy('Them')),
      ],
    );
  }
}

class _Mark extends StatelessWidget {
  const _Mark(this.label);
  final String label;

  @override
  Widget build(BuildContext context) {
    return Column(
      children: [
        Container(width: 10, height: 10, decoration: const BoxDecoration(color: lime, shape: BoxShape.circle)),
        const SizedBox(height: 6),
        Text(label, style: const TextStyle(fontSize: 12)),
      ],
    );
  }
}
