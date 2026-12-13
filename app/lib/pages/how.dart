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
          Text('You meet in person. One phone shows a moving QR code. The other reads it. The bytes never travel through a network. When you stop, both phones hold the same Luarzinho.'),
          SizedBox(height: 16),
          Text('Sending spends it', style: TextStyle(fontSize: 18, fontWeight: FontWeight.w600)),
          SizedBox(height: 8),
          Text('A note is hidden by XOR and sealed with a one-time tag. Those bytes are then punched out of the pad. They cannot hide a second note. The composer tells you the exact cost before you send.'),
          SizedBox(height: 16),
          Text('The mailbox only holds sealed envelopes', style: TextStyle(fontSize: 18, fontWeight: FontWeight.w600)),
          SizedBox(height: 8),
          Text('Luar stores a sealed blob until the other phone picks it up, then deletes it. The server cannot read the note and cannot prove who wrote it. Envelopes disappear after 30 days.'),
          SizedBox(height: 16),
          Text('What this lock is not', style: TextStyle(fontSize: 18, fontWeight: FontWeight.w600)),
          SizedBox(height: 8),
          Text('A PIN only stops someone who picks up this phone. It is not a backup. If the pad file is gone, the notes that used it are gone too.'),
          SizedBox(height: 16),
          Divider(color: lime, thickness: 2),
          SizedBox(height: 16),
          Text('Keep the phones close, keep the screen still, and do not photograph the QR. A photo is a copy of the pad.'),
        ],
      ),
    );
  }
}
