import 'dart:async';

import 'package:flutter/material.dart';
import 'package:permission_handler/permission_handler.dart';

import 'pages/home.dart';
import 'service.dart';
import 'session.dart';
import 'theme.dart';

void main() {
  WidgetsFlutterBinding.ensureInitialized();
  runApp(const LuarApp());
}

class LuarApp extends StatefulWidget {
  const LuarApp({super.key});

  @override
  State<LuarApp> createState() => _LuarAppState();
}

class _LuarAppState extends State<LuarApp> with WidgetsBindingObserver {
  final session = Session();
  Timer? _retry;
  bool _resumed = true;
  bool _opening = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    unawaited(_open());
    _retry = Timer.periodic(const Duration(seconds: 2), (_) {
      if (!_resumed || session.bridge != null || session.root.isEmpty || _opening) return;
      unawaited(_resume());
    });
  }

  Future<void> _open() async {
    if (_opening) return;
    _opening = true;
    try {
      await stopMailboxService();
      await session.boot();
      if (!session.ready) return;
      await Permission.notification.request();
      await startMailboxService();
      await shareMailboxKey(session.key);
    } finally {
      _opening = false;
    }
  }

  Future<void> _resume() async {
    if (_opening) return;
    _opening = true;
    try {
      if (session.bridge == null && session.root.isNotEmpty) {
        await stopMailboxService();
      }
      await session.foreground();
      if (session.bridge == null) return;
      await startMailboxService();
      await shareMailboxKey(session.key);
    } finally {
      _opening = false;
    }
  }

  @override
  void dispose() {
    _retry?.cancel();
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.paused) {
      _resumed = false;
      session.background();
    } else if (state == AppLifecycleState.resumed) {
      _resumed = true;
      unawaited(_resume());
    }
  }

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'Luar',
      debugShowCheckedModeBanner: false,
      theme: luarTheme(),
      home: ListenableBuilder(
        listenable: session,
        builder: (context, _) {
          if (session.bootError.isNotEmpty && session.bridge == null) {
            return Scaffold(body: Center(child: Padding(padding: const EdgeInsets.all(24), child: Text(session.bootError))));
          }
          if (!session.ready) {
            return const Scaffold(body: Center(child: Text('Opening Luar')));
          }
          if (!session.unlocked) {
            return PinGate(session: session);
          }
          return HomePage(session: session);
        },
      ),
    );
  }
}

class PinGate extends StatefulWidget {
  const PinGate({super.key, required this.session});
  final Session session;

  @override
  State<PinGate> createState() => _PinGateState();
}

class _PinGateState extends State<PinGate> {
  final _pin = TextEditingController();

  @override
  void dispose() {
    _pin.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      body: Padding(
        padding: const EdgeInsets.all(24),
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text('Unlock Luar', style: TextStyle(fontSize: 28, fontWeight: FontWeight.w600)),
            const SizedBox(height: 8),
            const Text('This PIN only locks the app on this phone. It is not a backup of the chats.'),
            const SizedBox(height: 16),
            TextField(controller: _pin, keyboardType: TextInputType.number, obscureText: true, decoration: const InputDecoration(labelText: 'PIN')),
            if (widget.session.pinError != null) ...[const SizedBox(height: 8), Text(widget.session.pinError!)],
            const SizedBox(height: 16),
            FilledButton(onPressed: () => widget.session.tryPin(_pin.text.trim()), child: const Text('Unlock')),
          ],
        ),
      ),
    );
  }
}
