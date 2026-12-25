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
import 'near.dart';
import 'settings.dart';

class HomePage extends StatefulWidget {
  const HomePage({super.key, required this.session});
  final Session session;

  @override
  State<HomePage> createState() => _HomePageState();
}

class _HomePageState extends State<HomePage> with WidgetsBindingObserver {
  final _nick = TextEditingController();
  final _search = TextEditingController();
  List<Map<String, dynamic>> chats = [];
  List<Map<String, dynamic>> found = [];
  String query = '';
  bool listed = false;
  final leaving = <String>{};
  ReleaseUpdate? update;
  double progress = 0;
  bool installing = false;
  String error = '';
  bool online = false;
  DateTime? _mailboxSeen;
  bool searching = false;
  final _searchFocus = FocusNode();
  Timer? _link;
  Timer? _chats;
  Timer? _nickTimer;
  Timer? _updateTimer;
  bool _probing = false;
  bool _wasVisible = true;
  bool _routeVisible = true;
  bool _loadingNick = true;
  late final Future<void> _nickReady;
  int ceiling = meetingCap;

  @override
  void initState() {
    super.initState();
    _nick.addListener(_queueNick);
    _reload();
    _nickReady = _loadNick();
    _room();
    _updates();
    _updateTimer = Timer.periodic(const Duration(seconds: 90), (_) => _updates());
    WidgetsBinding.instance.addObserver(this);
    _probe();
    _link = Timer.periodic(const Duration(seconds: 2), (_) => _probe());
    _chats = Timer.periodic(const Duration(seconds: 8), (_) => _reload());
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _link?.cancel();
    _chats?.cancel();
    _nickTimer?.cancel();
    _updateTimer?.cancel();
    _nick.dispose();
    _search.dispose();
    _searchFocus.dispose();
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      unawaited(_updates());
      unawaited(_reload());
    }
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
    setState(() => ceiling = meetingCeiling(bytes));
  }

  bool get _homeVisible => _routeVisible;

  Future<void> _probe() async {
    if (_probing || !_homeVisible) return;
    _probing = true;
    try {
      final up = await workerUp(widget.session);
      final now = DateTime.now();
      if (up) _mailboxSeen = now;
      if (mounted) setState(() => online = linkLooksUp(up: up, seen: _mailboxSeen, now: now));
    } finally {
      _probing = false;
    }
  }

  Future<void>? _reloadTask;

  Future<void> _reload() {
    final running = _reloadTask;
    if (running != null) return running;
    final task = _reloadNow();
    _reloadTask = task;
    return task.whenComplete(() {
      if (identical(_reloadTask, task)) _reloadTask = null;
    });
  }

  Future<void> _reloadNow() async {
    if (!_homeVisible) return;
    await widget.session.command({'op': 'sync', 'wait_ms': 1500});
    final reply = await widget.session.command({'op': 'list'});
    final raw = reply['chats'];
    if (!mounted) return;
    if (reply['ok'] != true || raw is! List) {
      final message = '${reply['error'] ?? ''}';
      setState(() {
        error = message == 'Luar is still opening.' || message == 'luar is still opening.' || message.isEmpty ? '' : uiCopy(message);
      });
      if (!listed) {
        Future<void>.delayed(const Duration(milliseconds: 400), () {
          if (mounted && _homeVisible) unawaited(_reload());
        });
      }
      return;
    }
    setState(() {
      listed = true;
      chats = raw.whereType<Map>().map((item) => Map<String, dynamic>.from(item)).where((item) => item['closing'] != true).toList();
      chats.sort((a, b) => ((b['at'] as num?)?.toInt() ?? 0).compareTo((a['at'] as num?)?.toInt() ?? 0));
      error = '';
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
    setState(() => leaving.add(conv));
    final pending = widget.session.command({'op': 'delete', 'conv': conv});
    await Future<void>.delayed(const Duration(milliseconds: 180));
    final reply = await pending;
    if (!mounted) return;
    if (reply['ok'] != true) {
      setState(() {
        leaving.remove(conv);
        error = uiCopy('${reply['error'] ?? 'This chat could not be deleted.'}');
      });
      return;
    }
    await _reload();
    if (mounted) setState(() => leaving.remove(conv));
  }

  List<Map<String, dynamic>> get _visibleChats {
    final needle = query.trim().toLowerCase();
    if (needle.isEmpty) return chats;
    return chats.where((chat) => '${chat['name'] ?? ''}'.toLowerCase().contains(needle) || '${chat['peer'] ?? ''}'.toLowerCase().contains(needle)).toList();
  }

  Future<void> _onSearch(String value) async {
    setState(() => query = value);
    final needle = value.trim();
    if (needle.length < 2) {
      setState(() => found = []);
      return;
    }
    final reply = await widget.session.command({'op': 'find', 'query': needle});
    if (!mounted || _search.text.trim() != needle) return;
    final raw = reply['hits'];
    setState(() {
      found = raw is List ? raw.whereType<Map>().map((item) => Map<String, dynamic>.from(item)).toList() : [];
    });
  }

  Future<void> _meet() async {
    if (ceiling < meetingPair) {
      setState(() => error = uiCopy('Free some space. luar needs at least 256 kb plus a little left over.'));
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
    await Navigator.push(context, MaterialPageRoute(builder: (_) => NearPage(session: widget.session)));
    await _reload();
  }

  @override
  Widget build(BuildContext context) {
    final visible = ModalRoute.of(context)?.isCurrent ?? true;
    _routeVisible = visible;
    if (visible && !_wasVisible) {
      _wasVisible = true;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted || !_homeVisible) return;
        unawaited(_probe());
        unawaited(_reload());
      });
    } else if (!visible) {
      _wasVisible = false;
    }
    final room = ceiling >= meetingPair;
    return Scaffold(
      appBar: AppBar(
        titleSpacing: 8,
        title: Row(
          children: [
            Flexible(child: NickTitle(controller: _nick, online: online, onSubmitted: () => unawaited(_saveNick()))),
            AnimatedSize(
              duration: luarMove,
              curve: Curves.easeOutCubic,
              alignment: Alignment.centerLeft,
              child: searching
                  ? Padding(
                      padding: const EdgeInsets.only(left: 8),
                      child: SizedBox(
                        width: 148,
                        child: TextField(
                          controller: _search,
                          focusNode: _searchFocus,
                          decoration: const InputDecoration(
                            hintText: '',
                            border: InputBorder.none,
                            enabledBorder: InputBorder.none,
                            focusedBorder: InputBorder.none,
                            filled: false,
                            isDense: true,
                            contentPadding: EdgeInsets.symmetric(vertical: 8),
                          ),
                          onChanged: _onSearch,
                        ),
                      ),
                    )
                  : const SizedBox.shrink(),
            ),
          ],
        ),
        actions: [
          AnimatedSwitcher(
            duration: const Duration(milliseconds: 140),
            child: searching && _search.text.trim().isNotEmpty
                ? const SizedBox(width: 0, height: 0)
                : IconButton(
                    key: const ValueKey('search'),
                    tooltip: uiCopy('Search'),
                    onPressed: () {
                      if (searching && _search.text.trim().isEmpty) {
                        setState(() => searching = false);
                        return;
                      }
                      setState(() => searching = true);
                      WidgetsBinding.instance.addPostFrameCallback((_) {
                        if (mounted) _searchFocus.requestFocus();
                      });
                    },
                    icon: const Icon(Icons.search),
                  ),
          ),
          IconButton(onPressed: () => Navigator.push(context, MaterialPageRoute(builder: (_) => HowPage())), icon: const Icon(Icons.menu_book_outlined)),
          IconButton(onPressed: () => Navigator.push(context, MaterialPageRoute(builder: (_) => SettingsPage(session: widget.session))), icon: const Icon(Icons.tune)),
        ],
      ),
      body: Stack(
        children: [
          Column(
            children: [
          Reveal(
            show: update != null,
            child: Container(
              width: double.infinity,
              padding: const EdgeInsets.all(12),
              decoration: const BoxDecoration(border: Border(bottom: BorderSide(color: lime, width: 2))),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(uiCopy('luar ${update?.version ?? ''} is ready.')),
                  const SizedBox(height: 8),
                  Swap(
                    child: installing
                        ? DownloadFill(key: const ValueKey('download'), label: uiCopy('Downloading ${(progress * 100).round()}%'), progress: progress)
                        : FilledButton(key: const ValueKey('install'), onPressed: _install, child: Text(uiCopy('Install update'))),
                  ),
                ],
              ),
            ),
          ),
          Reveal(show: error.isNotEmpty, child: Padding(padding: const EdgeInsets.all(12), child: Text(error))),
          Expanded(
            child: RefreshIndicator(
              color: lime,
              backgroundColor: ink,
              onRefresh: _reload,
              child: Swap(
                duration: luarMove,
                child: !listed
                ? ListView(
                    key: const ValueKey('opening'),
                    physics: const AlwaysScrollableScrollPhysics(),
                    children: [SizedBox(height: 160, child: Center(child: LuarMotion(size: 88, label: uiCopy('Opening your chats'))))],
                  )
                : query.trim().isNotEmpty && _visibleChats.isEmpty && found.isEmpty
                ? ListView(
                    key: const ValueKey('empty-search'),
                    physics: const AlwaysScrollableScrollPhysics(),
                    padding: const EdgeInsets.fromLTRB(24, 24, 24, 88),
                    children: [Text(uiCopy('Nothing found.'))],
                  )
                : chats.isEmpty
                ? ListView(
                    key: const ValueKey('empty'),
                    physics: const AlwaysScrollableScrollPhysics(),
                    padding: const EdgeInsets.fromLTRB(24, 24, 24, 88),
                    children: [
                      Text(uiCopy('No chats yet. Tap bluetooth, pick the other phone, and you both choose how much luarzinho to keep.')),
                    ],
                  )
                : ListView.builder(
                    key: const ValueKey('chats'),
                    physics: const AlwaysScrollableScrollPhysics(),
                    padding: const EdgeInsets.only(bottom: 88),
                    itemCount: _visibleChats.length + found.length,
                    itemBuilder: (context, index) {
                      if (index >= _visibleChats.length) {
                        final hit = found[index - _visibleChats.length];
                        return Arrive(
                          key: ValueKey('hit-${hit['id']}'),
                          child: ListTile(
                          title: Text('${hit['text'] ?? ''}', maxLines: 2, overflow: TextOverflow.ellipsis),
                          subtitle: Text('${hit['name'] ?? ''} · ${whenLabel((hit['at'] as num?)?.toInt() ?? 0)}'),
                          onTap: () async {
                            await Navigator.push(context, MaterialPageRoute(builder: (_) => ChatPage(session: widget.session, conv: '${hit['conv']}', name: '${hit['name'] ?? ''}', jump: '${hit['id'] ?? ''}')));
                            await _reload();
                          },
                        ),
                        );
                      }
                      final chat = _visibleChats[index];
                      final name = '${chat['name']}';
                      final gone = chat['peer_gone'] == true;
                      final preview = gone ? uiCopy('The other phone deleted this chat.') : '${chat['preview']}';
                      final status = gone ? '' : '${chat['preview_status'] ?? ''}';
                      final spent = noteUnits((chat['preview_cost'] as num?)?.toInt() ?? 0, unitOf(chat));
                      final costLabel = !gone && (status == 'sending' || status == 'mailbox' || status == 'draft' || status == 'error' || status == 'pending') && spent > 0 ? notesLabel(spent) : '';
                      return Arrive(
                        key: ValueKey('${chat['conv']}'),
                        child: Vanish(
                        hide: leaving.contains('${chat['conv']}'),
                        child: Container(
                        decoration: const BoxDecoration(border: Border(bottom: BorderSide(color: lime, width: 2))),
                        child: Row(
                          children: [
                            Expanded(
                              child: InkWell(
                                onTap: () async {
                                  if (gone) {
                                    setState(() => leaving.add('${chat['conv']}'));
                                    await widget.session.command({'op': 'delete', 'conv': '${chat['conv']}'});
                                    await _reload();
                                    if (mounted) setState(() => leaving.remove('${chat['conv']}'));
                                    return;
                                  }
                                  await Navigator.push(context, MaterialPageRoute(builder: (_) => ChatPage(session: widget.session, conv: '${chat['conv']}', name: name)));
                                  await _reload();
                                },
                                child: Padding(
                                  padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
                                  child: Column(
                                    crossAxisAlignment: CrossAxisAlignment.start,
                                    children: [
                                      Row(
                                        children: [
                                          Flexible(
                                            child: Text(
                                              name.isEmpty ? uiCopy('Unnamed') : name,
                                              maxLines: 1,
                                              overflow: TextOverflow.ellipsis,
                                              style: const TextStyle(fontSize: 18, fontWeight: FontWeight.w600),
                                            ),
                                          ),
                                          const SizedBox(width: 8),
                                          OnlineDot(online: chat['peer_online'] == true),
                                        ],
                                      ),
                                      const SizedBox(height: 4),
                                      _ChatPreview(status: status, preview: preview, costLabel: costLabel),
                                      const SizedBox(height: 4),
                                      BalanceBar(balance: chat, dense: true),
                                    ],
                                  ),
                                ),
                              ),
                            ),
                            IconButton(
                              tooltip: uiCopy('Delete chat'),
                              onPressed: () => _forget('${chat['conv']}', name),
                              icon: const Icon(Icons.delete_outline),
                            ),
                          ],
                        ),
                        ),
                        ),
                      );
                    },
                  ),
              ),
            ),
          ),
            ],
          ),
          Positioned(
            left: 16,
            right: 88,
            bottom: 20 + MediaQuery.paddingOf(context).bottom,
            child: Reveal(
              show: !room,
              child: Text(uiCopy('Free some space. luar needs at least 256 kb plus a little left over.')),
            ),
          ),
          Positioned(
            right: 16,
            bottom: 16 + MediaQuery.paddingOf(context).bottom,
            child: SizedBox(
              width: 56,
              height: 52,
              child: MeetIcon(icon: Icons.bluetooth, tooltip: uiCopy('Meet nearby'), onPressed: room ? _meet : null),
            ),
          ),
        ],
      ),
    );
  }
}

class _ChatPreview extends StatelessWidget {
  const _ChatPreview({required this.status, required this.preview, required this.costLabel});
  final String status;
  final String preview;
  final String costLabel;

  @override
  Widget build(BuildContext context) {
    final body = preview.isEmpty ? uiCopy('No notes yet') : preview;
    final waiting = status == 'sending' || status == 'mailbox' || status == 'pending' || status == 'draft' || status == 'error';
    final word = switch (status) {
      'sent' => 'sent',
      'read' => 'seen',
      'held' => 'on this phone',
      _ => '',
    };
    return Swap(
      child: waiting
          ? Row(
              key: ValueKey(status),
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                switch (status) {
                  'error' => Text(uiCopy('not delivered'), style: const TextStyle(fontSize: 14)),
                  'mailbox' => Text(uiCopy('at the mailbox'), style: const TextStyle(fontSize: 14)),
                  _ => const LuarMotion(size: 16),
                },
                if (costLabel.isNotEmpty) ...[
                  const SizedBox(width: 8),
                  Text(costLabel, style: const TextStyle(fontSize: 14)),
                ],
                const SizedBox(width: 12),
                Flexible(child: Text(body, maxLines: 1, overflow: TextOverflow.ellipsis)),
              ],
            )
          : Text(word.isEmpty ? body : '$word · $body', key: ValueKey('$status-$body'), maxLines: 1, overflow: TextOverflow.ellipsis),
    );
  }
}
