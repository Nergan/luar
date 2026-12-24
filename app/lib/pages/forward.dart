import 'dart:convert';

import 'package:flutter/material.dart';

import '../format.dart';
import '../press.dart';
import '../session.dart';
import '../theme.dart';
import '../widgets.dart';

class ForwardPage extends StatefulWidget {
  const ForwardPage({super.key, required this.session, required this.conv, required this.ids});
  final Session session;
  final String conv;
  final List<String> ids;

  @override
  State<ForwardPage> createState() => _ForwardPageState();
}

class _ForwardPageState extends State<ForwardPage> {
  final _text = TextEditingController();
  List<Map<String, dynamic>> notes = [];
  List<Map<String, dynamic>> chats = [];
  final chosen = <String>{};
  final myself = <String>{};
  final leftAfter = <String, int>{};
  final costs = <String, int>{};
  int weight = 0;
  String error = '';
  bool loading = true;
  bool sending = false;

  @override
  void initState() {
    super.initState();
    _text.addListener(_quote);
    _boot();
  }

  @override
  void dispose() {
    _text.dispose();
    super.dispose();
  }

  Future<void> _boot() async {
    final collected = <Map<String, dynamic>>[];
    for (final id in widget.ids) {
      final reply = await widget.session.command({'op': 'piece', 'conv': widget.conv, 'id': id, 'flat': false});
      if (reply['ok'] != true) {
        if (mounted) setState(() => error = uiCopy('${reply['error']}'));
        continue;
      }
      final raw = reply['notes'];
      if (raw is List) {
        collected.addAll(raw.whereType<Map>().map((item) => Map<String, dynamic>.from(item)));
      }
    }
    final list = await widget.session.command({'op': 'list'});
    final rawChats = list['chats'];
    if (!mounted) return;
    setState(() {
      notes = collected;
      chats = rawChats is List
          ? rawChats.whereType<Map>().map((item) => Map<String, dynamic>.from(item)).where((item) => item['closing'] != true && item['peer_gone'] != true).toList()
          : [];
      loading = false;
    });
    await _quote();
  }

  Future<Map<String, dynamic>?> _packed({required bool flat}) async {
    if (flat) {
      final flatNotes = <Map<String, dynamic>>[];
      for (final id in widget.ids) {
        final reply = await widget.session.command({'op': 'piece', 'conv': widget.conv, 'id': id, 'flat': true});
        final raw = reply['notes'];
        if (raw is List) flatNotes.addAll(raw.whereType<Map>().map((item) => Map<String, dynamic>.from(item)));
      }
      final text = StringBuffer(_text.text.trim());
      final parts = <Map<String, dynamic>>[];
      for (final note in flatNotes) {
        final line = '${note['text'] ?? ''}'.trim();
        if (line.isNotEmpty) {
          if (text.isNotEmpty) text.write('\n');
          text.write(line);
        }
        final raw = note['parts'];
        if (raw is List) {
          for (final part in raw.whereType<Map>()) {
            if ('${part['kind']}' == 'forward') continue;
            parts.add(Map<String, dynamic>.from(part));
          }
        }
      }
      if (parts.isEmpty) return {'kind': 'text', 'text': text.toString(), 'len': utf8.encode(text.toString()).length};
      return {'kind': 'bundle', 'text': text.toString(), 'parts': parts, 'len': _bundleLen(text.toString(), parts)};
    }
    final packed = await widget.session.command({'op': 'pack_forward', 'text': '', 'notes': notes});
    if (packed['ok'] != true) return null;
    final body = '${packed['body_b64']}';
    final bytes = base64Decode(body);
    final extra = _text.text.trim();
    final parts = [
      {'kind': 'forward', 'name': '', 'secs': 0, 'body_b64': body},
    ];
    return {'kind': 'bundle', 'text': extra, 'parts': parts, 'len': _bundleLen(extra, parts), 'forward_len': bytes.length};
  }

  int _bundleLen(String text, List<Map<String, dynamic>> parts) {
    return bundleLen(
      utf8.encode(text).length,
      parts.map((part) {
        final body = base64Decode('${part['body_b64'] ?? ''}');
        return BundlePartLen(kind: '${part['kind']}', nameLen: utf8.encode('${part['name'] ?? ''}').length, bytes: body.length);
      }).toList(),
    );
  }

  Future<void> _quote() async {
    if (notes.isEmpty) return;
    final nested = await _packed(flat: false);
    final flat = await _packed(flat: true);
    if (!mounted || nested == null || flat == null) return;
    final nextCosts = <String, int>{};
    final nextLeft = <String, int>{};
    for (final chat in chats) {
      final conv = '${chat['conv']}';
      final body = myself.contains(conv) ? flat : nested;
      final reply = await widget.session.command({'op': 'preview', 'conv': conv, 'kind': body['kind'], 'len': body['len']});
      final cost = (reply['cost'] as num?)?.toInt() ?? 0;
      final left = (chat['left'] as num?)?.toInt() ?? 0;
      nextCosts[conv] = cost;
      nextLeft[conv] = left - cost;
    }
    if (!mounted) return;
    setState(() {
      weight = (nested['len'] as num?)?.toInt() ?? 0;
      costs
        ..clear()
        ..addAll(nextCosts);
      leftAfter
        ..clear()
        ..addAll(nextLeft);
    });
  }

  Future<void> _send() async {
    if (chosen.isEmpty || sending) return;
    setState(() => sending = true);
    try {
      for (final conv in chosen) {
        final body = await _packed(flat: myself.contains(conv));
        if (body == null) continue;
        final left = leftAfter[conv] ?? 0;
        if (left < 0) {
          setState(() => error = uiCopy('One of those chats does not have enough luarzinho.'));
          continue;
        }
        final reply = body['kind'] == 'text'
            ? await widget.session.command({'op': 'send', 'conv': conv, 'kind': 'text', 'text': body['text']})
            : await widget.session.command({'op': 'send', 'conv': conv, 'kind': 'bundle', 'text': body['text'], 'parts': body['parts']});
        if (reply['ok'] != true && mounted) {
          setState(() => error = uiCopy('${reply['error']}'));
        }
      }
      if (mounted) Navigator.pop(context, true);
    } finally {
      if (mounted) setState(() => sending = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: Text(uiCopy('Forward'))),
      body: Swap(
          child: loading
          ? Center(key: const ValueKey('loading'), child: LuarMotion(size: 48, label: uiCopy('Opening chats')))
          : Column(
              key: const ValueKey('list'),
              children: [
                Padding(
                  padding: const EdgeInsets.all(16),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(uiCopy('These notes weigh ${groupedCount(weight)}.')),
                      const SizedBox(height: 8),
                      TextField(
                        controller: _text,
                        minLines: 1,
                        maxLines: 4,
                        decoration: InputDecoration(hintText: uiCopy('Add a note')),
                      ),
                      Reveal(show: error.isNotEmpty, child: Padding(padding: const EdgeInsets.only(top: 8), child: Text(error))),
                    ],
                  ),
                ),
                Expanded(
                  child: ListView.builder(
                    itemCount: chats.length,
                    itemBuilder: (context, index) {
                      final chat = chats[index];
                      final conv = '${chat['conv']}';
                      final cost = costs[conv] ?? 0;
                      final left = leftAfter[conv] ?? 0;
                      final enough = left >= 0 && cost > 0;
                      final on = chosen.contains(conv);
                      return Arrive(
                        key: ValueKey(conv),
                        child: Container(
                        decoration: const BoxDecoration(border: Border(bottom: BorderSide(color: lime, width: 2))),
                        child: Column(
                          children: [
                            ListTile(
                              enabled: enough || on,
                              title: on
                                  ? _MyselfMark(
                                      name: '${chat['name']}',
                                      mine: myself.contains(conv),
                                      onTap: () {
                                        setState(() {
                                          if (myself.contains(conv)) {
                                            myself.remove(conv);
                                          } else {
                                            myself.add(conv);
                                          }
                                        });
                                        _quote();
                                      },
                                    )
                                  : Text('${chat['name']}'),
                              subtitle: Text('❍ costs ${groupedCount(cost)} · left ${groupedCount(left < 0 ? 0 : left)}'),
                              trailing: Swap(child: Icon(on ? Icons.check_circle : Icons.circle_outlined, key: ValueKey(on), color: lime)),
                              onTap: enough || on
                                  ? () {
                                      setState(() {
                                        if (on) {
                                          chosen.remove(conv);
                                          myself.remove(conv);
                                        } else {
                                          chosen.add(conv);
                                        }
                                      });
                                    }
                                  : null,
                            ),
                          ],
                        ),
                        ),
                      );
                    },
                  ),
                ),
                Padding(
                  padding: const EdgeInsets.all(16),
                  child: FilledButton(
                    onPressed: chosen.isEmpty || sending ? null : _send,
                    child: Swap(child: Text(uiCopy(sending ? 'Sending' : 'Send'), key: ValueKey(sending))),
                  ),
                ),
              ],
            ),
          ),
    );
  }
}

class _MyselfMark extends StatelessWidget {
  const _MyselfMark({required this.name, required this.mine, required this.onTap});
  final String name;
  final bool mine;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return Row(
      children: [
        Flexible(
          child: AnimatedDefaultTextStyle(
            duration: const Duration(milliseconds: 160),
            style: TextStyle(
              color: lime,
              fontSize: 16,
              decoration: mine ? TextDecoration.lineThrough : TextDecoration.none,
              decorationColor: lime,
            ),
            child: Text(name, maxLines: 1, overflow: TextOverflow.ellipsis),
          ),
        ),
        const Text(' · '),
        Pressable(
          onTap: onTap,
          child: AnimatedDefaultTextStyle(
            duration: const Duration(milliseconds: 160),
            style: TextStyle(
              color: lime,
              fontSize: 16,
              decoration: mine ? TextDecoration.none : TextDecoration.lineThrough,
              decorationColor: lime,
            ),
            child: const Text('me'),
          ),
        ),
      ],
    );
  }
}
