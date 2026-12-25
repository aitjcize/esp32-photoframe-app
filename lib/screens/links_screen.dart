import 'dart:async';

import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../models/server.dart';
import '../providers/server_provider.dart';
import '../services/server_client.dart';
import '../widgets/dialogs.dart';

/// The web addresses the server gets pictures from, for the frames that show
/// its "Web addresses".
class LinksScreen extends StatefulWidget {
  const LinksScreen({super.key});

  @override
  State<LinksScreen> createState() => _LinksScreenState();
}

class _LinksScreenState extends State<LinksScreen> {
  late final ServerProvider _server = context.read<ServerProvider>();
  late final Uri? _address = _server.address;

  List<PictureLink>? _links;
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
      final (links, frames) = await _server.use(at: _address, (c) async {
        final links = c.links(), frames = c.frames();
        // Throws what failed as it is, a login that has ended too
        await Future.wait<Object?>([links, frames]);
        return (await links, await frames);
      });
      if (!mounted) return;
      setState(() {
        _links = links;
        _frames = frames;
      });
    } catch (e) {
      if (mounted) setState(() => _error = reasonOf(e));
    }
  }

  Future<void> _edit([PictureLink? link]) async {
    final edited = await showDialog<PictureLink>(
      context: context,
      builder: (_) => _LinkDialog(link: link, frames: _frames),
    );
    if (edited == null || !mounted) return;
    await _change((c) => c.saveLink(edited.url, edited.frames, id: link?.id));
  }

  Future<void> _delete(PictureLink link) async {
    final sure = await confirm(
      context,
      title: 'Remove this address?',
      text: 'Your frames no longer show pictures from ${link.url}.',
      yes: 'Remove',
    );
    if (sure && mounted) await _change((c) => c.deleteLink(link.id));
  }

  Future<void> _change(Future<void> Function(ServerClient) change) async {
    try {
      await _server.use(at: _address, change);
    } catch (e) {
      if (mounted) say(context, 'Not saved: ${reasonOf(e)}');
    }
    if (mounted) await _load();
  }

  String _shownOn(PictureLink link) {
    final names = [
      for (final f in _frames)
        if (link.frames.contains(f.id)) f.name.isEmpty ? f.host : f.name,
    ];
    return link.frames.isEmpty
        ? 'For all frames'
        : 'For ${names.isEmpty ? 'no frame' : names.join(', ')}';
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: const Text('Web addresses')),
    floatingActionButton: _links == null || _error != null
        ? null
        : FloatingActionButton.extended(
            onPressed: _edit,
            icon: const Icon(Icons.add),
            label: const Text('Add address'),
          ),
    body: _error != null
        ? LoadProblem(_error!, onRetry: _load)
        : _links == null
        ? const Center(child: CircularProgressIndicator())
        : ListView(
            padding: const EdgeInsets.only(bottom: 88),
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 4, 16, 12),
                child: Text(
                  'Frames whose photos come from "Web addresses" show the '
                  'picture that is at one of these each time.',
                  style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                    color: Theme.of(context).colorScheme.onSurfaceVariant,
                  ),
                ),
              ),
              for (final link in _links!)
                ListTile(
                  title: Text(
                    link.url,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                  ),
                  subtitle: Text(_shownOn(link)),
                  trailing: IconButton(
                    icon: const Icon(Icons.delete_outline),
                    tooltip: 'Remove',
                    onPressed: () => _delete(link),
                  ),
                  onTap: () => _edit(link),
                ),
            ],
          ),
  );
}

class _LinkDialog extends StatefulWidget {
  const _LinkDialog({this.link, required this.frames});

  final PictureLink? link;
  final List<ServerFrame> frames;

  @override
  State<_LinkDialog> createState() => _LinkDialogState();
}

class _LinkDialogState extends State<_LinkDialog> {
  late final _url = TextEditingController(text: widget.link?.url);
  late Set<int> _chosen = {...?widget.link?.frames};

  @override
  void dispose() {
    _url.dispose();
    super.dispose();
  }

  bool get _valid {
    final url = Uri.tryParse(_url.text.trim());
    return url != null &&
        const {'http', 'https'}.contains(url.scheme) &&
        url.host.isNotEmpty;
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
    title: Text(widget.link == null ? 'Add an address' : 'Change the address'),
    scrollable: true,
    content: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        TextField(
          controller: _url,
          autofocus: widget.link == null,
          autocorrect: false,
          keyboardType: TextInputType.url,
          decoration: const InputDecoration(
            labelText: 'Address of a picture',
            hintText: 'https://example.com/today.jpg',
          ),
          onChanged: (_) => setState(() {}),
        ),
        if (widget.frames.isNotEmpty) ...[
          const SizedBox(height: 16),
          const Text('Only for these frames, or for all if none is chosen'),
          for (final frame in widget.frames)
            CheckboxListTile(
              contentPadding: EdgeInsets.zero,
              title: Text(frame.name.isEmpty ? frame.host : frame.name),
              value: _chosen.contains(frame.id),
              onChanged: (on) => setState(
                () => _chosen = on == true
                    ? {..._chosen, frame.id}
                    : ({..._chosen}..remove(frame.id)),
              ),
            ),
        ],
      ],
    ),
    actions: [
      TextButton(
        onPressed: () => Navigator.pop(context),
        child: const Text('Cancel'),
      ),
      FilledButton(
        onPressed: _valid
            ? () => Navigator.pop<PictureLink>(context, (
                id: widget.link?.id ?? 0,
                url: _url.text.trim(),
                frames: _chosen,
              ))
            : null,
        child: const Text('Save'),
      ),
    ],
  );
}
