import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../models/added_widget.dart';
import '../providers/server_provider.dart';
import '../services/pages.dart';
import '../services/server_client.dart';
import '../widgets/dialogs.dart';
import '../widgets/open_in_browser.dart';
import '../widgets/page_scaffold.dart';
import '../widgets/settings_group.dart';

typedef _Added = ({
  List<AddedWidget> widgets,
  List<({String id, String error})> broken,
});

/// The widgets people added to the server: to install one from GitHub, keep it
/// up to date and take it away.
class ServerWidgetsScreen extends StatefulWidget {
  const ServerWidgetsScreen({super.key});

  @override
  State<ServerWidgetsScreen> createState() => _ServerWidgetsScreenState();
}

class _ServerWidgetsScreenState extends State<ServerWidgetsScreen> {
  late final ServerProvider _server = context.read<ServerProvider>();
  late final Uri? _address = _server.address;

  _Added? _added;
  String? _error;

  /// One thing at a time
  bool _busy = false;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    setState(() => _error = null);
    try {
      final added = await _server.use(at: _address, (c) => c.addedWidgets());
      if (mounted) setState(() => _added = added);
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _error = e is ServerException && e.status == 404
            ? 'To add widgets, update your PhotoFrame server.'
            : reasonOf(e);
        _added = null;
      });
    }
  }

  Future<T?> _ask<T>(Future<T> Function(ServerClient) what) async {
    if (_busy) return null;
    setState(() => _busy = true);
    try {
      return await _server.use(at: _address, what);
    } catch (e) {
      // Mistakes in a widget come one on each line
      if (mounted) say(context, reasonOf(e));
      return null;
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _install() async {
    final address = await askText(
      context,
      title: 'Widget on GitHub',
      label: 'Its address',
      yes: 'Look',
      plain: true,
    );
    if (address != null && mounted) await _look(address);
  }

  Future<void> _look(String address, {String commit = ''}) async {
    final seen = await _ask((c) => c.lookAtWidget(address, commit: commit));
    if (seen == null || !mounted) return;
    final installed = await Navigator.push<bool>(
      context,
      MaterialPageRoute(
        builder: (_) => _WidgetScreen(
          server: _address,
          one: seen.widget,
          seen: (address, seen),
        ),
      ),
    );
    if (installed != true || !mounted) return;
    say(context, '${seen.widget.title} is installed');
    await _load();
  }

  Future<void> _update(AddedWidget one) async {
    final found = await _ask((c) async => (commit: await c.widgetUpdate(one)));
    if (found == null || !mounted) return;
    if (found.commit case final commit?) {
      return _look('${one.origin.address}', commit: commit);
    }
    say(context, '${one.widget.name} is up to date');
  }

  Future<void> _remove(String id, String name) async {
    final yes = await confirm(
      context,
      title: 'Remove “$name”?',
      text: 'It is removed from the server, for all frames.',
      yes: 'Remove',
    );
    if (!yes || !mounted) return;
    final done = await _ask((c) async {
      await c.removeWidget(id);
      return true;
    });
    if (done == null || !mounted) return;
    say(context, '$name is removed');
    await _load();
  }

  Widget _tile(AddedWidget one) => ListTile(
    leading: Icon(widgetIcon(one.widget)),
    title: Text(one.title),
    subtitle: Text(
      '${one.origin.label}\n'
      '${one.pages.isEmpty ? 'Not on a page yet' : 'On ${one.pages.join(', ')}'}',
    ),
    isThreeLine: true,
    onTap: () => Navigator.push<void>(
      context,
      MaterialPageRoute(
        builder: (_) => _WidgetScreen(server: _address, one: one),
      ),
    ),
    trailing: PopupMenuButton<VoidCallback>(
      enabled: !_busy,
      tooltip: 'More for ${one.widget.name}',
      onSelected: (action) => action(),
      itemBuilder: (_) => [
        if (one.origin.onGitHub)
          PopupMenuItem(
            value: () => _update(one),
            child: const Text('Look for an update'),
          ),
        PopupMenuItem(
          value: () => _remove(one.widget.id, one.widget.name),
          child: const Text('Remove'),
        ),
      ],
    ),
  );

  Widget _body() {
    final added = _added, scheme = Theme.of(context).colorScheme;
    if (_error case final error? when added == null) {
      return LoadProblem(error, onRetry: _load);
    }
    if (added == null) return const Center(child: CircularProgressIndicator());
    return RefreshIndicator(
      onRefresh: _load,
      child: ListView(
        padding: const EdgeInsets.only(bottom: 96),
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(20, 8, 20, 20),
            child: Text(
              'Besides those that come with the server, pages can show widgets '
              'other people share on GitHub. Such a widget gets only what is '
              'listed with it, and can’t reach the internet.\n\n'
              'To install a zip, or to copy a widget and change it, open the '
              'server’s web page on a computer.',
              style: TextStyle(color: scheme.onSurfaceVariant),
            ),
          ),
          SettingsGroup(
            title: 'On your server',
            children: [
              for (final one in added.widgets) _tile(one),
              for (final one in added.broken)
                ListTile(
                  leading: Icon(Icons.error_outline, color: scheme.error),
                  title: Text(one.id),
                  subtitle: Text(
                    one.error,
                    style: TextStyle(color: scheme.error),
                  ),
                  trailing: IconButton(
                    tooltip: 'Remove ${one.id}',
                    icon: const Icon(Icons.delete_outline),
                    onPressed: _busy ? null : () => _remove(one.id, one.id),
                  ),
                ),
            ],
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) => PageScaffold(
    appBar: AppBar(
      title: const Text('Widgets'),
      bottom: _busy
          ? const PreferredSize(
              preferredSize: Size.fromHeight(4),
              child: LinearProgressIndicator(),
            )
          : null,
    ),
    body: _body(),
    floatingActionButton: _added == null
        ? null
        : FloatingActionButton.extended(
            heroTag: null,
            onPressed: _busy ? null : _install,
            icon: const Icon(Icons.add),
            label: const Text('Add from GitHub'),
          ),
  );
}

/// What a widget is, gets to see and looks like. Pops with true once it is
/// installed.
class _WidgetScreen extends StatefulWidget {
  const _WidgetScreen({required this.server, required this.one, this.seen});

  final Uri? server;
  final AddedWidget one;

  /// For one to install, where it is
  final (String, LookedAtWidget)? seen;

  @override
  State<_WidgetScreen> createState() => _WidgetScreenState();
}

class _WidgetScreenState extends State<_WidgetScreen> {
  List<WidgetPicture>? _pictures;
  String? _error;
  bool _busy = false;

  Future<void> _do(Future<void> Function(ServerClient) what) async {
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      await context.read<ServerProvider>().use(at: widget.server, what);
    } catch (e) {
      if (mounted) setState(() => _error = reasonOf(e));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _draw() => _do((c) async {
    final pictures = await switch (widget.seen) {
      (final address, _) => c.picturesAt(address, widget.one.origin.commit),
      null => c.widgetPictures(widget.one),
    };
    if (mounted) setState(() => _pictures = pictures);
  });

  Future<void> _install() => _do((c) async {
    final (address, seen) = widget.seen!;
    await c.installWidget(
      address,
      widget.one.origin.commit,
      replace: seen.installed != null || seen.broken,
    );
    if (mounted) Navigator.pop(context, true);
  });

  @override
  Widget build(BuildContext context) {
    final one = widget.one, theme = Theme.of(context);
    final quiet = TextStyle(color: theme.colorScheme.onSurfaceVariant);
    final before = widget.seen?.$2.installed;
    return PageScaffold(
      appBar: AppBar(title: Text(one.widget.name)),
      body: ListView(
        padding: const EdgeInsets.fromLTRB(20, 8, 20, 24),
        children: [
          Text(one.title, style: theme.textTheme.titleLarge),
          Text('${one.widget.id}\n${one.origin.label}', style: quiet),
          if (one.widget.description.isNotEmpty)
            Padding(
              padding: const EdgeInsets.only(top: 12),
              child: Text(one.widget.description),
            ),
          if (one.origin.onGitHub)
            Align(
              alignment: AlignmentDirectional.centerStart,
              child: TextButton.icon(
                onPressed: () => openInBrowser(context, one.origin.code),
                icon: const Icon(Icons.code),
                label: const Text('See its code'),
              ),
            ),
          const SizedBox(height: 16),
          Text(
            one.reads.isEmpty
                ? 'It gets to see nothing of yours'
                : 'It gets to see',
            style: theme.textTheme.titleMedium,
          ),
          for (final what in one.reads)
            Text(
              '• $what'
              '${before != null && !before.reads.contains(what) ? ' (new in this version)' : ''}',
            ),
          const SizedBox(height: 16),
          if (_pictures case final pictures?)
            for (final picture in pictures) _Picture(one.widget.name, picture)
          else
            OutlinedButton.icon(
              onPressed: _busy ? null : _draw,
              icon: const Icon(Icons.image_outlined),
              label: const Text('Show what it looks like'),
            ),
          if (_busy)
            const Padding(
              padding: EdgeInsets.only(top: 16),
              child: LinearProgressIndicator(),
            ),
          if (_error case final error?)
            Padding(
              padding: const EdgeInsets.only(top: 16),
              child: Text(
                error,
                style: TextStyle(color: theme.colorScheme.error),
              ),
            ),
          if (widget.seen case (_, final seen)?)
            Padding(
              padding: const EdgeInsets.only(top: 16),
              child: FilledButton(
                onPressed: _busy ? null : _install,
                child: Text(
                  before != null
                      ? 'Replace version ${before.version}'
                      : seen.broken
                      ? 'Replace the broken one'
                      : 'Install',
                ),
              ),
            ),
        ],
      ),
    );
  }
}

class _Picture extends StatelessWidget {
  const _Picture(this.name, this.picture);

  final String name;
  final WidgetPicture picture;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final where = switch (picture.size) {
      'card' => 'On cards',
      'panel' => 'In a panel',
      'strip' => 'In a strip',
      'overlay' => 'On a photo',
      final other => other,
    };
    return Padding(
      padding: const EdgeInsets.only(bottom: 16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          DecoratedBox(
            position: DecorationPosition.foreground,
            decoration: BoxDecoration(
              border: Border.all(color: theme.colorScheme.outlineVariant),
            ),
            child: Image.memory(picture.image, semanticLabel: '$name, $where'),
          ),
          const SizedBox(height: 4),
          Text(where, style: theme.textTheme.bodySmall),
          for (final problem in picture.problems)
            Text(
              problem,
              style: theme.textTheme.bodySmall?.copyWith(
                color: theme.colorScheme.error,
              ),
            ),
        ],
      ),
    );
  }
}
