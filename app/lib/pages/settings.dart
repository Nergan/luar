import 'package:flutter/material.dart';
import 'package:package_info_plus/package_info_plus.dart';

import '../session.dart';
import '../theme.dart';

class SettingsPage extends StatefulWidget {
  const SettingsPage({super.key, required this.session});
  final Session session;

  @override
  State<SettingsPage> createState() => _SettingsPageState();
}

class _SettingsPageState extends State<SettingsPage> {
  final _pin = TextEditingController();
  String version = '';
  String health = '';
  bool locked = false;

  @override
  void initState() {
    super.initState();
    PackageInfo.fromPlatform().then((info) {
      if (mounted) setState(() => version = info.version);
    });
    widget.session.hasPin().then((value) {
      if (mounted) setState(() => locked = value);
    });
  }

  @override
  void dispose() {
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
          TextField(controller: _pin, keyboardType: TextInputType.number, decoration: const InputDecoration(labelText: 'PIN, 4 to 8 digits')),
          const SizedBox(height: 12),
          FilledButton(
            onPressed: () async {
              final pin = _pin.text.trim();
              if (pin.length < 4 || pin.length > 8) return;
              await widget.session.setPin(pin);
              _pin.clear();
              if (mounted) setState(() => locked = true);
            },
            child: const Text('Save PIN'),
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
          OutlinedButton(
            onPressed: () {
              final reply = widget.session.command({'op': 'health'});
              setState(() => health = reply['up'] == true ? 'The mailbox answered.' : 'The mailbox did not answer.');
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
