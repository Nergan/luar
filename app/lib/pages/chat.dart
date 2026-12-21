import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_image_compress/flutter_image_compress.dart';
import 'package:image_picker/image_picker.dart';
import 'package:path_provider/path_provider.dart';

import '../format.dart';
import '../online_dot.dart';
import '../session.dart';
import '../theme.dart';
import '../widgets.dart';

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
  Timer? _poll;
  Map<String, dynamic> balance = {};
  List<Map<String, dynamic>> messages = [];
  String error = '';
  String title = '';
  int? cost;
  bool rename = false;
  bool loaded = false;
  bool sending = false;
  bool picking = false;
  bool compressing = false;
  bool gifting = false;
  Uint8List? attachment;
  final leaving = <String>{};
  bool _dropOnLeave = false;
  final selected = <String>{};

  @override
  void initState() {
    super.initState();
    title = widget.name;
    _text.addListener(_onCompose);
    unawaited(widget.session.command({'op': 'hold', 'conv': widget.conv}));
    _refresh();
    _poll = Timer.periodic(const Duration(seconds: 1), (_) => _refresh(quiet: true));
  }

  @override
  void dispose() {
    _poll?.cancel();
    _text.dispose();
    unawaited(widget.session.command({'op': 'release', 'conv': widget.conv}));
    if (_dropOnLeave) {
      unawaited(widget.session.command({'op': 'delete', 'conv': widget.conv}));
    }
    super.dispose();
  }

  int _previewGen = 0;

  void _onCompose() {
    final generation = ++_previewGen;
    final body = _text.text;
    final image = attachment;
    if (body.isEmpty && image == null) {
      setState(() => cost = null);
      return;
    }
    unawaited(_quote(generation, body, image));
  }

  Future<void> _quote(int generation, String body, Uint8List? image) async {
    var total = 0;
    var willRename = false;
    if (image != null) {
      final reply = await widget.session.command({'op': 'preview', 'conv': widget.conv, 'kind': 'image', 'len': image.length});
      if (!mounted || generation != _previewGen) return;
      if (reply['ok'] != true) {
        setState(() {
          error = '${reply['error'] ?? ''}';
          cost = null;
        });
        return;
      }
      total += (reply['cost'] as num?)?.toInt() ?? 0;
      willRename = reply['rename'] == true;
    }
    if (body.isNotEmpty) {
      final reply = await widget.session.command({'op': 'preview', 'conv': widget.conv, 'kind': 'text', 'len': utf8.encode(body).length});
      if (!mounted || generation != _previewGen) return;
      if (reply['ok'] != true) {
        setState(() {
          error = '${reply['error'] ?? ''}';
          cost = null;
        });
        return;
      }
      total += (reply['cost'] as num?)?.toInt() ?? 0;
      willRename = willRename || reply['rename'] == true;
    }
    if (!mounted || generation != _previewGen) return;
    setState(() {
      cost = total;
      rename = willRename;
      error = '';
    });
  }

  Future<void> _refresh({bool quiet = false, bool again = false}) async {
    if (widget.session.meeting) return;
    await widget.session.command({'op': 'sync', 'conv': widget.conv});
    if (again) await widget.session.command({'op': 'sync', 'conv': widget.conv});
    await _showLocal(quiet: quiet);
    if (!mounted) return;
    await widget.session.command({'op': 'read', 'conv': widget.conv});
  }

  Future<void> _showLocal({bool quiet = false}) async {
    final reply = await widget.session.command({'op': 'messages', 'conv': widget.conv});
    if (!mounted || reply['ok'] != true) {
      if (!quiet && mounted && reply['error'] != null && '${reply['error']}' != 'Luar is still opening.') {
        setState(() => error = '${reply['error']}');
      }
      return;
    }
    final raw = reply['messages'];
    setState(() {
      messages = raw is List ? raw.whereType<Map>().map((item) => Map<String, dynamic>.from(item)).toList() : [];
      balance = Map<String, dynamic>.from(reply['balance'] as Map? ?? {});
      final next = '${balance['name'] ?? ''}';
      if (next.isNotEmpty) title = next;
      loaded = balance.containsKey('left');
      _dropOnLeave = balance['peer_gone'] == true;
      selected.removeWhere((id) => !messages.any((item) => item['id'] == id));
      if (selected.isEmpty) picking = false;
      error = '';
    });
  }

  Future<void> _cancel(String id) async {
    final go = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Cancel this note?'),
        content: const Text('The notes it spends stay spent, because those bytes are already used. The other phone will not receive it.'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context, false), child: const Text('Keep sending')),
          TextButton(onPressed: () => Navigator.pop(context, true), child: const Text('Cancel send')),
        ],
      ),
    );
    if (go != true || !mounted) return;
    final reply = await widget.session.command({'op': 'recall', 'conv': widget.conv, 'id': id});
    if (!mounted) return;
    if (reply['ok'] != true) {
      setState(() => error = '${reply['error'] ?? 'That note could not be cancelled.'}');
      return;
    }
    await _refresh();
  }

  bool _hiddenService(Map<String, dynamic> item) {
    if (item['kind'] != 'service') return false;
    final text = '${item['text']}';
    return text == 'need-gift' || text.startsWith('nick:') || text.startsWith('drop:');
  }

  Future<void> _sendText() async {
    final body = _text.text;
    final image = attachment;
    if (sending || compressing || (body.trim().isEmpty && image == null)) return;
    if (image != null) {
      if (cost == null) {
        await _quote(_previewGen, body, image);
        if (!mounted || cost == null) return;
      }
      final weight = notesLabel(noteUnits(cost ?? 0, unitOf(balance)));
      final withText = body.trim().isNotEmpty;
      final go = await showDialog<bool>(
        context: context,
        builder: (context) => AlertDialog(
          title: Text(withText ? 'Send this photo and note?' : 'Send this photo?'),
          content: Text(
            rename
                ? '${withText ? 'The photo and the note' : 'It'} will spend $weight, including your new name. The last block stays reserved for text.'
                : '${withText ? 'The photo and the note' : 'It'} will spend $weight. The last block stays reserved for text.',
          ),
          actions: [
            TextButton(onPressed: () => Navigator.pop(context, false), child: const Text('Cancel')),
            TextButton(onPressed: () => Navigator.pop(context, true), child: const Text('Send')),
          ],
        ),
      );
      if (go != true || !mounted) return;
    }
    setState(() => sending = true);
    try {
      if (image != null) {
        final reply = await widget.session.command({'op': 'send', 'conv': widget.conv, 'kind': 'image', 'body_b64': base64Encode(image)});
        if (!mounted) return;
        if (reply['ok'] != true) {
          setState(() => error = '${reply['error']}');
          return;
        }
        setState(() => attachment = null);
      }
      if (body.trim().isNotEmpty) {
        final reply = await widget.session.command({'op': 'send', 'conv': widget.conv, 'kind': 'text', 'text': body});
        if (!mounted) return;
        if (reply['ok'] != true) {
          setState(() => error = '${reply['error']}');
          return;
        }
        _text.clear();
      }
      await _showLocal();
      unawaited(_refresh(quiet: true, again: true));
    } finally {
      if (mounted) setState(() => sending = false);
    }
  }

  Future<void> _attach() async {
    if (sending || compressing) return;
    final picked = await ImagePicker().pickImage(source: ImageSource.gallery);
    if (picked == null || !mounted) return;
    final original = await picked.readAsBytes();
    if (!mounted) return;
    final choice = await showDialog<String>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Send this photo'),
        content: const Text('A smaller photo spends less Luarzinho. The original is sent as it is when it fits in 1.5 MB.'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context, 'original'), child: const Text('Keep original')),
          TextButton(onPressed: () => Navigator.pop(context, 'compress'), child: const Text('Compress')),
        ],
      ),
    );
    if (choice == null || !mounted) return;
    if (choice == 'original') {
      if (original.length > 1500000) {
        final go = await showDialog<bool>(
          context: context,
          builder: (context) => AlertDialog(
            title: const Text('This photo is too large'),
            content: const Text('Luar can send a photo up to 1.5 MB. Compress it, or pick a smaller one.'),
            actions: [
              TextButton(onPressed: () => Navigator.pop(context, false), child: const Text('Cancel')),
              TextButton(onPressed: () => Navigator.pop(context, true), child: const Text('Compress')),
            ],
          ),
        );
        if (go != true || !mounted) {
          setState(() => error = 'That photo is larger than 1.5 MB, so it was not attached.');
          return;
        }
        await _useCompressed(original);
        return;
      }
      setState(() {
        attachment = original;
        error = '';
      });
      _onCompose();
      return;
    }
    await _useCompressed(original);
  }

  Future<void> _useCompressed(Uint8List original) async {
    setState(() => compressing = true);
    try {
      var bytes = original;
      for (final quality in [70, 50, 35, 20]) {
        if (bytes.length <= 90000) break;
        final compressed = await FlutterImageCompress.compressWithList(bytes, quality: quality, minWidth: 1280, minHeight: 1280);
        if (compressed.isEmpty) break;
        bytes = Uint8List.fromList(compressed);
      }
      if (!mounted) return;
      if (bytes.length > 1500000) {
        setState(() => error = 'That photo is still larger than 1.5 MB after compression.');
        return;
      }
      setState(() {
        attachment = bytes;
        error = '';
      });
      _onCompose();
    } finally {
      if (mounted) setState(() => compressing = false);
    }
  }

  Future<void> _gift() async {
    if (gifting) return;
    setState(() => gifting = true);
    final reply = await widget.session.command({'op': 'gift', 'conv': widget.conv});
    if (!mounted) return;
    setState(() {
      gifting = false;
      error = reply['ok'] == true ? 'One spare block was handed over.' : '${reply['error']}';
    });
    await _refresh();
  }

  Future<void> _dropSelected() async {
    final ids = selected.toList();
    if (ids.isEmpty) return;
    final go = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(ids.length == 1 ? 'Delete this note?' : 'Delete ${ids.length} notes?'),
        content: const Text('They disappear on this phone and on the other phone.'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context, false), child: const Text('Keep')),
          TextButton(onPressed: () => Navigator.pop(context, true), child: const Text('Delete')),
        ],
      ),
    );
    if (go != true || !mounted) return;
    setState(() {
      leaving.addAll(ids);
      selected.clear();
      picking = false;
    });
    final pending = widget.session.command({'op': 'drop', 'conv': widget.conv, 'ids': ids});
    await Future<void>.delayed(const Duration(milliseconds: 180));
    final reply = await pending;
    if (!mounted) return;
    if (reply['ok'] != true) {
      setState(() {
        leaving.removeAll(ids);
        error = '${reply['error'] ?? 'Those notes could not be deleted.'}';
      });
      return;
    }
    await _refresh();
    if (mounted) setState(leaving.clear);
  }

  void _toggle(String id) {
    setState(() {
      if (selected.contains(id)) {
        selected.remove(id);
      } else {
        selected.add(id);
      }
      picking = selected.isNotEmpty;
    });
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
    final who = title.isEmpty ? 'In person' : title;
    final gone = balance['peer_gone'] == true;
    final emptyPad = loaded && ((balance['left'] as num?)?.toInt() ?? 0) == 0 && messages.every((item) => item['kind'] == 'service');
    final quiet = loaded && !gone && !emptyPad && messages.every(_hiddenService);
    final unit = unitOf(balance);
    return Scaffold(
      appBar: AppBar(
        title: picking
            ? Text('${selected.length} selected')
            : Row(
                children: [
                  Flexible(child: Text(who, maxLines: 1, overflow: TextOverflow.ellipsis)),
                  const SizedBox(width: 8),
                  OnlineDot(online: balance['peer_online'] == true),
                ],
              ),
        actions: picking
            ? [
                IconButton(onPressed: () => setState(() { selected.clear(); picking = false; }), tooltip: 'Cancel', icon: const Icon(Icons.close)),
                IconButton(onPressed: _dropSelected, tooltip: 'Delete notes', icon: const Icon(Icons.delete_outline)),
              ]
            : null,
        bottom: loaded
            ? PreferredSize(
                preferredSize: const Size.fromHeight(44),
                child: BalanceBar(balance: balance, aside: cost == null ? null : _costLine(unit)),
              )
            : null,
      ),
      body: Column(
        children: [
          if (loaded && emptyPad)
            const Padding(
              padding: EdgeInsets.all(16),
              child: Text('This chat has no Luarzinho yet. Meet again and add some.'),
            ),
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
                  OutlinedButton(
                    onPressed: gifting ? null : _gift,
                    child: gifting
                        ? const Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              LuarMotion(size: 16),
                              SizedBox(width: 8),
                              Text('Handing over one block'),
                            ],
                          )
                        : const Text('Hand over one block'),
                  ),
                ],
              ),
            ),
          if (error.isNotEmpty) Padding(padding: const EdgeInsets.all(12), child: Text(error)),
          Expanded(
            child: !loaded
                ? const Center(child: LuarMotion(size: 88, label: 'Opening this chat'))
                : gone
                ? const Center(
                    child: Padding(
                      padding: EdgeInsets.all(24),
                      child: Text('The other phone deleted this chat. Close it, and it will leave this phone too.', textAlign: TextAlign.center),
                    ),
                  )
                : quiet
                    ? const Center(child: Padding(padding: EdgeInsets.all(24), child: Text('No notes in this chat yet.', textAlign: TextAlign.center)))
                    : ListView.builder(
                        reverse: true,
                        padding: const EdgeInsets.symmetric(vertical: 8),
                        itemCount: messages.length,
                        itemBuilder: (context, index) {
                          final message = messages[messages.length - 1 - index];
                          final id = '${message['id']}';
                          final status = '${message['status']}';
                          final inFlight = status == 'sending' || status == 'mailbox' || status == 'pending' || status == 'draft' || status == 'error';
                          return _Bubble(
                            message: message,
                            media: _media,
                            unit: unit,
                            picked: selected.contains(id),
                            hide: leaving.contains(id),
                            onPress: picking ? () => _toggle(id) : null,
                            onHold: gone ? null : () => _toggle(id),
                            onCancel: !gone && !picking && inFlight ? () => _cancel(id) : null,
                          );
                        },
                      ),
          ),
          if (gone)
            const SizedBox.shrink()
          else
          Container(
            padding: const EdgeInsets.fromLTRB(12, 8, 12, 12),
            decoration: const BoxDecoration(border: Border(top: BorderSide(color: lime, width: 2))),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                if (attachment != null) ...[
                  const SizedBox(height: 8),
                  Row(
                    children: [
                      ClipRRect(
                        borderRadius: luarRadius,
                        child: Image.memory(attachment!, width: 72, height: 72, fit: BoxFit.cover),
                      ),
                      IconButton(
                        onPressed: sending
                            ? null
                            : () {
                                setState(() => attachment = null);
                                _onCompose();
                              },
                        tooltip: 'Remove photo',
                        icon: const Icon(Icons.close, color: lime),
                      ),
                    ],
                  ),
                ],
                const SizedBox(height: 8),
                Row(
                  children: [
                    IconButton(
                      onPressed: sending || compressing ? null : _attach,
                      tooltip: 'Attach a photo',
                      icon: compressing
                          ? const LuarMotion(size: 18)
                          : const Icon(Icons.image_outlined, color: lime),
                    ),
                    Expanded(child: TextField(controller: _text, minLines: 1, maxLines: 4, decoration: const InputDecoration(hintText: 'Note'))),
                    const SizedBox(width: 8),
                    IconButton(
                      onPressed: sending || compressing ? null : _sendText,
                      icon: sending
                          ? const SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2, color: lime))
                          : const Icon(Icons.send, color: lime),
                    ),
                  ],
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  String _costLine(int unit) {
    final weight = notesLabel(noteUnits(cost!, unit));
    final photo = attachment != null;
    final words = _text.text.trim().isNotEmpty;
    if (photo && words) {
      return rename ? 'The photo and the note spend $weight, including your new name.' : 'The photo and the note spend $weight.';
    }
    if (photo) {
      return rename ? 'This photo spends $weight, including your new name.' : 'This photo spends $weight.';
    }
    return rename ? 'This note spends $weight and tells them your new name.' : 'This note spends $weight.';
  }
}

Widget _statusMark(String status, Color color) {
  final style = TextStyle(color: color, fontSize: 11);
  switch (status) {
    case 'sending':
    case 'pending':
    case 'draft':
      return LuarMotion(size: 12, color: color);
    case 'error':
      return Text('not delivered', style: style);
    case 'mailbox':
      return Text('at the mailbox', style: style);
    case 'sent':
      return Text('sent', style: style);
    case 'held':
      return Text('on this phone', style: style);
    case 'read':
      return Text('seen', style: style);
    default:
      return const SizedBox.shrink();
  }
}

class _Bubble extends StatelessWidget {
  const _Bubble({required this.message, required this.media, required this.unit, required this.picked, required this.hide, this.onPress, this.onHold, this.onCancel});
  final Map<String, dynamic> message;
  final Future<File?> Function(String id) media;
  final int unit;
  final bool picked;
  final bool hide;
  final VoidCallback? onPress;
  final VoidCallback? onHold;
  final VoidCallback? onCancel;

  @override
  Widget build(BuildContext context) {
    final mine = message['dir'] == 'out';
    final kind = '${message['kind']}';
    final text = '${message['text']}';
    final status = '${message['status']}';
    if (kind == 'service') {
      if (text == 'need-gift' || text.startsWith('nick:') || text.startsWith('drop:')) return const SizedBox.shrink();
      final line = text.startsWith('gift:') ? 'A block of Luarzinho changed hands.' : text;
      return Padding(padding: const EdgeInsets.symmetric(vertical: 8, horizontal: 12), child: Center(child: Text(line, textAlign: TextAlign.center)));
    }
    final foreground = mine ? ink : lime;
    return Vanish(
      hide: hide,
      child: Semantics(
      selected: picked,
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: onPress,
        onLongPress: onHold,
        child: Stack(
          children: [
            if (picked)
              Positioned(
                left: mine ? null : 0,
                right: mine ? 0 : null,
                top: 0,
                bottom: 0,
                width: 4,
                child: const ColoredBox(color: lime),
              ),
            Align(
              alignment: mine ? Alignment.centerRight : Alignment.centerLeft,
              child: Container(
                margin: const EdgeInsets.fromLTRB(16, 3, 16, 3),
                constraints: const BoxConstraints(maxWidth: 280),
                child: ChatBalloon(
                  mine: mine,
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
                            if (file == null) return const LuarMotion(size: 18, label: 'Photo');
                            return GestureDetector(
                              onTap: onPress != null
                                  ? null
                                  : () {
                                      Navigator.of(context).push(PageRouteBuilder<void>(
                                        transitionDuration: const Duration(milliseconds: 180),
                                        reverseTransitionDuration: const Duration(milliseconds: 140),
                                        pageBuilder: (_, __, ___) => _PhotoPage(file: file),
                                        transitionsBuilder: (_, animation, __, child) => FadeTransition(opacity: animation, child: child),
                                      ));
                                    },
                              child: ClipRRect(
                                borderRadius: luarRadius,
                                child: Image.file(file, gaplessPlayback: true),
                              ),
                            );
                          },
                        ),
                        if (kind != 'sticker' && kind != 'image') Text(text),
                        const SizedBox(height: 4),
                        if (mine)
                          Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              _statusMark(status, foreground),
                              if (onCancel != null && noteUnits((message['cost'] as num?)?.toInt() ?? 0, unit) > 0) ...[
                                const SizedBox(width: 8),
                                Text(notesLabel(noteUnits((message['cost'] as num?)?.toInt() ?? 0, unit)), style: TextStyle(color: foreground, fontSize: 11)),
                              ],
                              if (onCancel != null) ...[
                                const SizedBox(width: 8),
                                GestureDetector(
                                  onTap: onCancel,
                                  child: Text('Cancel', style: TextStyle(color: foreground, fontSize: 11, decoration: TextDecoration.underline)),
                                ),
                              ],
                            ],
                          )
                        else if (noteUnits((message['cost'] as num?)?.toInt() ?? 0, unit) > 0)
                          Text(notesLabel(noteUnits((message['cost'] as num?)?.toInt() ?? 0, unit)), style: TextStyle(color: foreground, fontSize: 11)),
                        if (mine && onCancel == null && noteUnits((message['cost'] as num?)?.toInt() ?? 0, unit) > 0)
                          Text(notesLabel(noteUnits((message['cost'] as num?)?.toInt() ?? 0, unit)), style: TextStyle(color: foreground, fontSize: 11)),
                      ],
                    ),
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
      ),
    );
  }
}

class _PhotoPage extends StatelessWidget {
  const _PhotoPage({required this.file});
  final File file;

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: ink,
      appBar: AppBar(
        backgroundColor: ink,
        title: const Text('Photo'),
        actions: [
          IconButton(
            tooltip: 'Close',
            onPressed: () => Navigator.of(context).pop(),
            icon: const Icon(Icons.close, color: lime),
          ),
        ],
      ),
      body: Center(
        child: InteractiveViewer(
          child: Image.file(file, fit: BoxFit.contain),
        ),
      ),
    );
  }
}
