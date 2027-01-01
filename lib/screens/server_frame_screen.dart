import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../models/server.dart';
import '../providers/server_provider.dart';
import '../services/server_client.dart';
import '../widgets/dialogs.dart';
import '../widgets/page_scaffold.dart';
import '../widgets/settings_group.dart';
import 'picture_style_screen.dart';

/// A frame as the server knows it: how it reaches it, and whether it still
/// should.
class ServerFrameScreen extends StatefulWidget {
  const ServerFrameScreen({super.key, required this.frame});

  final ServerFrame frame;

  @override
  State<ServerFrameScreen> createState() => _ServerFrameScreenState();
}

class _ServerFrameScreenState extends State<ServerFrameScreen> {
  late final ServerProvider _server = context.read<ServerProvider>();
  late final Uri? _address = _server.address;
  late ServerFrame _frame = widget.frame;
  bool _busy = false;

  /// Runs [change], reads the frame again and says how it went.
  Future<void> _change(Future<String> Function(ServerClient) change) async {
    setState(() => _busy = true);
    String said;
    try {
      said = await _server.use(at: _address, change);
      final frames = await _server.use(at: _address, (c) => c.frames());
      _frame = frames.where((f) => f.id == _frame.id).firstOrNull ?? _frame;
    } catch (e) {
      said = reasonOf(e);
    }
    if (!mounted) return;
    setState(() => _busy = false);
    if (said.isNotEmpty) say(context, said);
  }

  Future<void> _move() async {
    final host = await askText(
      context,
      title: 'Host / IP',
      label: 'Name or IP address',
      initial: _frame.host,
      plain: true,
    );
    if (host == null || host == _frame.host || !mounted) return;
    final sure =
        !_frame.hasPassword ||
        await confirm(
          context,
          title: 'Use another address?',
          text:
              'Your server forgets the password it has for this frame, so that '
              'nothing else gets it.',
          yes: 'Use it',
        );
    if (!sure || !mounted) return;
    await _change((c) async {
      await c.updateFrame(_frame, {'host': host});
      return 'Your server looks for it at $host now';
    });
  }

  Future<void> _password() async {
    final password = await askText(
      context,
      title: 'Frame password',
      label: 'Password',
      obscure: true,
    );
    if (password == null || !mounted) return;
    await _change((c) async {
      final warning = await c.setFramePassword(_frame, password);
      return warning.isEmpty ? 'The frame takes this password' : warning;
    });
  }

  Future<void> _forget() => _change((c) async {
    final warning = await c.setFramePassword(_frame, '');
    return warning.isEmpty ? 'Your server has forgotten it' : warning;
  });

  Future<void> _read() => _change((c) async {
    await c.readFrame(_frame);
    return 'Your server has the latest settings of this frame';
  });

  Future<void> _remove() async {
    final sure = await confirm(
      context,
      title: 'Remove ${_nameOf(_frame)} from the server?',
      text:
          'The server forgets the frame and what it should show. The frame '
          'and the app keep their settings.',
      yes: 'Remove',
    );
    if (!sure || !mounted) return;
    setState(() => _busy = true);
    try {
      await _server.use(at: _address, (c) => c.deleteFrame(_frame));
      if (mounted) Navigator.pop(context);
    } catch (e) {
      if (!mounted) return;
      setState(() => _busy = false);
      say(context, reasonOf(e));
    }
  }

  @override
  Widget build(BuildContext context) {
    final frame = _frame, error = Theme.of(context).colorScheme.error;
    return PageScaffold(
      appBar: AppBar(title: Text(_nameOf(frame))),
      body: ListView(
        padding: const EdgeInsets.only(top: 8),
        children: [
          if (frame.hasStyle)
            SettingsGroup(
              title: 'Pictures',
              children: [
                ListTile(
                  title: const Text('Picture style'),
                  subtitle: Text(
                    frame.hasPages
                        ? 'Date, weather and events'
                        : 'Collage, date, weather and events',
                  ),
                  trailing: const Icon(Icons.chevron_right),
                  onTap: () => Navigator.push(
                    context,
                    MaterialPageRoute<void>(
                      builder: (_) => PictureStyleScreen(frame: frame),
                    ),
                  ),
                ),
              ],
            ),
          SettingsGroup(
            title: 'How the server reaches it',
            children: [
              ListTile(
                title: const Text('Host / IP'),
                subtitle: Text(frame.host),
                trailing: const Icon(Icons.chevron_right),
                onTap: _busy ? null : _move,
              ),
              ListTile(
                title: const Text('Frame password'),
                subtitle: Text(
                  frame.refused
                      ? 'The frame refused what the server has'
                      : frame.hasPassword
                      ? 'The server has one'
                      : 'None, for a frame without a password',
                  style: frame.refused ? TextStyle(color: error) : null,
                ),
                trailing: const Icon(Icons.chevron_right),
                onTap: _busy ? null : _password,
              ),
              if (frame.hasPassword)
                ListTile(
                  title: const Text('Forget the password'),
                  subtitle: const Text('For a frame that has none any more'),
                  onTap: _busy ? null : _forget,
                ),
              ListTile(
                title: const Text('Read its settings'),
                subtitle: const Text('The frame has to be awake'),
                onTap: _busy ? null : _read,
              ),
            ],
          ),
          SettingsGroup(
            title: 'About',
            children: [
              if (frame.board.isNotEmpty)
                ListTile(
                  title: const Text('Model'),
                  subtitle: Text(frame.board),
                ),
              if (frame.firmware.isNotEmpty)
                ListTile(
                  title: const Text('Firmware'),
                  subtitle: Text(frame.firmware),
                ),
              if (frame.battery case final battery?)
                ListTile(
                  title: const Text('Battery'),
                  subtitle: Text('${battery.level}% when last reported'),
                ),
              ListTile(
                title: Text(
                  'Remove from the server',
                  style: TextStyle(color: error),
                ),
                onTap: _busy ? null : _remove,
              ),
            ],
          ),
        ],
      ),
    );
  }
}

String _nameOf(ServerFrame frame) =>
    frame.name.isEmpty ? frame.host : frame.name;
