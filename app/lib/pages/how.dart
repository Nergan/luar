import 'package:flutter/material.dart';

import '../theme.dart';

class HowPage extends StatelessWidget {
  const HowPage({super.key});

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('How Luar works')),
      body: ListView(
        padding: const EdgeInsets.all(20),
        children: const [
          Text('Two phones, one pad', style: TextStyle(fontSize: 22, fontWeight: FontWeight.w600)),
          SizedBox(height: 12),
          _Sketch(
            caption: 'In person. The phone that asks builds the pad and sends those bytes over Bluetooth.',
            child: Row(
              mainAxisAlignment: MainAxisAlignment.spaceEvenly,
              children: [
                _Handset('Asks'),
                Icon(Icons.bluetooth, color: lime, size: 28),
                _Handset('Accepts'),
              ],
            ),
          ),
          SizedBox(height: 8),
          Text('You meet in person. One phone picks the other from the nearby list and sends a request. The other accepts or declines. Both phones then choose the same amount of Luarzinho on a shared slider. The phone that asked builds the pad and sends it over Bluetooth. The chat opens only after both phones have the same bytes.'),
          SizedBox(height: 16),
          Text('Sending spends it', style: TextStyle(fontSize: 18, fontWeight: FontWeight.w600)),
          SizedBox(height: 8),
          _Sketch(
            caption: 'One stretch seals one note. Those bytes are then gone.',
            child: Row(
              children: [
                Expanded(child: _Pad()),
                SizedBox(width: 10),
                Text('→', style: TextStyle(fontSize: 18)),
                SizedBox(width: 10),
                _Seal(),
              ],
            ),
          ),
          SizedBox(height: 8),
          Text('A note is hidden by XOR and sealed with a one-time tag. Those bytes are then punched out of the pad. They cannot hide a second note. The bar is the notes this phone can still send. Sending spends those notes, and the other phone erases the same bytes when the note arrives. Reading leaves the other half of the pad untouched. The bar tells you the cost in notes before you send. A note says sending as soon as you send it, and not delivered if the mailbox refuses it. The cost sits beside that status. Cancel stops a note that has not arrived, and the notes it spent stay spent. It says sent once the other phone has it, and seen once that phone opens the chat. Hold the row a note sits on to select it. A photo stays attached until you send it. Tap a photo to open it. Several can be selected, and Delete removes them on both phones. Deleting the chat removes it here and tells the other phone. Their copy stays until they open it and leave.'),
          SizedBox(height: 16),
          Text('Within a week of each other', style: TextStyle(fontSize: 18, fontWeight: FontWeight.w600)),
          SizedBox(height: 8),
          _Sketch(
            caption: 'Both online inside this week: the server still holds the sealed copy.',
            child: _Span(late: false),
          ),
          SizedBox(height: 8),
          _Sketch(
            caption: 'Further apart: the server has dropped it. This phone still has it and sends the same sealed blob again once you are both online within a week.',
            child: _Span(late: true),
          ),
          SizedBox(height: 8),
          Text('A note arrives only if both phones come online no more than a week apart. The sealed blob stays on this phone until the other one has it. A copy sits on the server for seven days, then the server deletes it. The server cannot read the note and cannot prove who wrote it.'),
          SizedBox(height: 16),
          Text('What this lock is not', style: TextStyle(fontSize: 18, fontWeight: FontWeight.w600)),
          SizedBox(height: 8),
          Text('If the pad file is gone, the notes that used it are gone too. Cancelling a note that has not arrived does not give those notes back.'),
          SizedBox(height: 16),
          Divider(color: lime, thickness: 2),
          SizedBox(height: 16),
          Text('Keep the phones near each other. Read the name before you accept.'),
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
      child: const Text('seal', style: TextStyle(fontSize: 11)),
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
        const _Mark('You'),
        Expanded(
          child: Padding(
            padding: const EdgeInsets.only(top: 4),
            child: Column(
              children: [
                Container(height: 2, color: lime),
                const SizedBox(height: 14),
                const Text('7 days', style: TextStyle(fontSize: 12)),
              ],
            ),
          ),
        ),
        if (late) const SizedBox(width: 36),
        const _Mark('Them'),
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
