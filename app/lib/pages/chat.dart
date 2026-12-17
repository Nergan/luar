import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_image_compress/flutter_image_compress.dart';
import 'package:image_picker/image_picker.dart';
import 'package:path_provider/path_provider.dart';

import '../format.dart';
import '../session.dart';
import '../theme.dart';
import '../widgets.dart';
import 'meet.dart';

class ChatPage extends StatefulWidget {
  const ChatPage({super.key, required this.session, required this.conv, required this.name});
  final Session session;
  final String conv;
  final String name;

  @override
  State<ChatPage> createState() => _ChatPageState();
}

class _ChatPageState extends State<ChatPage> {
  final _text = TextEditingController();
  final _name = TextEditingController();
  Timer? _poll;
  Map<String, dynamic> balance = {};
  List<Map<String, dynamic>> messages = [];
  String error = '';
  int? cost;

  @override
  void initState() {
    super.initState();
    _name.text = widget.name;
    _text.addListener(_preview);
    _refresh();
    _poll = Timer.periodic(const Duration(seconds: 4), (_) => _refresh(quiet: true));
  }

  @override
  void dispose() {
    _poll?.cancel();
    _text.dispose();
    _name.dispose();
    super.dispose();
  }

  int _previewGen = 0;

  void _preview() {
    final body = _text.text;
    final generation = ++_previewGen;
    if (body.isEmpty) {
      setState(() => cost = null);
      return;
    }
    unawaited(widget.session.command({'op': 'preview', 'conv': widget.conv, 'kind': 'text', 'len': utf8.encode(body).length}).then((reply) {
      if (!mounted || generation != _previewGen) return;
      setState(() {
        cost = (reply['cost'] as num?)?.toInt();
        error = reply['ok'] == true ? '' : '${reply['error'] ?? ''}';
      });
    }));
  }

  Future<void> _refresh({bool quiet = false}) async {
    if (widget.session.meeting) return;
    await widget.session.command({'op': 'sync'});
    final reply = await widget.session.command({'op': 'messages', 'conv': widget.conv});
    if (!mounted || reply['ok'] != true) {
      if (!quiet && mounted && reply['error'] != null) setState(() => error = '${reply['error']}');
      return;
    }
    final raw = reply['messages'];
    setState(() {
      messages = raw is List ? raw.whereType<Map>().map((item) => Map<String, dynamic>.from(item)).toList() : [];
      balance = Map<String, dynamic>.from(reply['balance'] as Map? ?? {});
      error = '';
    });
  }

  Future<void> _sendText() async {
    final body = _text.text;
    if (body.trim().isEmpty) return;
    final reply = await widget.session.command({'op': 'send', 'conv': widget.conv, 'kind': 'text', 'text': body});
    if (reply['ok'] != true) {
      setState(() => error = '${reply['error']}');
      return;
    }
    _text.clear();
    await _refresh();
  }

  Future<void> _sendNote(String kind, String text) async {
    final reply = await widget.session.command({'op': 'send', 'conv': widget.conv, 'kind': kind, 'text': text});
    if (reply['ok'] != true) {
      setState(() => error = '${reply['error']}');
      return;
    }
    await _refresh();
  }

  Future<void> _photo() async {
    final picked = await ImagePicker().pickImage(source: ImageSource.gallery, imageQuality: 85);
    if (picked == null) return;
    final original = await picked.readAsBytes();
    var bytes = original;
    for (final quality in [70, 50, 35, 20]) {
      if (bytes.length <= 90000) break;
      final compressed = await FlutterImageCompress.compressWithList(bytes, quality: quality, minWidth: 1280, minHeight: 1280);
      if (compressed.isEmpty) break;
      bytes = Uint8List.fromList(compressed);
    }
    if (bytes.length > 1500 * 1024) {
      setState(() => error = 'That photo is still larger than 1.5 MB after compression.');
      return;
    }
    final preview = await widget.session.command({'op': 'preview', 'conv': widget.conv, 'kind': 'image', 'len': bytes.length});
    if (preview['ok'] != true) {
      setState(() => error = '${preview['error']}');
      return;
    }
    if (!mounted) return;
    final costBytes = (preview['cost'] as num).toInt();
    final go = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Send this photo?'),
        content: Text('It will spend ${bytesLabel(costBytes)} of Luarzinho. The last block stays reserved for text.'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context, false), child: const Text('Cancel')),
          TextButton(onPressed: () => Navigator.pop(context, true), child: const Text('Send')),
        ],
      ),
    );
    if (go == true) {
      final reply = await widget.session.command({'op': 'send', 'conv': widget.conv, 'kind': 'image', 'body_b64': base64Encode(bytes)});
      if (reply['ok'] != true) {
        setState(() => error = '${reply['error']}');
        return;
      }
      await _refresh();
    }
  }

  Future<void> _react(String emoji) async {
    await _sendNote('reaction', emoji);
  }

  Future<void> _sticker() async {
    final id = await showDialog<String>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Sticker'),
        content: Wrap(
          spacing: 8,
          children: [
            for (final sticker in stickerIds)
              GestureDetector(onTap: () => Navigator.pop(context, sticker), child: StickerMark(id: sticker)),
          ],
        ),
      ),
    );
    if (id != null) await _sendNote('sticker', id);
  }

  Future<void> _gift() async {
    final reply = await widget.session.command({'op': 'gift', 'conv': widget.conv});
    setState(() => error = reply['ok'] == true ? 'One spare block was handed over.' : '${reply['error']}');
    await _refresh();
  }

  Future<void> _rename() async {
    await widget.session.command({'op': 'rename', 'conv': widget.conv, 'name': _name.text.trim()});
  }

  Future<File?> _media(String id) async {
    final dir = await getTemporaryDirectory();
    final dest = '${dir.path}/$id.img';
    final reply = await widget.session.command({'op': 'media', 'conv': widget.conv, 'id': id, 'dest': dest});
    if (reply['ok'] != true) return null;
    return File(dest);
  }

  @override
  Widget build(BuildContext context) {
    final nudge = balance['gift_nudge'] == true;
    return Scaffold(
      appBar: AppBar(
        title: TextField(
          controller: _name,
          decoration: const InputDecoration(border: InputBorder.none, enabledBorder: InputBorder.none, focusedBorder: InputBorder.none, filled: false),
          onSubmitted: (_) => _rename(),
        ),
        actions: [
          IconButton(
            onPressed: () => Navigator.push(context, MaterialPageRoute(builder: (_) => MeetPage(session: widget.session, conv: widget.conv))),
            icon: const Icon(Icons.qr_code_2),
            tooltip: 'Add Luarzinho',
          ),
        ],
      ),
      body: Column(
        children: [
          BalanceBar(balance: balance),
          if ('${balance['warning'] ?? ''}'.isNotEmpty)
            Container(
              width: double.infinity,
              padding: const EdgeInsets.all(12),
              decoration: const BoxDecoration(border: Border(bottom: BorderSide(color: lime, width: 2))),
              child: Text('${balance['warning']}'),
            ),
          if (nudge)
            Container(
              width: double.infinity,
              padding: const EdgeInsets.all(12),
              decoration: const BoxDecoration(border: Border(bottom: BorderSide(color: lime, width: 2))),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const Text('Your side has much more Luarzinho. A spare block can be handed over.'),
                  const SizedBox(height: 8),
                  OutlinedButton(onPressed: _gift, child: const Text('Hand over one block')),
                ],
              ),
            ),
          if (error.isNotEmpty) Padding(padding: const EdgeInsets.all(12), child: Text(error)),
          Expanded(
            child: ListView.builder(
              reverse: true,
              padding: const EdgeInsets.all(12),
              itemCount: messages.length,
              itemBuilder: (context, index) {
                final message = messages[messages.length - 1 - index];
                return _Bubble(message: message, media: _media, onReact: _react);
              },
            ),
          ),
          Container(
            padding: const EdgeInsets.fromLTRB(12, 8, 12, 12),
            decoration: const BoxDecoration(border: Border(top: BorderSide(color: lime, width: 2))),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                if (cost != null) Text('This note spends ${bytesLabel(cost!)}'),
                const SizedBox(height: 8),
                Row(
                  children: [
                    IconButton(onPressed: _photo, icon: const Icon(Icons.image_outlined, color: lime)),
                    IconButton(onPressed: _sticker, icon: const Icon(Icons.interests_outlined, color: lime)),
                    IconButton(onPressed: () => _react('👍'), icon: const Icon(Icons.thumb_up_alt_outlined, color: lime)),
                    Expanded(child: TextField(controller: _text, minLines: 1, maxLines: 4, decoration: const InputDecoration(hintText: 'Note'))),
                    const SizedBox(width: 8),
                    IconButton(onPressed: _sendText, icon: const Icon(Icons.send, color: lime)),
                  ],
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

String _statusLabel(String status) {
  switch (status) {
    case 'pending':
      return 'waiting to leave';
    case 'sent':
      return 'sent';
    case 'held':
      return 'on this phone';
    case 'read':
      return 'seen';
    default:
      return '';
  }
}

class _Bubble extends StatelessWidget {
  const _Bubble({required this.message, required this.media, required this.onReact});
  final Map<String, dynamic> message;
  final Future<File?> Function(String id) media;
  final Future<void> Function(String emoji) onReact;

  @override
  Widget build(BuildContext context) {
    final mine = message['dir'] == 'out';
    final kind = '${message['kind']}';
    final text = '${message['text']}';
    final status = '${message['status']}';
    if (kind == 'service') {
      if (text == 'need-gift') return const SizedBox.shrink();
      final line = text.startsWith('gift:') ? 'A block of Luarzinho changed hands.' : text;
      return Padding(padding: const EdgeInsets.symmetric(vertical: 8), child: Center(child: Text(line, textAlign: TextAlign.center)));
    }
    final background = mine ? lime : ink;
    final foreground = mine ? ink : lime;
    return Align(
      alignment: mine ? Alignment.centerRight : Alignment.centerLeft,
      child: GestureDetector(
        onLongPress: () async {
          const choices = ['👍', '❤️', '😂', '😮', '😢'];
          final picked = await showDialog<String>(
            context: context,
            builder: (context) => AlertDialog(
              title: const Text('Reaction'),
              content: Wrap(spacing: 12, children: [for (final emoji in choices) GestureDetector(onTap: () => Navigator.pop(context, emoji), child: Text(emoji, style: const TextStyle(fontSize: 28)))]),
            ),
          );
          if (picked != null) await onReact(picked);
        },
        child: Container(
          margin: const EdgeInsets.symmetric(vertical: 4),
          padding: const EdgeInsets.all(10),
          constraints: const BoxConstraints(maxWidth: 280),
          clipBehavior: Clip.antiAlias,
          decoration: BoxDecoration(color: background, border: Border.all(color: lime, width: 2), borderRadius: luarRadius),
          child: DefaultTextStyle(
            style: TextStyle(color: foreground, fontSize: 16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                if (kind == 'sticker') StickerMark(id: text, onInk: mine),
                if (kind == 'image') FutureBuilder<File?>(
                  future: media('${message['media']}'),
                  builder: (context, snapshot) {
                    final file = snapshot.data;
                    if (file == null) return const Text('Photo');
                    return Image.file(file, gaplessPlayback: true);
                  },
                ),
                if (kind != 'sticker' && kind != 'image') Text(text),
                const SizedBox(height: 4),
                Text(_statusLabel(status), style: TextStyle(color: foreground, fontSize: 11)),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
