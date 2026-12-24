import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:path_provider/path_provider.dart';
import 'package:video_compress_next/video_compress_next.dart';

import '../album.dart';
import '../format.dart';
import '../press.dart';
import '../session.dart';
import '../theme.dart';
import '../widgets.dart';

class BrowsePage extends StatefulWidget {
  const BrowsePage({super.key, required this.session, required this.conv, required this.born});
  final Session session;
  final String conv;
  final int born;

  @override
  State<BrowsePage> createState() => _BrowsePageState();
}

class _BrowsePageState extends State<BrowsePage> {
  final _query = TextEditingController();
  String kind = 'all';
  String error = '';
  bool loading = true;
  bool searched = false;
  List<Map<String, dynamic>> items = [];
  List<Map<String, dynamic>> hits = [];
  final _files = <String, Future<File?>>{};

  static const tabs = [
    ('all', 'All'),
    ('photo', 'Pictures'),
    ('video', 'Videos'),
    ('voice', 'Voice'),
    ('audio', 'Audio'),
    ('circle', 'Circles'),
    ('file', 'Documents'),
  ];

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void dispose() {
    _query.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    setState(() {
      loading = true;
      error = '';
    });
    final reply = await widget.session.command({'op': 'attachments', 'conv': widget.conv, 'kind': kind, 'limit': 80});
    if (!mounted) return;
    final raw = reply['items'];
    setState(() {
      loading = false;
      items = raw is List ? raw.whereType<Map>().map((item) => Map<String, dynamic>.from(item)).toList() : [];
      if (reply['ok'] != true) error = uiCopy('${reply['error'] ?? 'Those attachments could not be read.'}');
    });
  }

  Future<File?> _media(ChatPart part) {
    return _files.putIfAbsent(part.id, () async {
      final dir = await getTemporaryDirectory();
      final dest = '${dir.path}/${part.id}.${mediaExt(part)}';
      final existing = File(dest);
      if (await existing.exists() && await existing.length() > 0) return existing;
      final reply = await widget.session.command({'op': 'media', 'conv': widget.conv, 'id': part.id, 'dest': dest});
      if (reply['ok'] != true) return null;
      return File(dest);
    });
  }

  Future<void> _search() async {
    final text = _query.text.trim();
    if (text.isEmpty) {
      setState(() {
        hits = [];
        searched = false;
      });
      return;
    }
    final when = parseWhen(text);
    if (when != null) {
      final now = DateTime.now().millisecondsSinceEpoch ~/ 1000;
      final problem = whenProblem(when, born: widget.born, now: now);
      if (problem != null) {
        setState(() {
          error = uiCopy(problem);
          hits = [];
          searched = true;
        });
        return;
      }
      final reply = await widget.session.command({
        'op': 'search_when',
        'conv': widget.conv,
        'from': when.from,
        'to': when.to,
        'limit': 40,
      });
      if (!mounted) return;
      final raw = reply['hits'];
      setState(() {
        searched = true;
        error = reply['ok'] == true ? '' : uiCopy('${reply['error']}');
        hits = raw is List ? raw.whereType<Map>().map((item) => Map<String, dynamic>.from(item)).toList() : [];
      });
      return;
    }
    if (RegExp(r'^\d').hasMatch(text) && text.contains('.')) {
      setState(() {
        error = uiCopy('Write the date as 24.12.26 or 24.12.26 18:42.');
        hits = [];
        searched = true;
      });
      return;
    }
    final reply = await widget.session.command({'op': 'search', 'conv': widget.conv, 'query': text, 'kind': 'all', 'limit': 40});
    if (!mounted) return;
    final raw = reply['hits'];
    setState(() {
      searched = true;
      error = reply['ok'] == true ? '' : uiCopy('${reply['error']}');
      hits = raw is List ? raw.whereType<Map>().map((item) => Map<String, dynamic>.from(item)).toList() : [];
    });
  }

  void _jump(String id) => Navigator.pop(context, id);

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: Text(uiCopy('This chat'))),
      body: Column(
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 8, 16, 8),
            child: TextField(
              controller: _query,
              decoration: InputDecoration(
                hintText: uiCopy('Search text or 24.12.26 18:42'),
                filled: false,
                border: const UnderlineInputBorder(borderSide: BorderSide(color: lime, width: 2)),
                enabledBorder: const UnderlineInputBorder(borderSide: BorderSide(color: lime, width: 2)),
                focusedBorder: const UnderlineInputBorder(borderSide: BorderSide(color: lime, width: 2)),
              ),
              onSubmitted: (_) => _search(),
              onChanged: (_) {
                if (_query.text.trim().isEmpty) {
                  setState(() {
                    hits = [];
                    searched = false;
                  });
                }
              },
            ),
          ),
          SizedBox(
            height: 44,
            child: ListView(
              scrollDirection: Axis.horizontal,
              padding: const EdgeInsets.symmetric(horizontal: 12),
              children: [
                for (final tab in tabs)
                  Padding(
                    padding: const EdgeInsets.only(right: 8),
                    child: Pressable(
                      onTap: () {
                        setState(() => kind = tab.$1);
                        _load();
                      },
                      child: AnimatedContainer(
                        duration: const Duration(milliseconds: 140),
                        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                        decoration: BoxDecoration(
                          borderRadius: luarRadius,
                          border: Border.all(color: lime, width: 2),
                          color: kind == tab.$1 ? lime : ink,
                        ),
                        child: Text(uiCopy(tab.$2), style: TextStyle(color: kind == tab.$1 ? ink : lime)),
                      ),
                    ),
                  ),
              ],
            ),
          ),
          Reveal(show: error.isNotEmpty, child: Padding(padding: const EdgeInsets.all(12), child: Text(error))),
          Expanded(
            child: Swap(
              child: searched && hits.isEmpty && error.isEmpty
                ? Center(key: const ValueKey('empty-search'), child: Text(uiCopy('Nothing found.')))
                : hits.isNotEmpty
                    ? ListView.builder(
                        key: const ValueKey('hits'),
                        itemCount: hits.length,
                        itemBuilder: (context, index) {
                          final hit = hits[index];
                          final text = '${hit['text'] ?? ''}';
                          return Arrive(
                            key: ValueKey('${hit['id']}'),
                            child: ListTile(
                            title: Text(text.isEmpty ? uiCopy('${hit['kind']}') : text, maxLines: 2, overflow: TextOverflow.ellipsis),
                            subtitle: Text(whenLabel((hit['at'] as num?)?.toInt() ?? 0)),
                            trailing: Pressable(
                              onTap: () => _jump('${hit['id']}'),
                              child: const Padding(padding: EdgeInsets.all(8), child: Icon(Icons.north_east, color: lime)),
                            ),
                          ),
                          );
                        },
                      )
                    : loading
                        ? Center(key: const ValueKey('loading'), child: LuarMotion(size: 36, label: uiCopy('Opening this section')))
                        : items.isEmpty
                            ? Center(key: const ValueKey('empty'), child: Text(uiCopy('Nothing in this section yet.')))
                            : ListView.builder(
                                key: ValueKey(kind),
                                itemCount: items.length,
                                itemBuilder: (context, index) {
                                  final item = items[index];
                                  final partMap = Map<String, dynamic>.from(item['part'] as Map? ?? {});
                                  final part = ChatPart(
                                    id: '${partMap['id'] ?? ''}',
                                    kind: '${partMap['kind'] ?? ''}',
                                    name: '${partMap['name'] ?? ''}',
                                    secs: (partMap['secs'] as num?)?.toInt() ?? 0,
                                  );
                                  final name = part.name.isEmpty ? uiCopy(part.kind) : part.name;
                                  return Arrive(
                                    key: ValueKey(part.id),
                                    child: ListTile(
                                    leading: SizedBox(width: 48, height: 48, child: _BrowseThumb(part: part, media: _media)),
                                    title: Text(name, maxLines: 1, overflow: TextOverflow.ellipsis),
                                    subtitle: Text(whenLabel((item['at'] as num?)?.toInt() ?? 0)),
                                    trailing: Pressable(
                                      onTap: () => _jump('${item['message']}'),
                                      child: const Padding(padding: EdgeInsets.all(8), child: Icon(Icons.north_east, color: lime)),
                                    ),
                                  ),
                                  );
                                },
                              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _BrowseThumb extends StatelessWidget {
  const _BrowseThumb({required this.part, required this.media});
  final ChatPart part;
  final Future<File?> Function(ChatPart part) media;

  @override
  Widget build(BuildContext context) {
    if (part.kind != 'photo' && part.kind != 'circle' && part.kind != 'video') {
      final icon = switch (part.kind) {
        'voice' => Icons.mic_none,
        'audio' => Icons.audiotrack,
        _ => Icons.insert_drive_file_outlined,
      };
      return Icon(icon, color: lime);
    }
    return FutureBuilder<File?>(
      future: media(part),
      builder: (context, snapshot) {
        final file = snapshot.data;
        if (file == null) return const Center(child: LuarMotion(size: 16));
        if (part.kind == 'photo') {
          return ClipRRect(borderRadius: BorderRadius.circular(8), child: Image.file(file, fit: BoxFit.cover));
        }
        return FutureBuilder<List<int>?>(
          future: VideoCompressor.getThumbnail(file.path, maxSide: 128).then((bytes) => bytes),
          builder: (context, thumb) {
            final bytes = thumb.data;
            if (bytes == null) return const ColoredBox(color: ink);
            final image = Image.memory(Uint8List.fromList(bytes), fit: BoxFit.cover);
            return part.kind == 'circle' ? ClipOval(child: image) : ClipRRect(borderRadius: BorderRadius.circular(8), child: image);
          },
        );
      },
    );
  }
}
