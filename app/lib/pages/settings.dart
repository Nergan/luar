import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:package_info_plus/package_info_plus.dart';

import '../format.dart';
import '../service.dart';
import '../session.dart';
import '../theme.dart';

class SettingsPage extends StatefulWidget {
  const SettingsPage({super.key, required this.session});
  final Session session;

  @override
  State<SettingsPage> createState() => _SettingsPageState();
}

class _SettingsPageState extends State<SettingsPage> with WidgetsBindingObserver {
  final _pin = TextEditingController();
  String version = '';
  String health = '';
  String pinMessage = '';
  bool locked = false;
  bool checking = true;
  bool pinBusy = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    PackageInfo.fromPlatform().then((info) {
      if (mounted) setState(() => version = info.version);
    });
    widget.session.hasPin().then((value) {
      if (mounted) setState(() => locked = value);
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

  Future<void> _savePin() async {
    final problem = pinRejection(_pin.text);
    if (problem != null) {
      setState(() => pinMessage = problem);
      return;
    }
    setState(() {
      pinBusy = true;
      pinMessage = '';
    });
    try {
      await widget.session.setPin(_pin.text.trim());
      _pin.clear();
      if (mounted) {
        setState(() {
          locked = true;
          pinMessage = 'PIN saved. It only locks this phone.';
        });
      }
    } catch (_) {
      if (mounted) setState(() => pinMessage = 'The PIN could not be saved. Try again.');
    } finally {
      if (mounted) setState(() => pinBusy = false);
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _pin.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('Settings')),
      body: ListView(
        padding: const EdgeInsets.all(20),
        children: [
          Text('Luar $version'),
          const SizedBox(height: 16),
          const Text('A PIN only locks this phone. It does not recover chats, and there is no backup phrase.'),
          const SizedBox(height: 12),
          TextField(
            controller: _pin,
            keyboardType: TextInputType.number,
            inputFormatters: [FilteringTextInputFormatter.digitsOnly, LengthLimitingTextInputFormatter(8)],
            decoration: const InputDecoration(labelText: 'PIN, 4 to 8 digits'),
          ),
          if (pinMessage.isNotEmpty) ...[const SizedBox(height: 8), Text(pinMessage)],
          const SizedBox(height: 12),
          FilledButton(
            onPressed: pinBusy ? null : _savePin,
            child: Text(pinBusy ? 'Saving…' : 'Save PIN'),
          ),
          if (locked) ...[
            const SizedBox(height: 8),
            OutlinedButton(
              onPressed: () async {
                await widget.session.clearPin();
                if (mounted) setState(() => locked = false);
              },
              child: const Text('Remove PIN'),
            ),
          ],
          const SizedBox(height: 24),
          SwitchListTile(
            contentPadding: EdgeInsets.zero,
            title: const Text('Check the mailbox in the background'),
            subtitle: const Text('Turning this off removes the Luar is active notification.'),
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
            onPressed: health == 'Checking the mailbox…'
                ? null
                : () async {
                    setState(() => health = 'Checking the mailbox…');
                    final up = await askMailbox(widget.session);
                    if (mounted) setState(() => health = up ? 'The mailbox answered.' : 'The mailbox did not answer.');
                  },
            child: const Text('Check mailbox'),
          ),
          if (health.isNotEmpty) Padding(padding: const EdgeInsets.only(top: 12), child: Text(health)),
          const SizedBox(height: 24),
          const Divider(color: lime, thickness: 2),
          const SizedBox(height: 12),
          const Text('Luar does not use the microphone. The pad is mixed from the camera, the motion sensor, and the phone’s random generator.'),
        ],
      ),
    );
  }
}
