import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:permission_handler/permission_handler.dart';

import 'format.dart';
import 'mailbox_mark.dart';
import 'pages/home.dart';
import 'scratch.dart';
import 'service.dart';
import 'session.dart';
import 'theme.dart';
import 'widgets.dart';

double _inset(double padding, double viewPadding) => padding > viewPadding ? padding : viewPadding;

Future<void> _stopMailbox() async {
  try {
    await stopMailboxService().timeout(const Duration(seconds: 2));
  } catch (_) {}
}

void main() {
  WidgetsFlutterBinding.ensureInitialized();
  SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge);
  SystemChrome.setSystemUIOverlayStyle(const SystemUiOverlayStyle(
    statusBarColor: Color(0x00000000),
    systemNavigationBarColor: Color(0x00000000),
    systemNavigationBarContrastEnforced: false,
  ));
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
      await _stopMailbox();
      await sweepScratch();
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
        await markUiForeground(true);
        await _stopMailbox();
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
    if (state == AppLifecycleState.paused || state == AppLifecycleState.hidden) {
      _resumed = false;
      unawaited(session.background());
    } else if (state == AppLifecycleState.resumed) {
      _resumed = true;
      unawaited(_resume());
    }
  }

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'luar',
      debugShowCheckedModeBanner: false,
      theme: luarTheme(),
      builder: (context, child) {
        final media = MediaQuery.of(context);
        final inset = EdgeInsets.fromLTRB(
          _inset(media.padding.left, media.viewPadding.left),
          _inset(media.padding.top, media.viewPadding.top),
          _inset(media.padding.right, media.viewPadding.right),
          _inset(media.padding.bottom, media.viewPadding.bottom),
        );
        return ColoredBox(
          color: ink,
          child: ScreenPad(
            inset: inset,
            child: Padding(
              padding: inset,
              child: MediaQuery(
                data: media.copyWith(padding: EdgeInsets.zero, viewPadding: EdgeInsets.zero),
                child: child ?? const SizedBox.shrink(),
              ),
            ),
          ),
        );
      },
      home: ListenableBuilder(
        listenable: session,
        builder: (context, _) {
          final Widget page;
          if (session.bootError.isNotEmpty && session.bridge == null) {
            page = Scaffold(key: const ValueKey('boot-error'), body: Center(child: Padding(padding: const EdgeInsets.all(24), child: Text(uiCopy(session.bootError)))));
          } else if (!session.ready) {
            page = Scaffold(key: const ValueKey('boot'), body: Center(child: LuarMotion(size: 96, label: uiCopy('Opening luar'))));
          } else {
            page = HomePage(key: const ValueKey('home'), session: session);
          }
          return Swap(duration: luarMove, child: page);
        },
      ),
    );
  }
}
