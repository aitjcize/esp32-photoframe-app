import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../models/server.dart';
import '../providers/server_provider.dart';
import '../widgets/dialogs.dart';
import '../widgets/page_scaffold.dart';
import '../widgets/settings_group.dart';

/// The account the app is signed in to the server with: its name, password and
/// where else it is signed in.
class ServerAccountScreen extends StatefulWidget {
  const ServerAccountScreen({super.key});

  @override
  State<ServerAccountScreen> createState() => _ServerAccountScreenState();
}

class _ServerAccountScreenState extends State<ServerAccountScreen> {
  late final ServerProvider _server = context.read<ServerProvider>();
  late final Uri? _address = _server.address;

  List<ServerSession>? _sessions;
  String? _error;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    setState(() => _error = null);
    try {
      final sessions = await _server.use(at: _address, (c) => c.sessions());
      if (!mounted) return;
      setState(
        () => _sessions = [
          ...sessions.where((s) => s.ours),
          ...sessions.where((s) => !s.ours),
        ],
      );
    } catch (e) {
      if (mounted) setState(() => _error = reasonOf(e));
    }
  }

  Future<void> _change({required bool password}) async {
    final changed = await showDialog<bool>(
      context: context,
      builder: (_) => _ChangeDialog(password: password),
    );
    if (changed != true || !mounted) return;
    say(context, password ? 'The password is changed' : 'The name is changed');
    // A new password signs the others out
    await _load();
  }

  Future<void> _end(ServerSession session) async {
    final sure = await confirm(
      context,
      title: 'Sign it out?',
      text: '${describeAgent(session.agent)} has to sign in again.',
      yes: 'Sign out',
    );
    if (!sure || !mounted) return;
    try {
      await _server.use(at: _address, (c) => c.endSession(session.id));
    } catch (e) {
      if (mounted) say(context, 'Not signed out: ${reasonOf(e)}');
    }
    if (mounted) await _load();
  }

  @override
  Widget build(BuildContext context) => PageScaffold(
    appBar: AppBar(title: const Text('Account')),
    body: ListView(
      padding: const EdgeInsets.only(top: 8),
      children: [
        SettingsGroup(
          title: 'Sign-in',
          children: [
            ListTile(
              title: const Text('Username'),
              subtitle: Text(
                context.select<ServerProvider, String>((s) => s.username),
              ),
              trailing: const Icon(Icons.chevron_right),
              onTap: () => _change(password: false),
            ),
            ListTile(
              title: const Text('Change the password'),
              trailing: const Icon(Icons.chevron_right),
              onTap: () => _change(password: true),
            ),
          ],
        ),
        SettingsGroup(
          title: 'Signed in',
          children: [
            if (_error case final error?)
              ListTile(
                title: Text(error),
                trailing: TextButton(
                  onPressed: _load,
                  child: const Text('Try again'),
                ),
              )
            else if (_sessions == null)
              const Padding(
                padding: EdgeInsets.all(24),
                child: Center(child: CircularProgressIndicator()),
              ),
            for (final s in _sessions ?? const <ServerSession>[])
              ListTile(
                title: Text(s.ours ? 'This app' : describeAgent(s.agent)),
                subtitle: Text(
                  [
                    if (s.ip.isNotEmpty) s.ip,
                    if (s.since case final since?)
                      'since ${MaterialLocalizations.of(context).formatMediumDate(since.toLocal())}',
                  ].join(', '),
                ),
                trailing: s.ours
                    ? null
                    : TextButton(
                        onPressed: () => _end(s),
                        child: const Text('Sign out'),
                      ),
              ),
          ],
        ),
      ],
    ),
  );
}

/// The program behind a `User-Agent`, as its owner would call it.
String describeAgent(String agent) {
  if (agent.isEmpty) return 'Something unknown';
  if (agent.startsWith('Dart/')) return 'The app';
  String? known(Map<String, String> names) => names.entries
      .where((e) => agent.contains(e.key))
      .map((e) => e.value)
      .firstOrNull;
  // The later ones also claim to be the earlier ones
  final browser = known(const {
    'Edg': 'Edge',
    'Firefox': 'Firefox',
    'FxiOS': 'Firefox',
    'CriOS': 'Chrome',
    'Chrome': 'Chrome',
    'Safari': 'Safari',
  });
  final system = known(const {
    'iPhone': 'iPhone',
    'iPad': 'iPad',
    'Android': 'Android',
    'Mac OS X': 'Mac',
    'Windows': 'Windows',
    'Linux': 'Linux',
  });
  if (browser == null) return system ?? agent.split(' ').first;
  return system == null ? browser : '$browser on $system';
}

class _ChangeDialog extends StatefulWidget {
  const _ChangeDialog({required this.password});

  /// Whether it changes the password, else the username
  final bool password;

  @override
  State<_ChangeDialog> createState() => _ChangeDialogState();
}

class _ChangeDialogState extends State<_ChangeDialog> {
  final _old = TextEditingController();
  final _next = TextEditingController();
  final _again = TextEditingController();
  bool _busy = false;
  String? _error;

  @override
  void dispose() {
    for (final c in [_old, _next, _again]) {
      c.dispose();
    }
    super.dispose();
  }

  String? get _problem =>
      widget.password && _again.text.isNotEmpty && _again.text != _next.text
      ? 'Not the same'
      : null;

  bool get _ready =>
      _old.text.isNotEmpty &&
      _next.text.trim().isNotEmpty &&
      (!widget.password || _again.text == _next.text);

  Future<void> _save() async {
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      await context.read<ServerProvider>().updateAccount(
        _old.text,
        username: widget.password ? '' : _next.text.trim(),
        next: widget.password ? _next.text : '',
      );
      if (mounted) Navigator.pop(context, true);
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _busy = false;
        _error = reasonOf(e);
      });
    }
  }

  Widget _field(
    TextEditingController text,
    String label, {
    bool secret = true,
    String? error,
  }) => TextField(
    controller: text,
    enabled: !_busy,
    obscureText: secret,
    autocorrect: false,
    decoration: InputDecoration(labelText: label, errorText: error),
    onChanged: (_) => setState(() {}),
  );

  @override
  Widget build(BuildContext context) => AlertDialog(
    title: Text(widget.password ? 'Change the password' : 'Change the name'),
    scrollable: true,
    content: Column(
      mainAxisSize: MainAxisSize.min,
      spacing: 12,
      children: [
        if (widget.password) const Text('Signs out everything but this app.'),
        _field(
          _next,
          widget.password ? 'New password' : 'New username',
          secret: widget.password,
        ),
        if (widget.password)
          _field(_again, 'New password again', error: _problem),
        _field(_old, 'Current password', error: _error),
      ],
    ),
    actions: [
      TextButton(
        onPressed: _busy ? null : () => Navigator.pop(context),
        child: const Text('Cancel'),
      ),
      FilledButton(
        onPressed: _busy || !_ready ? null : _save,
        child: const Text('Save'),
      ),
    ],
  );
}
