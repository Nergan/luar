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
  final attachments = <_Shot>[];
  int _shotSeq = 0;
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
    if (body.isEmpty && attachments.isEmpty) {
      setState(() => cost = null);
      return;
    }
    unawaited(_quote(generation, body, List<_Shot>.of(attachments)));
  }

  Future<void> _quote(int generation, String body, List<_Shot> shots) async {
    final kind = shots.isEmpty ? 'text' : 'bundle';
    final len = shots.isEmpty ? utf8.encode(body).length : bundleLen(utf8.encode(body).length, shots.map((shot) => shot.bytes.length).toList());
    final reply = await widget.session.command({'op': 'preview', 'conv': widget.conv, 'kind': kind, 'len': len});
    if (!mounted || generation != _previewGen) return;
    if (reply['ok'] != true) {
      setState(() {
        error = uiCopy('${reply['error'] ?? ''}');
        cost = null;
      });
      return;
    }
    setState(() {
      cost = (reply['cost'] as num?)?.toInt() ?? 0;
      rename = reply['rename'] == true;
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
      if (!quiet && mounted && reply['error'] != null && '${reply['error']}' != 'Luar is still opening.' && '${reply['error']}' != 'luar is still opening.') {
        setState(() => error = uiCopy('${reply['error']}'));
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
        title: Text(uiCopy('Cancel this note?')),
        content: Text(uiCopy('The luarzinho it spends stay spent, because those bytes are already used. The other phone will not receive it.')),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context, false), child: Text(uiCopy('Keep sending'))),
          TextButton(onPressed: () => Navigator.pop(context, true), child: Text(uiCopy('Cancel send'))),
        ],
      ),
    );
    if (go != true || !mounted) return;
    final reply = await widget.session.command({'op': 'recall', 'conv': widget.conv, 'id': id});
    if (!mounted) return;
    if (reply['ok'] != true) {
      setState(() => error = uiCopy('${reply['error'] ?? 'That note could not be cancelled.'}'));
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
    final shots = List<_Shot>.of(attachments);
    if (sending || compressing || (body.trim().isEmpty && shots.isEmpty)) return;
    if (shots.isNotEmpty) {
      if (cost == null) {
        await _quote(_previewGen, body, shots);
        if (!mounted || cost == null) return;
      }
      final weight = notesLabel(noteUnits(cost ?? 0, unitOf(balance)));
      final withText = body.trim().isNotEmpty;
      final go = await showDialog<bool>(
        context: context,
        builder: (context) => AlertDialog(
          title: Text(uiCopy(withText ? 'Send these photos and this note?' : 'Send these photos?')),
          content: Text(
            uiCopy(
              rename
                  ? '${withText ? 'The photos and the note' : 'They'} will spend $weight, including your new name. The last block stays reserved for text.'
                  : '${withText ? 'The photos and the note' : 'They'} will spend $weight. The last block stays reserved for text.',
            ),
          ),
          actions: [
            TextButton(onPressed: () => Navigator.pop(context, false), child: Text(uiCopy('Cancel'))),
            TextButton(onPressed: () => Navigator.pop(context, true), child: Text(uiCopy('Send'))),
          ],
        ),
      );
      if (go != true || !mounted) return;
    }
    setState(() => sending = true);
    try {
      final reply = shots.isEmpty
          ? await widget.session.command({'op': 'send', 'conv': widget.conv, 'kind': 'text', 'text': body})
          : await widget.session.command({
              'op': 'send',
              'conv': widget.conv,
              'kind': 'bundle',
              'text': body,
              'photos_b64': shots.map((shot) => base64Encode(shot.bytes)).toList(),
            });
      if (!mounted) return;
      if (reply['ok'] != true) {
        setState(() => error = uiCopy('${reply['error']}'));
        return;
      }
      setState(() => attachments.clear());
      _text.clear();
      await _showLocal();
      unawaited(_refresh(quiet: true, again: true));
    } finally {
      if (mounted) setState(() => sending = false);
    }
  }

  Future<void> _attach() async {
    if (sending || compressing) return;
    if (attachments.length >= 10) {
      setState(() => error = uiCopy('Keep a message to ten photos.'));
      return;
    }
    final picked = await ImagePicker().pickMultiImage();
    if (picked.isEmpty || !mounted) return;
    final room = 10 - attachments.length;
    final chosen = picked.take(room).toList();
    final originals = <Uint8List>[];
    for (final file in chosen) {
      originals.add(await file.readAsBytes());
      if (!mounted) return;
    }
    final choice = await showDialog<String>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(uiCopy(originals.length == 1 ? 'Send this photo?' : 'Send these photos?')),
        content: Text(uiCopy('A smaller photo spends less luarzinho. The original is sent as it is when it fits in 1.5 mb.')),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context, 'original'), child: Text(uiCopy('Keep original'))),
          TextButton(onPressed: () => Navigator.pop(context, 'compress'), child: Text(uiCopy('Compress'))),
        ],
      ),
    );
    if (choice == null || !mounted) return;
    if (choice == 'original') {
      final ready = <Uint8List>[];
      for (final original in originals) {
        if (original.length > 1500000) {
          final go = await showDialog<bool>(
            context: context,
            builder: (context) => AlertDialog(
              title: Text(uiCopy('This photo is too large?')),
              content: Text(uiCopy('luar can send a photo up to 1.5 mb. Compress it, or pick a smaller one.')),
              actions: [
                TextButton(onPressed: () => Navigator.pop(context, false), child: Text(uiCopy('Cancel'))),
                TextButton(onPressed: () => Navigator.pop(context, true), child: Text(uiCopy('Compress'))),
              ],
            ),
          );
          if (go != true || !mounted) {
            setState(() => error = uiCopy('That photo is larger than 1.5 mb, so it was not attached.'));
            continue;
          }
          final compressed = await _compress(original);
          if (compressed != null) ready.add(compressed);
        } else {
          ready.add(original);
        }
      }
      _addShots(ready);
      return;
    }
    setState(() => compressing = true);
    try {
      final ready = <Uint8List>[];
      for (final original in originals) {
        final compressed = await _compress(original);
        if (compressed != null) ready.add(compressed);
      }
      _addShots(ready);
    } finally {
      if (mounted) setState(() => compressing = false);
    }
  }

  Future<Uint8List?> _compress(Uint8List original) async {
    var bytes = original;
    for (final quality in [70, 50, 35, 20]) {
      if (bytes.length <= 90000) break;
      final compressed = await FlutterImageCompress.compressWithList(bytes, quality: quality, minWidth: 1280, minHeight: 1280);
      if (compressed.isEmpty) break;
      bytes = Uint8List.fromList(compressed);
    }
    if (bytes.length > 1500000) {
      if (mounted) setState(() => error = uiCopy('That photo is still larger than 1.5 mb after compression.'));
      return null;
    }
    return bytes;
  }

  void _addShots(List<Uint8List> shots) {
    if (!mounted || shots.isEmpty) return;
    setState(() {
      for (final bytes in shots) {
        if (attachments.length >= 10) break;
        attachments.add(_Shot(_shotSeq++, bytes));
      }
      error = '';
    });
    _onCompose();
  }

  Future<void> _gift() async {
    if (gifting) return;
    setState(() => gifting = true);
    final reply = await widget.session.command({'op': 'gift', 'conv': widget.conv});
    if (!mounted) return;
      setState(() {
      gifting = false;
      error = reply['ok'] == true ? uiCopy('One spare block was handed over.') : uiCopy('${reply['error']}');
    });
    await _refresh();
  }

  Future<void> _dropSelected() async {
    final ids = selected.toList();
    if (ids.isEmpty) return;
    final go = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(uiCopy(ids.length == 1 ? 'Delete this note?' : 'Delete these notes?')),
        content: Text(uiCopy('They disappear on this phone and on the other phone.')),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context, false), child: Text(uiCopy('Keep'))),
          TextButton(onPressed: () => Navigator.pop(context, true), child: Text(uiCopy('Delete'))),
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
        error = uiCopy('${reply['error'] ?? 'Those notes could not be deleted.'}');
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
    final who = title.isEmpty ? uiCopy('In person') : title;
    final gone = balance['peer_gone'] == true;
    final emptyPad = loaded && ((balance['left'] as num?)?.toInt() ?? 0) == 0 && messages.every((item) => item['kind'] == 'service');
    final quiet = loaded && !gone && !emptyPad && messages.every(_hiddenService);
    final unit = unitOf(balance);
    return Scaffold(
      appBar: AppBar(
        title: picking
            ? Text(uiCopy('${selected.length} selected'))
            : Row(
                children: [
                  Flexible(child: Text(who, maxLines: 1, overflow: TextOverflow.ellipsis)),
                  const SizedBox(width: 8),
                  OnlineDot(online: balance['peer_online'] == true),
                ],
              ),
        actions: picking
            ? [
                IconButton(onPressed: () => setState(() { selected.clear(); picking = false; }), tooltip: uiCopy('Cancel'), icon: const Icon(Icons.close)),
                IconButton(onPressed: _dropSelected, tooltip: uiCopy('Delete notes'), icon: const Icon(Icons.delete_outline)),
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
            Padding(
              padding: const EdgeInsets.all(16),
              child: Text(uiCopy('This chat has no luarzinho yet. Meet again and add some.')),
            ),
          if ('${balance['warning'] ?? ''}'.isNotEmpty)
            Container(
              width: double.infinity,
              padding: const EdgeInsets.all(12),
              decoration: const BoxDecoration(border: Border(bottom: BorderSide(color: lime, width: 2))),
              child: Text(uiCopy('${balance['warning']}')),
            ),
          if (nudge)
            Container(
              width: double.infinity,
              padding: const EdgeInsets.all(12),
              decoration: const BoxDecoration(border: Border(bottom: BorderSide(color: lime, width: 2))),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(uiCopy('Your side has much more luarzinho. A spare block can be handed over.')),
                  const SizedBox(height: 8),
                  OutlinedButton(
                    onPressed: gifting ? null : _gift,
                    child: gifting
                        ? Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              const LuarMotion(size: 16),
                              const SizedBox(width: 8),
                              Text(uiCopy('Handing over one block')),
                            ],
                          )
                        : Text(uiCopy('Hand over one block')),
                  ),
                ],
              ),
            ),
          if (error.isNotEmpty) Padding(padding: const EdgeInsets.all(12), child: Text(error)),
          Expanded(
            child: RefreshIndicator(
              color: lime,
              backgroundColor: ink,
              onRefresh: () => _refresh(),
              notificationPredicate: (notification) {
                if (notification.depth != 0) return false;
                final metrics = notification.metrics;
                if (metrics.axis != Axis.vertical) return false;
                return metrics.extentAfter <= 0.0 || metrics.maxScrollExtent <= 0.0;
              },
              child: !loaded
                ? ListView(
                    physics: const AlwaysScrollableScrollPhysics(),
                    children: [SizedBox(height: 160, child: Center(child: LuarMotion(size: 88, label: uiCopy('Opening this chat'))))],
                  )
                : gone
                ? ListView(
                    physics: const AlwaysScrollableScrollPhysics(),
                    children: [
                      Padding(
                        padding: const EdgeInsets.all(24),
                        child: Text(uiCopy('The other phone deleted this chat. Close it, and it will leave this phone too.'), textAlign: TextAlign.center),
                      ),
                    ],
                  )
                : quiet
                    ? ListView(
                        physics: const AlwaysScrollableScrollPhysics(),
                        children: [
                          Padding(padding: const EdgeInsets.all(24), child: Text(uiCopy('No notes in this chat yet.'), textAlign: TextAlign.center)),
                        ],
                      )
                    : ListView.builder(
                        reverse: true,
                        physics: const AlwaysScrollableScrollPhysics(),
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
                if (attachments.isNotEmpty) ...[
                  const SizedBox(height: 8),
                  SizedBox(
                    height: 88,
                    child: ReorderableListView.builder(
                      scrollDirection: Axis.horizontal,
                      buildDefaultDragHandles: false,
                      itemCount: attachments.length,
                      onReorderItem: (from, to) {
                        setState(() {
                          final shot = attachments.removeAt(from);
                          attachments.insert(to, shot);
                        });
                      },
                      itemBuilder: (context, index) {
                        final shot = attachments[index];
                        return ReorderableDragStartListener(
                          key: ValueKey(shot.id),
                          index: index,
                          child: Padding(
                            padding: const EdgeInsets.only(right: 8),
                            child: Stack(
                              children: [
                                ClipRRect(
                                  borderRadius: luarRadius,
                                  child: Image.memory(shot.bytes, width: 72, height: 72, fit: BoxFit.cover),
                                ),
                                Positioned(
                                  right: 0,
                                  top: 0,
                                  child: IconButton(
                                    visualDensity: VisualDensity.compact,
                                    onPressed: sending
                                        ? null
                                        : () {
                                            setState(() => attachments.removeAt(index));
                                            _onCompose();
                                          },
                                    tooltip: uiCopy('Remove photo'),
                                    icon: const Icon(Icons.close, color: lime, size: 18),
                                  ),
                                ),
                              ],
                            ),
                          ),
                        );
                      },
                    ),
                  ),
                ],
                const SizedBox(height: 8),
                Row(
                  children: [
                    IconButton(
                      onPressed: sending || compressing ? null : _attach,
                      tooltip: uiCopy('Attach a photo'),
                      icon: compressing
                          ? const LuarMotion(size: 18)
                          : const Icon(Icons.image_outlined, color: lime),
                    ),
                    Expanded(child: TextField(controller: _text, minLines: 1, maxLines: 4, decoration: InputDecoration(hintText: uiCopy('Note')))),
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
    final photo = attachments.isNotEmpty;
    final words = _text.text.trim().isNotEmpty;
    if (photo && words) {
      return uiCopy(rename ? 'The photos and the note spend $weight, including your new name.' : 'The photos and the note spend $weight.');
    }
    if (photo) {
      return uiCopy(rename ? 'These photos spend $weight, including your new name.' : 'These photos spend $weight.');
    }
    return uiCopy(rename ? 'This note spends $weight and tells them your new name.' : 'This note spends $weight.');
  }
}

class _Shot {
  const _Shot(this.id, this.bytes);
  final int id;
  final Uint8List bytes;
}

Widget _statusMark(String status, Color color) {
  final style = TextStyle(color: color, fontSize: 11);
  switch (status) {
    case 'sending':
    case 'pending':
    case 'draft':
      return LuarMotion(size: 12, color: color);
    case 'error':
      return Text(uiCopy('not delivered'), style: style);
    case 'mailbox':
      return Text(uiCopy('at the mailbox'), style: style);
    case 'sent':
      return Text(uiCopy('sent'), style: style);
    case 'held':
      return Text(uiCopy('on this phone'), style: style);
    case 'read':
      return Text(uiCopy('seen'), style: style);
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
      final line = text.startsWith('gift:') ? uiCopy('A block of luarzinho changed hands.') : text;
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
                        if (kind == 'image') _PhotoThumb(id: '${message['media']}', media: media, onPress: onPress),
                        if (kind == 'bundle') ...[
                          for (final photo in _photosOf(message))
                            Padding(
                              padding: const EdgeInsets.only(bottom: 6),
                              child: _PhotoThumb(id: photo, media: media, onPress: onPress),
                            ),
                          if (text.isNotEmpty) Text(text),
                        ],
                        if (kind != 'sticker' && kind != 'image' && kind != 'bundle') Text(text),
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
                                  child: Text(uiCopy('Cancel'), style: TextStyle(color: foreground, fontSize: 11, decoration: TextDecoration.underline)),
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

List<String> _photosOf(Map<String, dynamic> message) {
  final raw = message['photos'];
  if (raw is List) return raw.map((item) => '$item').where((item) => item.isNotEmpty).toList();
  return const [];
}

class _PhotoThumb extends StatelessWidget {
  const _PhotoThumb({required this.id, required this.media, this.onPress});
  final String id;
  final Future<File?> Function(String id) media;
  final VoidCallback? onPress;

  @override
  Widget build(BuildContext context) {
    return FutureBuilder<File?>(
      future: media(id),
      builder: (context, snapshot) {
        final file = snapshot.data;
        if (file == null) return LuarMotion(size: 18, label: uiCopy('Photo'));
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
        title: Text(uiCopy('Photo')),
        actions: [
          IconButton(
            tooltip: uiCopy('Close'),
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
