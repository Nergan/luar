import 'package:flutter/material.dart';
import 'package:package_info_plus/package_info_plus.dart';

import '../format.dart';
import '../service.dart';
import '../session.dart';
import '../theme.dart';
import '../widgets.dart';

class SettingsPage extends StatefulWidget {
  const SettingsPage({super.key, required this.session});
  final Session session;

  @override
  State<SettingsPage> createState() => _SettingsPageState();
}

class _SettingsPageState extends State<SettingsPage> with WidgetsBindingObserver {
  String version = '';
  String health = '';
  bool checking = true;
  bool asking = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    PackageInfo.fromPlatform().then((info) {
      if (mounted) setState(() => version = info.version);
    });
    _loadMailbox();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) _loadMailbox();
  }

  Future<void> _loadMailbox() async {
    final paused = await mailboxPaused();
    if (mounted) setState(() => checking = !paused);
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: Text(uiCopy('Settings'))),
      body: ListView(
        padding: const EdgeInsets.all(20),
        children: [
          Swap(child: Text(uiCopy(version.isEmpty ? 'luar' : 'luar $version'), key: ValueKey(version))),
          const SizedBox(height: 16),
          SwitchListTile(
            contentPadding: EdgeInsets.zero,
            title: Text(uiCopy('Check the mailbox in the background')),
            subtitle: Text(uiCopy('Turning this off removes the luar is active notification.')),
            value: checking,
            onChanged: (value) async {
              setState(() => checking = value);
              await setMailboxPaused(!value);
              if (value) await shareMailboxKey(widget.session.key);
              await _loadMailbox();
            },
          ),
          const SizedBox(height: 12),
          OutlinedButton(
            onPressed: asking
                ? null
                : () async {
                    setState(() => asking = true);
                    final up = await askMailbox(widget.session);
                    if (mounted) {
                      setState(() {
                        asking = false;
                        health = up ? uiCopy('The mailbox answered.') : uiCopy('The mailbox did not answer.');
                      });
                    }
                  },
            child: Text(uiCopy('Check mailbox')),
          ),
          Reveal(
            show: asking || health.isNotEmpty,
            child: Padding(
              padding: const EdgeInsets.only(top: 12),
              child: Swap(
                child: asking
                    ? Center(key: const ValueKey('asking'), child: LuarMotion(size: 32, label: uiCopy('Checking the mailbox')))
                    : Text(health, key: const ValueKey('health')),
              ),
            ),
          ),
          const SizedBox(height: 24),
          const Divider(color: lime, thickness: 2),
          const SizedBox(height: 12),
          Text(uiCopy('Voice messages and circles use the microphone. The pad is mixed from the camera, the motion sensor, and the phone’s random generator.')),
        ],
      ),
    );
  }
}
