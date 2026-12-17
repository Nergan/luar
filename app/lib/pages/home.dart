import 'dart:async';

import 'package:flutter/material.dart';

import '../format.dart';
import '../online_dot.dart';
import '../service.dart';
import '../session.dart';
import '../theme.dart';
import '../update.dart';
import 'chat.dart';
import 'how.dart';
import 'meet.dart';
import 'settings.dart';

class HomePage extends StatefulWidget {
  const HomePage({super.key, required this.session});
  final Session session;

  @override
  State<HomePage> createState() => _HomePageState();
}

class _HomePageState extends State<HomePage> {
  List<Map<String, dynamic>> chats = [];
  ReleaseUpdate? update;
  double progress = 0;
  bool installing = false;
  String error = '';
  bool online = false;
  Timer? _link;
  bool _probing = false;

  @override
  void initState() {
    super.initState();
    _reload();
    _updates();
    _probe();
    _link = Timer.periodic(const Duration(seconds: 2), (_) => _probe());
  }

  @override
  void dispose() {
    _link?.cancel();
    super.dispose();
  }

  Future<void> _probe() async {
    if (_probing) return;
    _probing = true;
    try {
      final up = await workerUp(widget.session);
      if (mounted) setState(() => online = up);
    } finally {
      _probing = false;
    }
  }

  Future<void> _reload() async {
    await widget.session.command({'op': 'sync'});
    final reply = await widget.session.command({'op': 'list'});
    final raw = reply['chats'];
    if (!mounted) return;
    setState(() {
      chats = raw is List ? raw.whereType<Map>().map((item) => Map<String, dynamic>.from(item)).toList() : [];
      error = reply['ok'] == false ? '${reply['error']}' : '';
    });
  }

  Future<void> _updates() async {
    try {
      final found = await lookForUpdate();
      if (mounted) setState(() => update = found);
    } catch (_) {}
  }

  Future<void> _install() async {
    final found = update;
    if (found == null) return;
    setState(() => installing = true);
    try {
      await downloadAndInstall(found, (value) {
        if (mounted) setState(() => progress = value);
      });
    } catch (problem) {
      if (mounted) setState(() => error = '$problem');
    } finally {
      if (mounted) setState(() => installing = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Text('Luar'),
            const SizedBox(width: 8),
            OnlineDot(online: online),
          ],
        ),
        actions: [
          IconButton(onPressed: () => Navigator.push(context, MaterialPageRoute(builder: (_) => HowPage())), icon: const Icon(Icons.menu_book_outlined)),
          IconButton(onPressed: () => Navigator.push(context, MaterialPageRoute(builder: (_) => SettingsPage(session: widget.session))), icon: const Icon(Icons.tune)),
        ],
      ),
      body: Column(
        children: [
          if (update != null)
            Container(
              width: double.infinity,
              padding: const EdgeInsets.all(12),
              decoration: const BoxDecoration(border: Border(bottom: BorderSide(color: lime, width: 2))),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text('Luar ${update!.version} is ready.'),
                  const SizedBox(height: 8),
                  FilledButton(onPressed: installing ? null : _install, child: Text(installing ? 'Downloading ${(progress * 100).round()}%' : 'Install update')),
                ],
              ),
            ),
          if (error.isNotEmpty) Padding(padding: const EdgeInsets.all(12), child: Text(error)),
          Expanded(
            child: chats.isEmpty
                ? const Padding(
                    padding: EdgeInsets.all(24),
                    child: Text('No Luarzinho yet. Meet someone in person, point the cameras at each other, and both phones will keep the same pad.'),
                  )
                : ListView.builder(
                    itemCount: chats.length,
                    itemBuilder: (context, index) {
                      final chat = chats[index];
                      final name = '${chat['name']}';
                      final preview = '${chat['preview']}';
                      final left = (chat['left'] as num?)?.toInt() ?? 0;
                      return InkWell(
                        onTap: () async {
                          await Navigator.push(context, MaterialPageRoute(builder: (_) => ChatPage(session: widget.session, conv: '${chat['conv']}', name: name)));
                          await _reload();
                        },
                        child: Container(
                          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
                          decoration: const BoxDecoration(border: Border(bottom: BorderSide(color: lime, width: 2))),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(name.isEmpty ? 'Unnamed' : name, style: const TextStyle(fontSize: 18, fontWeight: FontWeight.w600)),
                              const SizedBox(height: 4),
                              Text(preview.isEmpty ? 'No notes yet' : preview),
                              const SizedBox(height: 4),
                              Text(bytesLabel(left), style: const TextStyle(fontSize: 12)),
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
              onPressed: () async {
                await Navigator.push(context, MaterialPageRoute(builder: (_) => MeetPage(session: widget.session)));
                await _reload();
              },
              child: const Text('Meet'),
            ),
          ),
        ],
      ),
    );
  }
}
