import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../models/server.dart';
import '../providers/server_provider.dart';
import '../services/server_client.dart';
import '../services/server_sources.dart';
import '../widgets/page_scaffold.dart';

String _reason(Object error) =>
    error is ServerException ? error.message : '$error';

/// Chooses what the PhotoFrame server copies from a photo source. Pops with
/// true once that is saved.
class SyncChoiceScreen extends StatefulWidget {
  const SyncChoiceScreen.albums({super.key, required this.account})
    : topics = false;

  /// What to search the source for, instead of albums
  const SyncChoiceScreen.topics({super.key, required this.account})
    : topics = true;

  final ServerConnection account;
  final bool topics;

  @override
  State<SyncChoiceScreen> createState() => _SyncChoiceScreenState();
}

class _SyncChoiceScreenState extends State<SyncChoiceScreen> {
  late final ServerProvider _server = context.read<ServerProvider>();
  late final Uri? _address = _server.address;
  late final String _kind = ServerSources.kindOf(widget.account.source);

  bool _loading = true;
  bool _saving = false;
  String? _error;

  /// Why the source's own albums are missing: only those copied are listed
  String? _unreachable;

  List<RemoteAlbum> _albums = const [];

  /// The names of those copied, which the source may no longer have
  Map<String, String> _names = const {};
  Set<String> _saved = const {};
  Set<String> _chosen = const {};
  String _search = '';
  final _topic = TextEditingController();

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void dispose() {
    _topic.dispose();
    super.dispose();
  }

  Future<T> _use<T>(Future<T> Function(ServerClient) action) =>
      _server.use(at: _address, action);

  /// Reads all of it, or [again] the source's albums only.
  Future<void> _load({bool again = false}) async {
    setState(() {
      _loading = true;
      _error = null;
      _unreachable = null;
    });
    try {
      if (widget.topics) {
        final topics = await _use((c) => c.topics(widget.account));
        if (!mounted) return;
        _saved = {...topics};
        _chosen = {..._saved};
      } else {
        String? unreachable;
        var remote = const <RemoteAlbum>[];
        final reading = _use((c) => c.remoteAlbums(widget.account)).then(
          (albums) => remote = albums,
          onError: (Object e) {
            unreachable = _reason(e);
            return remote;
          },
        );
        final all = await _use((c) => c.allAlbums());
        await reading;
        if (!mounted) return;
        if (!again) {
          final synced = {
            for (final a in all)
              if (a.connectionId == widget.account.id && a.synced)
                a.remote: a.name,
          };
          _names = synced;
          _saved = {...synced.keys};
          _chosen = {..._saved};
        }
        final there = {for (final a in remote) a.id};
        final albums = [
          for (final MapEntry(:key, :value) in _names.entries)
            if (!there.contains(key) && !_extras.containsKey(key))
              (id: key, name: value, count: null, note: ''),
          ...remote,
        ];
        // Those chosen stay where they are while tapped
        _albums = [
          ...albums.where((a) => _saved.contains(a.id)),
          ...albums.where((a) => !_saved.contains(a.id)),
        ];
        _unreachable = unreachable;
      }
      setState(() => _loading = false);
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _loading = false;
        _error = _reason(e);
      });
    }
  }

  /// What there is besides albums
  Map<String, (String, String?)> get _extras => {
    everyPhoto: ('All photos', null),
    if (widget.account.source != 'synology_photos') ...{
      favorites: ('Favorites', null),
      memories: ('Memories', 'Taken on this day in earlier years'),
    },
  };

  bool get _changed =>
      _chosen.length != _saved.length || !_chosen.containsAll(_saved);

  String _nameOf(String id) => widget.topics
      ? id
      : _extras[id]?.$1 ??
            _albums.where((a) => a.id == id).firstOrNull?.name ??
            id;

  Future<bool> _ask(String title, String text, String yes) async =>
      await showDialog<bool>(
        context: context,
        builder: (context) => AlertDialog(
          title: Text(title),
          content: Text(text),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context, false),
              child: const Text('Cancel'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(context, true),
              child: Text(yes),
            ),
          ],
        ),
      ) ==
      true;

  Future<void> _save() async {
    final gone = [for (final id in _saved.difference(_chosen)) _nameOf(id)];
    if (gone.isNotEmpty) {
      final what = gone.length > 3
          ? '${gone.length} ${widget.topics ? 'topics' : 'albums'}'
          : gone.map((n) => '"$n"').join(', ');
      final sure = await _ask(
        'Remove from the server?',
        'Your PhotoFrame server stops copying $what and deletes the photos it '
            'has of ${gone.length == 1 ? 'it' : 'them'}. Those at $_kind stay.',
        'Remove',
      );
      if (!sure || !mounted) return;
    }
    setState(() => _saving = true);
    try {
      await _use(
        (c) => widget.topics
            ? c.setTopics(widget.account, [..._chosen])
            : c.setSyncedAlbums(widget.account, _chosen),
      );
      if (mounted) Navigator.pop(context, true);
    } catch (e) {
      if (!mounted) return;
      setState(() => _saving = false);
      await showDialog<void>(
        context: context,
        builder: (context) => AlertDialog(
          title: const Text('Not saved'),
          content: Text(_reason(e)),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context),
              child: const Text('OK'),
            ),
          ],
        ),
      );
    }
  }

  void _toggle(String id, bool on) => setState(
    () => _chosen = on ? {..._chosen, id} : ({..._chosen}..remove(id)),
  );

  void _addTopic() {
    final topic = _topic.text.trim();
    _topic.clear();
    if (topic.isEmpty ||
        _chosen.any((t) => t.toLowerCase() == topic.toLowerCase())) {
      return;
    }
    _toggle(topic, true);
  }

  @override
  Widget build(BuildContext context) => PopScope(
    canPop: !_changed && !_saving,
    onPopInvokedWithResult: (popped, _) async {
      // It pops itself once saved
      if (popped || _saving) return;
      final navigator = Navigator.of(context);
      final leave = await _ask(
        'Discard your changes?',
        'What you chose here has not been saved.',
        'Discard',
      );
      if (leave && mounted) navigator.pop();
    },
    child: PageScaffold(
      appBar: AppBar(
        title: Text(widget.topics ? 'Choose topics' : 'Choose albums'),
      ),
      body: _loading
          ? const Center(child: CircularProgressIndicator())
          : _error != null
          ? Center(
              child: Padding(
                padding: const EdgeInsets.all(24),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  spacing: 8,
                  children: [
                    Text(_error!, textAlign: TextAlign.center),
                    FilledButton(
                      onPressed: _load,
                      child: const Text('Try again'),
                    ),
                  ],
                ),
              ),
            )
          : AbsorbPointer(
              absorbing: _saving,
              child: widget.topics ? _topicList() : _albumList(),
            ),
      bottomNavigationBar: _loading || _error != null
          ? null
          : SafeArea(
              minimum: const EdgeInsets.only(top: 8, bottom: 16),
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 16),
                child: FilledButton(
                  onPressed: _changed && !_saving ? _save : null,
                  child: Text(_saving ? 'Saving…' : 'Save'),
                ),
              ),
            ),
    ),
  );

  Widget _hint(String text) => Padding(
    padding: const EdgeInsets.fromLTRB(16, 4, 16, 12),
    child: Text(
      text,
      style: Theme.of(context).textTheme.bodyMedium?.copyWith(
        color: Theme.of(context).colorScheme.onSurfaceVariant,
      ),
    ),
  );

  Widget _topicList() => ListView(
    children: [
      _hint(
        'Your server gets photos of these topics from $_kind, each as an '
        'album of its own.',
      ),
      Padding(
        padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
        child: TextField(
          controller: _topic,
          textInputAction: TextInputAction.done,
          decoration: InputDecoration(
            hintText: 'Add a topic, like mountains',
            border: const OutlineInputBorder(),
            suffixIcon: IconButton(
              icon: const Icon(Icons.add),
              tooltip: 'Add',
              onPressed: _addTopic,
            ),
          ),
          // Keeps the keyboard for the next one
          onEditingComplete: _addTopic,
        ),
      ),
      for (final topic in _chosen)
        ListTile(
          title: Text(topic),
          trailing: IconButton(
            icon: const Icon(Icons.close),
            tooltip: 'Remove $topic',
            onPressed: () => _toggle(topic, false),
          ),
        ),
    ],
  );

  Widget _albumList() {
    final search = _search.toLowerCase();
    final albums = [
      for (final a in _albums)
        if (a.name.toLowerCase().contains(search)) a,
    ];
    Widget tile(String id, String name, String? note) => CheckboxListTile(
      key: ValueKey(id),
      title: Text(name),
      subtitle: note == null || note.isEmpty ? null : Text(note),
      value: _chosen.contains(id),
      onChanged: (on) => _toggle(id, on == true),
    );
    return CustomScrollView(
      slivers: [
        SliverToBoxAdapter(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              _hint(
                'Your server copies the photos of these for your frames to '
                'show.',
              ),
              if (_albums.length > 8)
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
                  child: TextField(
                    decoration: const InputDecoration(
                      hintText: 'Find an album',
                      prefixIcon: Icon(Icons.search),
                      border: OutlineInputBorder(),
                    ),
                    onChanged: (text) => setState(() => _search = text.trim()),
                  ),
                ),
              if (search.isEmpty) ...[
                for (final MapEntry(:key, value: (name, note))
                    in _extras.entries)
                  tile(key, name, note),
                const Divider(height: 1),
              ],
              if (_unreachable case final why?) ...[
                const SizedBox(height: 12),
                _hint('Could not ask $_kind for its albums: $why'),
                Padding(
                  padding: const EdgeInsets.only(left: 4),
                  child: TextButton(
                    onPressed: () => _load(again: true),
                    child: const Text('Try again'),
                  ),
                ),
              ] else if (albums.isEmpty) ...[
                const SizedBox(height: 12),
                _hint(
                  search.isEmpty
                      ? 'There are no albums at $_kind.'
                      : 'No album is called that.',
                ),
              ],
            ],
          ),
        ),
        SliverList.builder(
          itemCount: albums.length,
          itemBuilder: (_, i) {
            final a = albums[i];
            return tile(
              a.id,
              a.name.isEmpty ? 'Without a name' : a.name,
              [
                if (a.count case final count?)
                  count == 1 ? '1 photo' : '$count photos',
                if (a.note.isNotEmpty) a.note,
              ].join(', '),
            );
          },
        ),
      ],
    );
  }
}
