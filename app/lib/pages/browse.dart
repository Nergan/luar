import 'package:flutter/material.dart';

import '../format.dart';
import '../press.dart';
import '../session.dart';
import '../theme.dart';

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
  List<Map<String, dynamic>> items = [];
  List<Map<String, dynamic>> hits = [];

  static const tabs = [
    ('all', 'All'),
    ('photo', 'Pictures'),
    ('video', 'Videos'),
    ('voice', 'Voice'),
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

  Future<void> _search() async {
    final text = _query.text.trim();
    if (text.isEmpty) {
      setState(() => hits = []);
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
        error = reply['ok'] == true ? '' : uiCopy('${reply['error']}');
        hits = raw is List ? raw.whereType<Map>().map((item) => Map<String, dynamic>.from(item)).toList() : [];
      });
      return;
    }
    if (RegExp(r'^\d').hasMatch(text) && text.contains('.')) {
      setState(() {
        error = uiCopy('Write the date as 24.12.26 or 24.12.26 18:42.');
        hits = [];
      });
      return;
    }
    final reply = await widget.session.command({'op': 'search', 'conv': widget.conv, 'query': text, 'kind': 'all', 'limit': 40});
    if (!mounted) return;
    final raw = reply['hits'];
    setState(() {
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
              decoration: InputDecoration(hintText: uiCopy('Search text or 24.12.26 18:42')),
              onSubmitted: (_) => _search(),
              onChanged: (_) {
                if (_query.text.trim().isEmpty) setState(() => hits = []);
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
                      child: Container(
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
          if (error.isNotEmpty) Padding(padding: const EdgeInsets.all(12), child: Text(error)),
          Expanded(
            child: hits.isNotEmpty
                ? ListView.builder(
                    itemCount: hits.length,
                    itemBuilder: (context, index) {
                      final hit = hits[index];
                      final text = '${hit['text'] ?? ''}';
                      return ListTile(
                        title: Text(text.isEmpty ? uiCopy('${hit['kind']}') : text, maxLines: 2, overflow: TextOverflow.ellipsis),
                        subtitle: Text(whenLabel((hit['at'] as num?)?.toInt() ?? 0)),
                        trailing: Pressable(
                          onTap: () => _jump('${hit['id']}'),
                          child: const Padding(padding: EdgeInsets.all(8), child: Icon(Icons.north_east, color: lime)),
                        ),
                      );
                    },
                  )
                : loading
                    ? const Center(child: CircularProgressIndicator(color: lime))
                    : items.isEmpty
                        ? Center(child: Text(uiCopy('Nothing in this section yet.')))
                        : ListView.builder(
                            itemCount: items.length,
                            itemBuilder: (context, index) {
                              final item = items[index];
                              final part = Map<String, dynamic>.from(item['part'] as Map? ?? {});
                              final name = '${part['name'] ?? ''}';
                              final label = name.isEmpty ? uiCopy('${part['kind']}') : name;
                              return ListTile(
                                title: Text(label, maxLines: 1, overflow: TextOverflow.ellipsis),
                                subtitle: Text(whenLabel((item['at'] as num?)?.toInt() ?? 0)),
                                trailing: Pressable(
                                  onTap: () => _jump('${item['message']}'),
                                  child: const Padding(padding: EdgeInsets.all(8), child: Icon(Icons.north_east, color: lime)),
                                ),
                              );
                            },
                          ),
          ),
        ],
      ),
    );
  }
}
