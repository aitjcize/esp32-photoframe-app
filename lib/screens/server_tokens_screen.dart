import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:provider/provider.dart';

import '../models/server.dart';
import '../providers/server_provider.dart';
import '../services/server_client.dart';
import '../widgets/dialogs.dart';
import '../widgets/page_scaffold.dart';
import '../widgets/settings_group.dart';

/// The tokens with which frames fetch their pictures from the server, and
/// agents build pages on it.
class ServerTokensScreen extends StatefulWidget {
  const ServerTokensScreen({super.key});

  @override
  State<ServerTokensScreen> createState() => _ServerTokensScreenState();
}

class _ServerTokensScreenState extends State<ServerTokensScreen> {
  late final ServerProvider _server = context.read<ServerProvider>();
  late final Uri? _address = _server.address;

  List<ServerToken>? _tokens;
  List<ServerFrame> _frames = const [];
  String? _error;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    setState(() => _error = null);
    try {
      final (tokens, frames) = await _server.use(at: _address, (c) async {
        final tokens = c.tokens(), frames = c.frames();
        // Fails as the first does, so that a login that ended is noticed
        await Future.wait<Object?>([tokens, frames]);
        return (await tokens, await frames);
      });
      if (!mounted) return;
      setState(() {
        _tokens = tokens;
        _frames = frames;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _error = reasonOf(e);
        // Not as they were before a change
        _tokens = null;
      });
    }
  }

  /// Does [action] and shows what became of the tokens.
  Future<void> _do(
    String problem,
    Future<void> Function(ServerClient) action,
  ) async {
    try {
      await _server.use(at: _address, action);
    } catch (e) {
      if (mounted) say(context, '$problem: ${reasonOf(e)}');
    }
    if (mounted) await _load();
  }

  String? _nameOf(int frame) =>
      _frames.where((f) => f.id == frame).firstOrNull?.name;

  Future<void> _create() async {
    final wanted = await showDialog<_NewToken>(
      context: context,
      builder: (_) => _NewTokenDialog(frames: _frames),
    );
    if (wanted == null || !mounted) return;
    await _do('Not created', (c) async {
      final token = await c.createToken(
        wanted.name,
        frame: wanted.frame,
        agent: wanted.agent,
      );
      if (mounted) await _show(token);
    });
  }

  Future<void> _show(String token) => showDialog<void>(
    context: context,
    // The only look at it there is
    barrierDismissible: false,
    builder: (context) => AlertDialog(
      title: const Text('Your new token'),
      scrollable: true,
      content: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        spacing: 12,
        children: [
          const Text('Copy it now. It is not shown again.'),
          SelectableText(token),
        ],
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('Close'),
        ),
        FilledButton(
          onPressed: () async {
            await Clipboard.setData(ClipboardData(text: token));
            if (context.mounted) Navigator.pop(context);
            if (mounted) say(this.context, 'Token copied');
          },
          child: const Text('Copy'),
        ),
      ],
    ),
  );

  Future<void> _bind(ServerToken token) async {
    final choice = await showDialog<({int? id})>(
      context: context,
      builder: (context) => SimpleDialog(
        title: Text('Frame of ${token.name}'),
        children: [
          for (final (id, name) in [
            (null, 'None'),
            for (final f in _frames) (f.id, f.name),
          ])
            SimpleDialogOption(
              onPressed: () => Navigator.pop(context, (id: id)),
              child: Row(
                children: [
                  Expanded(child: Text(name)),
                  if (id == token.frame) const Icon(Icons.check),
                ],
              ),
            ),
        ],
      ),
    );
    if (choice == null || choice.id == token.frame || !mounted) return;
    await _do('Not changed', (c) => c.bindToken(token.id, choice.id));
  }

  Future<void> _revoke(ServerToken token) async {
    final frame = token.frame == null ? null : _nameOf(token.frame!);
    final sure = await confirm(
      context,
      title: 'Revoke ${token.name}?',
      text: token.agent != null
          ? 'The AI agent that uses it can no longer use your server.'
          : '${frame ?? 'A frame that uses it'} gets no more pictures until '
                'it has a new token.',
      yes: 'Revoke',
    );
    if (!sure || !mounted) return;
    await _do('Not revoked', (c) => c.revokeToken(token.id));
  }

  Future<void> _revokeAll() async {
    final sure = await confirm(
      context,
      title: 'Revoke all tokens?',
      text:
          'No frame gets pictures and no AI agent can use your server until '
          'it has a new token, and everyone has '
          'to sign in again, you too.',
      yes: 'Revoke all',
    );
    if (!sure || !mounted) return;
    try {
      await _server.use(at: _address, (c) => c.revokeEverything());
    } catch (e) {
      if (mounted) say(context, 'Not revoked: ${reasonOf(e)}');
      return;
    }
    // The server refuses this login now; asking is how the app notices
    await _server.frames().then((_) {}, onError: (Object _) {});
    if (!mounted) return;
    say(context, 'All tokens are revoked. Sign in to the server again.');
    Navigator.pop(context);
  }

  String _about(ServerToken token) {
    final since = token.since;
    return [
      switch (token.frame) {
        _ when token.agent != null => token.agent!.label,
        null => 'No frame chosen',
        final id => _nameOf(id) ?? 'A frame that was removed',
      },
      if (since != null)
        'since ${MaterialLocalizations.of(context).formatMediumDate(since.toLocal())}',
    ].join(', ');
  }

  @override
  Widget build(BuildContext context) {
    final tokens = _tokens;
    return PageScaffold(
      appBar: AppBar(title: const Text('Access tokens')),
      body: _error != null
          ? LoadProblem(_error!, onRetry: _load)
          : tokens == null
          ? const Center(child: CircularProgressIndicator())
          : ListView(
              padding: const EdgeInsets.only(top: 8),
              children: [
                const Padding(
                  padding: EdgeInsets.fromLTRB(20, 0, 20, 20),
                  child: Text(
                    'A frame fetches its pictures with a token. The app gives '
                    'it one when you choose the server as its source, so you '
                    'only need this page to set one up by hand, to let an AI '
                    'agent build pages, or to take one back.',
                  ),
                ),
                SettingsGroup(
                  children: [
                    for (final token in tokens)
                      ListTile(
                        title: Text(token.name),
                        subtitle: Text(_about(token)),
                        onTap: token.agent != null ? null : () => _bind(token),
                        trailing: TextButton(
                          onPressed: () => _revoke(token),
                          child: const Text('Revoke'),
                        ),
                      ),
                    ListTile(
                      leading: const Icon(Icons.add),
                      title: const Text('New token'),
                      onTap: _create,
                    ),
                  ],
                ),
                SettingsGroup(
                  children: [
                    ListTile(
                      title: const Text('Revoke all tokens'),
                      subtitle: const Text(
                        'Also signs out every browser and app',
                      ),
                      onTap: _revokeAll,
                    ),
                  ],
                ),
              ],
            ),
    );
  }
}

typedef _NewToken = ({String name, int? frame, AgentAccess? agent});

class _NewTokenDialog extends StatefulWidget {
  const _NewTokenDialog({required this.frames});

  final List<ServerFrame> frames;

  @override
  State<_NewTokenDialog> createState() => _NewTokenDialogState();
}

class _NewTokenDialogState extends State<_NewTokenDialog> {
  final _name = TextEditingController();
  int? _frame;

  // For an agent: below the number of any frame
  static int _valueOf(AgentAccess agent) => -1 - agent.index;
  AgentAccess? get _agent => switch (_frame) {
    final id? when id < 0 => AgentAccess.values[-1 - id],
    _ => null,
  };

  @override
  void dispose() {
    _name.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
    title: const Text('New token'),
    scrollable: true,
    content: Column(
      mainAxisSize: MainAxisSize.min,
      spacing: 12,
      children: [
        TextField(
          controller: _name,
          autofocus: true,
          textCapitalization: TextCapitalization.sentences,
          decoration: const InputDecoration(labelText: 'Name'),
          onChanged: (_) => setState(() {}),
        ),
        DropdownButtonFormField<int?>(
          initialValue: _frame,
          isExpanded: true,
          decoration: const InputDecoration(labelText: 'Used by'),
          items: [
            const DropdownMenuItem(child: Text('None')),
            for (final f in widget.frames)
              DropdownMenuItem(
                value: f.id,
                child: Text(f.name, overflow: TextOverflow.ellipsis),
              ),
            // An older server would make one for a frame
            if (widget.frames.any((f) => f.hasPages))
              for (final agent in AgentAccess.values)
                DropdownMenuItem(
                  value: _valueOf(agent),
                  child: Text(agent.label, overflow: TextOverflow.ellipsis),
                ),
          ],
          onChanged: (id) => setState(() => _frame = id),
        ),
        if (_agent case final agent?)
          Text(switch (agent) {
            AgentAccess.pages =>
              'Your agent can add, change and preview pages with it, and '
                  'nothing else. Its previews have examples in place of your '
                  'photos, calendars and Home Assistant, and it can\'t delete '
                  'pages.',
            AgentAccess.frames =>
              'Your agent can also choose which page a frame shows, and what '
                  'is on it. For that it sees the names of your albums, '
                  'calendars and Home Assistant entities, but no photos, '
                  'events or values. It can\'t delete pages or change other '
                  'settings.',
            AgentAccess.widgets =>
              'Your agent can make widgets with it, see them with made-up '
                  'data, and add them to your server or replace your own. It '
                  'sees the names of the pages that have your widgets, and '
                  'nothing else of yours.',
          }, style: Theme.of(context).textTheme.bodySmall),
      ],
    ),
    actions: [
      TextButton(
        onPressed: () => Navigator.pop(context),
        child: const Text('Cancel'),
      ),
      FilledButton(
        onPressed: _name.text.trim().isEmpty
            ? null
            : () => Navigator.pop(context, (
                name: _name.text.trim(),
                frame: _agent == null ? _frame : null,
                agent: _agent,
              )),
        child: const Text('Create'),
      ),
    ],
  );
}
