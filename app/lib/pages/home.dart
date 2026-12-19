import 'dart:async';
import 'dart:math';

import 'package:flutter/material.dart';

import '../format.dart';
import '../online_dot.dart';
import '../service.dart';
import '../session.dart';
import '../theme.dart';
import '../update.dart';
import '../widgets.dart';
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
  final _nick = TextEditingController();
  List<Map<String, dynamic>> chats = [];
  ReleaseUpdate? update;
  double progress = 0;
  bool installing = false;
  String error = '';
  bool online = false;
  Timer? _link;
  Timer? _nickTimer;
  bool _probing = false;
  bool _loadingNick = true;
  late final Future<void> _nickReady;
  int free = 0;
  int ceiling = meetingCap;
  int chosen = 1024 * 1024;

  @override
  void initState() {
    super.initState();
    _nick.addListener(_queueNick);
    _reload();
    _nickReady = _loadNick();
    _room();
    _updates();
    _probe();
    _link = Timer.periodic(const Duration(seconds: 2), (_) => _probe());
  }

  @override
  void dispose() {
    _link?.cancel();
    _nickTimer?.cancel();
    _nick.dispose();
    super.dispose();
  }

  void _queueNick() {
    if (_loadingNick) return;
    _nickTimer?.cancel();
    _nickTimer = Timer(const Duration(milliseconds: 400), () {
      unawaited(_saveNick());
    });
  }

  Future<bool> _saveNick() async {
    final reply = await widget.session.command({'op': 'set_profile', 'nick': _nick.text});
    if (!mounted) return reply['ok'] == true;
    if (reply['ok'] != true) {
      setState(() => error = '${reply['error']}');
      return false;
    }
    return true;
  }

  Future<void> _loadNick() async {
    final reply = await widget.session.command({'op': 'profile'});
    if (!mounted) return;
    final stored = '${reply['nick'] ?? ''}'.trim();
    final typed = _nick.text.trim();
    final nick = needsGuestName(stored) ? (needsGuestName(typed) ? guestName(Random().nextInt(1 << 31)) : typed) : stored;
    if (_nick.text != nick) {
      _loadingNick = true;
      _nick.text = nick;
      _loadingNick = false;
    }
    if (needsGuestName(stored)) await _saveNick();
  }

  Future<void> _room() async {
    final bytes = await deviceFreeBytes();
    if (!mounted) return;
    final cap = meetingCeiling(bytes);
    setState(() {
      free = bytes;
      ceiling = cap;
      chosen = cap == 0 ? 0 : defaultMeeting(cap);
    });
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
      if (reply['ok'] == false) error = '${reply['error']}';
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

  Future<void> _forget(String conv, String name) async {
    if (!await confirmForgetChat(context, name)) return;
    if (!mounted) return;
    final reply = await widget.session.command({'op': 'delete', 'conv': conv});
    if (!mounted) return;
    if (reply['ok'] != true) {
      setState(() => error = '${reply['error'] ?? 'This chat could not be deleted.'}');
      return;
    }
    await _reload();
  }

  Future<void> _meet(bool show) async {
    if (ceiling < meetingPair) {
      setState(() => error = 'Free some space. Luar needs at least 256 KB plus a little left over.');
      return;
    }
    await _nickReady;
    if (!mounted) return;
    if (_nick.text.trim().isEmpty) {
      _loadingNick = true;
      _nick.text = guestName(Random().nextInt(1 << 31));
      _loadingNick = false;
    }
    if (!await _saveNick()) return;
    if (!mounted) return;
    await Navigator.push(
      context,
      MaterialPageRoute(
        builder: (_) => MeetPage(session: widget.session, size: chosen, show: show, freeBytes: free),
      ),
    );
    await _reload();
  }

  @override
  Widget build(BuildContext context) {
    final room = ceiling >= meetingPair;
    return Scaffold(
      appBar: AppBar(
        title: Row(
          children: [
            Expanded(
              child: TextField(
                controller: _nick,
                style: const TextStyle(color: lime, fontSize: 20, fontWeight: FontWeight.w600),
                cursorColor: lime,
                textInputAction: TextInputAction.done,
                decoration: const InputDecoration(
                  hintText: 'Your name',
                  isDense: true,
                  contentPadding: EdgeInsets.zero,
                  filled: false,
                  border: InputBorder.none,
                  enabledBorder: InputBorder.none,
                  focusedBorder: InputBorder.none,
                ),
                onSubmitted: (_) => _saveNick(),
              ),
            ),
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
                  installing
                      ? DownloadFill(label: 'Downloading ${(progress * 100).round()}%', progress: progress)
                      : FilledButton(onPressed: _install, child: const Text('Install update')),
                ],
              ),
            ),
          if (error.isNotEmpty) Padding(padding: const EdgeInsets.all(12), child: Text(error)),
          Expanded(
            child: chats.isEmpty
                ? const Padding(
                    padding: EdgeInsets.all(24),
                    child: Text('No chats yet. Choose how much Luarzinho to keep, then one phone shows the code and the other scans it.'),
                  )
                : ListView.builder(
                    itemCount: chats.length,
                    itemBuilder: (context, index) {
                      final chat = chats[index];
                      final name = '${chat['name']}';
                      final preview = '${chat['preview']}';
                      final left = (chat['left'] as num?)?.toInt() ?? 0;
                      return Container(
                        decoration: const BoxDecoration(border: Border(bottom: BorderSide(color: lime, width: 2))),
                        child: Row(
                          children: [
                            Expanded(
                              child: InkWell(
                                onTap: () async {
                                  await Navigator.push(context, MaterialPageRoute(builder: (_) => ChatPage(session: widget.session, conv: '${chat['conv']}', name: name)));
                                  await _reload();
                                },
                                child: Padding(
                                  padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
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
                              ),
                            ),
                            IconButton(
                              tooltip: 'Delete chat',
                              onPressed: () => _forget('${chat['conv']}', name),
                              icon: const Icon(Icons.delete_outline),
                            ),
                          ],
                        ),
                      );
                    },
                  ),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 8, 16, 16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                if (room) ...[
                  Text('${bytesLabel(chosen)} · ${meetingTime(meetingSeconds(chosen))} standing close.'),
                  const SizedBox(height: 8),
                  PadSlider(value: chosen, maxBytes: ceiling, onChanged: (value) => setState(() => chosen = value)),
                  const SizedBox(height: 4),
                  Text(
                    free > 0
                        ? 'Both phones must pick the same amount. Luar leaves some free space, and a meeting stops at 25 MB.'
                        : 'Free space could not be read, so the slider stops at 25 MB. Both phones must pick the same amount.',
                    style: const TextStyle(fontSize: 12),
                  ),
                ] else
                  const Text('Free some space. Luar needs at least 256 KB plus a little left over.'),
                const SizedBox(height: 12),
                Row(
                  children: [
                    Expanded(child: MeetIcon(icon: Icons.qr_code_2, tooltip: 'Show a code', onPressed: () => _meet(true))),
                    const SizedBox(width: 12),
                    Expanded(child: MeetIcon(icon: Icons.photo_camera_outlined, tooltip: 'Scan a code', onPressed: () => _meet(false))),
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
