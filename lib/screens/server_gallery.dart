import 'dart:async';

import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/foundation.dart' show setEquals;
import 'package:flutter/material.dart';
import 'package:image_picker/image_picker.dart';
import 'package:provider/provider.dart';

import '../models/server.dart';
import '../providers/device_provider.dart';
import '../providers/server_provider.dart';
import '../services/server_client.dart';
import '../services/server_photo_pages.dart';
import '../services/server_sources.dart';
import '../services/stored_settings.dart';
import '../widgets/add_sheet.dart';
import 'photo_view.dart';
import 'server_screen.dart';

enum _PhotoAction { show, move, delete }

/// The photos on the PhotoFrame server: browse, upload, file in albums, and
/// show one on a frame. It opens on the sources there are, or with [forFrame]
/// on the one the connected frame shows, and can have it show another.
class ServerGallery extends StatefulWidget {
  const ServerGallery({super.key, this.forFrame = false, this.active = true});

  final bool forFrame;

  /// Whether it is on screen, rather than behind the frame's settings or
  /// another tab
  final bool active;

  @override
  State<ServerGallery> createState() => ServerGalleryState();
}

/// Not a source's key: none is open, which shows all there are
const _none = '';

/// The newest photo of a source, and how many it has
typedef _Cover = ({ServerPhoto? photo, int total});

class ServerGalleryState extends State<ServerGallery> {
  /// Null until the server has told
  ServerSources? _sources;

  /// Null if the server doesn't have the frame
  FrameSources? _frame;
  String _source = _none;

  /// Whether the user chose [_source], rather than the frame
  bool _chosen = false;

  /// By source, once loaded
  Map<String, _Cover> _covers = const {};

  /// Null shows every photo of the source.
  ServerAlbum? _album;

  /// With a frame: the albums marked of a source it doesn't show, to look at
  /// or to be shown with it
  Set<int> _marked = const {};

  /// Which of the frame's picks of albums is shown, where they differ
  int _pick = 0;

  /// The changes to the frame's albums under way, the last of them, and
  /// whether one failed
  int _saves = 0;
  Future<void> _saving = Future.value();
  String? _notSaved;
  List<ServerPhoto> _photos = const [];
  ServerPhotoPages? _pages;
  bool _loading = true;
  bool _loadingMore = false;
  String? _error;

  /// What an upload is doing
  String? _busy;

  /// Tells answers for the album shown from late ones for the last
  int _view = 0;
  Uri? _address;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    // Also after signing in, here or to another server
    final server = context.watch<ServerProvider>();
    final address = server.isConnected ? server.address : null;
    if (address == _address) return;
    _address = address;
    // Nothing on its way for the last one counts
    _view++;
    _sources = null;
    _frame = null;
    _source = _none;
    _chosen = false;
    _covers = const {};
    _album = null;
    _marked = const {};
    _pick = 0;
    _photos = const [];
    if (address != null) unawaited(_load());
  }

  @override
  void didUpdateWidget(ServerGallery oldWidget) {
    super.didUpdateWidget(oldWidget);
    // The settings can change what the frame shows, another tab add photos
    if (widget.active && !oldWidget.active && _address != null) _load();
  }

  Future<(ServerSources, FrameSources?)> _survey(
    ServerClient client, {
    required String frameId,
    required String host,
    int? number,
    List<Map<String, dynamic>>? schedules,
  }) async {
    final accounts = client.connections(), albums = client.allAlbums();
    final frames = widget.forFrame
        ? client.frames()
        : Future.value(const <ServerFrame>[]);
    await Future.wait<Object?>([accounts, albums, frames]);
    final sources = ServerSources(
      connections: await accounts,
      albums: await albums,
    );
    return (
      sources,
      await FrameSources.load(
        client,
        sources,
        frames: await frames,
        frameId: frameId,
        host: host,
        number: number,
        own: schedules,
      ),
    );
  }

  /// Loads the photos shown, and before them, unless [again] is false, what
  /// there is to choose from.
  Future<void> _load({bool again = true}) async {
    final view = ++_view;
    final server = context.read<ServerProvider>();
    // It ends this view's earlier pages too
    _loadingMore = false;
    _loading = _overview ? _covers.isEmpty : _photos.isEmpty;
    _error = null;
    try {
      if (again || _sources == null) {
        final frames = context.read<DeviceProvider>();
        // Or it would read what is about to change
        await _saving;
        if (!mounted || view != _view) return;
        final device = frames.device, stored = frames.stored;
        final (sources, frame) = await server.use(
          (c) => _survey(
            c,
            frameId: frames.systemInfo?.deviceId ?? device?.id ?? '',
            host: device?.host ?? '',
            number: stored?.frameAt(server.address)?.id,
            // Those stored are the server's own
            schedules: stored == null ? frames.config?.rotateSchedules : null,
          ),
        );
        if (!mounted || view != _view) return;
        _adopt(sources, frame);
      }
      if (_overview) {
        final covers = await server.use(_readCovers);
        if (!mounted || view != _view) return;
        setState(() {
          _covers = covers;
          _loading = false;
        });
        return;
      }
      final pages = _browsable ? _newPages() : null;
      final photos = pages == null ? null : await server.use(pages.next);
      if (!mounted || view != _view) return;
      setState(() {
        _pages = pages;
        _photos = photos ?? const [];
        _loading = false;
      });
    } catch (e) {
      if (!mounted || view != _view) return;
      setState(() {
        _loading = false;
        _error = _reason(e);
      });
    }
  }

  Future<Map<String, _Cover>> _readCovers(ServerClient client) async {
    final sources = _sources!;
    Future<_Cover> cover(String key) async {
      final page = await client.photos(
        source: sources.sourceOf(key),
        connection: sources.connectionOf(key),
        limit: 1,
      );
      return (photo: page.photos.firstOrNull, total: page.total);
    }

    final keys = _choices(sources).keys.toList();
    final covers = await Future.wait(keys.map(cover));
    return Map.fromIterables(keys, covers);
  }

  void _adopt(ServerSources sources, FrameSources? frame) => setState(() {
    final source = _source, album = _album, shown = _shownAlbums;
    _sources = sources;
    _frame = frame;
    if (!_chosen || !_choices(sources).containsKey(source)) {
      _chosen = false;
      _source = widget.forFrame
          ? frame?.keys.where((k) => k.isNotEmpty).firstOrNull ??
                ServerSources.gallery
          : _none;
    }
    if (_source != source || _pick >= _picks.length) _pick = 0;
    _marked = _source == source ? sources.pickedOf(source, _marked) : const {};
    _album = _source == source
        ? sources.albumsOf(source).where((a) => a.id == album?.id).firstOrNull
        : null;
    // These were of what is gone
    if (_source != source ||
        _album?.id != album?.id ||
        !setEquals(_shownAlbums, shown)) {
      _photos = const [];
      _loading = true;
    }
  });

  /// What can be looked at, by key: with photos first.
  Map<String, String> _choices(ServerSources sources) {
    final all = sources.sources(_none)..remove(_none);
    return {
      for (final MapEntry(:key, :value) in all.entries)
        // Only a frame can be given every account of a kind
        if (sources.hasPhotos(key) &&
            (widget.forFrame || !key.startsWith('any:')))
          key: value,
      // Only for the frame to show
      if (widget.forFrame)
        for (final MapEntry(:key, :value) in all.entries)
          if (!sources.hasPhotos(key)) key: value,
      // Of an account since removed
      if (widget.forFrame && _frame != null)
        for (final key in _frame!.keys)
          if (key.isNotEmpty && !all.containsKey(key)) key: sources.nameOf(key),
    };
  }

  bool get _browsable =>
      _source == _none || (_sources?.hasPhotos(_source) ?? true);

  /// Whether the sources themselves are shown, to choose from
  bool get _overview => !widget.forFrame && _source == _none;

  /// Leaves a source for the overview. False if none was open there.
  bool back() {
    if (widget.forFrame || _overview) return false;
    _look(_none);
    return true;
  }

  ServerPhotoPages _newPages() => ServerPhotoPages(
    source: _source == _none ? '' : _sources!.sourceOf(_source),
    connection: _sources!.connectionOf(_source),
    albums: widget.forFrame ? _shownAlbums : [?_album?.id],
  );

  /// What the frame picked of the source looked at. Empty if it doesn't show
  /// that.
  List<AlbumPick> get _picks {
    final sources = _sources, frame = _frame;
    if (sources == null || frame == null || !sources.hasPhotos(_source)) {
      return const [];
    }
    return frame.picksOf(sources, _source);
  }

  /// Whether its schedules show different albums, so that one is to be chosen
  static bool _differ(List<AlbumPick> picks) =>
      picks.any((p) => !setEquals(p.albums, picks.first.albums));

  /// The albums marked: those the frame shows, if it shows the source. None
  /// is all of its photos.
  Set<int> get _shownAlbums {
    final picks = _picks;
    return picks.isEmpty ? _marked : picks[_pick].albums;
  }

  /// Marks [albums], which the frame shows from then on if it shows the source.
  void _mark(Set<int> albums) {
    final picks = _picks;
    setState(() {
      if (picks.isEmpty) {
        _marked = albums;
      } else {
        final changed = _differ(picks) ? [picks[_pick]] : picks;
        final frame = _frame = _frame!.withAlbums(
          _sources!,
          _source,
          changed,
          albums,
        );
        _saveAlbums(frame, {
          for (final p in changed)
            for (final s in p.schedules) s.id,
        });
      }
      _photos = const [];
      _load(again: false);
    });
  }

  /// One after another, for the last to win.
  void _saveAlbums(FrameSources frame, Set<String> ids) {
    final server = context.read<ServerProvider>();
    final sources = _sources!, source = _source, address = _address;
    _saves++;
    _saving = _saving.then((_) async {
      try {
        await server.use(
          at: address,
          (c) => frame.saveAlbums(c, sources, source, ids),
        );
      } catch (e) {
        _notSaved = _reason(e);
      }
      final problem = _notSaved;
      if (--_saves > 0 || problem == null) return;
      _notSaved = null;
      if (!mounted || address != _address) return;
      _say('Not changed: $problem');
      // To what the frame does show
      unawaited(_load());
    });
  }

  Future<void> _loadMore() async {
    final pages = _pages;
    if (_loadingMore || _loading || pages == null || !pages.more) return;
    _loadingMore = true;
    final view = _view;
    try {
      final photos = await context.read<ServerProvider>().use(pages.next);
      if (!mounted || view != _view) return;
      setState(() {
        _photos = [..._photos, ...photos];
        _loadingMore = false;
      });
    } catch (e) {
      if (!mounted || view != _view) return;
      // Pulling to refresh tries again
      _loadingMore = false;
      _pages = null;
      _say('Could not load more: ${_reason(e)}');
    }
  }

  static String _reason(Object error) =>
      error is ServerException ? error.message : '$error';

  void _say(String text) {
    if (!mounted) return;
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(text)));
  }

  void _select(ServerAlbum? album) {
    if (album?.id == _album?.id) return;
    setState(() {
      _album = album;
      _photos = const [];
      _load(again: false);
    });
  }

  void _look(String source) {
    if (source == _source) return;
    setState(() {
      _source = source;
      _chosen = source != _none;
      _album = null;
      _marked = const {};
      _pick = 0;
      _photos = const [];
      _load(again: false);
    });
    WidgetsBinding.instance.addPostFrameCallback((_) {
      final chip = _chip.currentContext;
      if (chip == null || !chip.mounted) return;
      Scrollable.ensureVisible(
        chip,
        alignment: 0.5,
        duration: const Duration(milliseconds: 200),
      );
    });
  }

  Future<T?> _choose<T>(String title, List<Widget> Function(BuildContext) of) =>
      showModalBottomSheet<T>(
        context: context,
        isScrollControlled: true,
        useSafeArea: true,
        builder: (context) => SafeArea(
          child: ListView(
            shrinkWrap: true,
            children: [
              ListTile(
                title: Text(
                  title,
                  style: Theme.of(context).textTheme.titleLarge,
                ),
              ),
              ...of(context),
            ],
          ),
        ),
      );

  Future<void> _chooseSource() async {
    final choices = _choices(_sources!), shown = _frame?.keys ?? const {};
    final source = await _choose<String>(
      'Photos from',
      (context) => [
        for (final MapEntry(:key, value: name) in choices.entries)
          ListTile(
            title: Text(name),
            subtitle: shown.contains(key)
                ? const Text('Shown by this frame')
                : null,
            selected: key == _source,
            trailing: key == _source ? const Icon(Icons.check) : null,
            onTap: () => Navigator.pop(context, key),
          ),
      ],
    );
    if (source != null && mounted) _look(source);
  }

  /// Has the frame show the source looked at, in one schedule or in all.
  Future<void> _use() async {
    final frame = _frame!, sources = _sources!, source = _source;
    final name = sources.nameOf(source);
    final all = {for (final s in frame.schedules) s.id};
    var ids = all;
    if (all.length > 1) {
      final some = await _choose<Set<String>>(
        'Show $name',
        (context) => [
          ListTile(
            title: const Text('In every schedule'),
            onTap: () => Navigator.pop(context, all),
          ),
          for (final s in frame.schedules)
            ListTile(
              title: Text(s.when),
              subtitle: Text('Now ${sources.nameOf(s.key)}'),
              enabled: s.key != source,
              onTap: () => Navigator.pop(context, {s.id}),
            ),
        ],
      );
      if (some == null || !mounted) return;
      ids = some;
    }
    // As they are marked here, else as it had them last
    final albums = _picks.isEmpty && _marked.isEmpty ? null : _shownAlbums;
    setState(() => _binding = true);
    String said;
    try {
      await context.read<ServerProvider>().use(
        at: _address,
        (c) => frame.use(c, sources, source, ids, albums: albums),
      );
      said = 'The frame shows $name from its next picture on';
    } catch (e) {
      said = 'Not changed: ${_reason(e)}';
    }
    if (!mounted) return;
    setState(() => _binding = false);
    _say(said);
    // Some may have changed before one failed
    await _load();
  }

  bool _binding = false;

  Future<void> _upload() async {
    final source = await showAddSheet(context, several: true);
    if (source == null) return;
    final List<XFile> files;
    try {
      final picker = ImagePicker();
      files = source == PhotoSource.library
          ? await picker.pickMultiImage()
          : [?await picker.pickImage(source: ImageSource.camera)];
    } catch (e) {
      return _say('Could not open the photos: $e');
    }
    if (files.isEmpty || !mounted) return;
    final server = context.read<ServerProvider>();
    final marked = widget.forFrame
        ? _sources!
              .albumsOf(ServerSources.gallery)
              .where((a) => _shownAlbums.contains(a.id))
              .toList()
        : [if (_album?.isGallery == true) _album!];
    final album = marked.length < 2
        ? marked.firstOrNull
        : await _choose<ServerAlbum>(
            'Add to',
            (context) => [
              for (final a in marked)
                ListTile(
                  title: Text(a.name),
                  onTap: () => Navigator.pop(context, a),
                ),
            ],
          );
    if (!mounted || (album == null && marked.isNotEmpty)) return;
    String? problem;
    var sent = 0;
    for (final file in files) {
      if (!mounted) return;
      setState(
        () => _busy = files.length == 1
            ? 'Uploading…'
            : 'Uploading ${sent + 1} of ${files.length}…',
      );
      try {
        final bytes = await file.readAsBytes();
        await server.use((c) => c.upload(bytes, file.name, album: album?.id));
        sent++;
      } catch (e) {
        problem = _reason(e);
        break;
      }
    }
    if (!mounted) return;
    setState(() => _busy = null);
    if (sent > 0) await _load();
    if (problem != null) {
      _say(
        files.length == 1
            ? 'Upload failed: $problem'
            : 'Uploaded $sent of ${files.length}: $problem',
      );
    }
  }

  Future<void> _createAlbum() async {
    var name = '';
    final given = await showDialog<String>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('New album on the server'),
        content: TextField(
          autofocus: true,
          onChanged: (text) => name = text,
          onSubmitted: (text) => Navigator.pop(context, text),
          decoration: const InputDecoration(hintText: 'Album name'),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, name),
            child: const Text('Create'),
          ),
        ],
      ),
    );
    if (given == null || given.trim().isEmpty || !mounted) return;
    try {
      final album = await context.read<ServerProvider>().use(
        (c) => c.createAlbum(given.trim()),
      );
      if (!mounted) return;
      setState(() {
        _source = ServerSources.gallery;
        _chosen = true;
        // A frame shows it once marked: it is empty now
        if (!widget.forFrame) _album = album;
        _photos = const [];
        _load();
      });
    } on ServerException catch (e) {
      _say('Could not create the album: ${e.message}');
    }
  }

  Future<void> _open(ServerPhoto photo) async {
    final client = context.read<ServerProvider>().client;
    if (client == null) return;
    final action = await Navigator.push<_PhotoAction>(
      context,
      MaterialPageRoute(
        builder: (_) => PhotoView(
          heroTag: _tag(photo),
          image: CachedNetworkImageProvider(
            client.thumbnailUrl(photo.id),
            headers: client.imageHeaders,
          ),
          caption: photo.caption,
          show: _PhotoAction.show,
          actions: [
            if (photo.isGallery) ...[
              (
                icon: Icons.drive_file_move_outline,
                label: 'Move to an album',
                action: _PhotoAction.move,
              ),
              (
                icon: Icons.delete_outline,
                label: 'Delete from the server',
                action: _PhotoAction.delete,
              ),
            ],
          ],
        ),
      ),
    );
    if (!mounted) return;
    switch (action) {
      case _PhotoAction.show:
        await (widget.forFrame ? _show(photo) : _showOnOne(photo));
      case _PhotoAction.move:
        await _move(photo);
      case _PhotoAction.delete:
        await _delete(photo);
      case null:
    }
  }

  Future<void> _show(ServerPhoto photo) async {
    final frames = context.read<DeviceProvider>();
    final server = context.read<ServerProvider>();
    final messenger = ScaffoldMessenger.of(context);
    final device = frames.device, api = frames.apiClient;
    final navigator = Navigator.of(context);
    final address = server.address;
    if (frames.stored case final stored?) {
      final frame = stored.frameAt(address);
      if (frame == null) return _say('This frame is on another server.');
      return _showOn(frame, photo, stored: stored);
    }
    if (device == null || api == null) return;
    // Another frame may be opened, or this one left, during any wait
    bool current() => identical(frames.apiClient, api);
    messenger
      ..clearSnackBars()
      ..removeCurrentSnackBar();
    var busy = true;
    final progress = messenger.showSnackBar(
      const SnackBar(
        content: Text('Updating the frame…'),
        duration: Duration(minutes: 4),
      ),
    );
    unawaited(progress.closed.then((_) => busy = false));
    // Only this one: by then the next frame may show its own
    void done() {
      if (busy && messenger.mounted) progress.close();
    }

    String said;
    SnackBarAction? action;
    try {
      // Wakes the frame if it is asleep, this phone's Bluetooth first
      final info = await api.getSystemInfo(wake: true);
      if (!current()) return done();
      final shown = await server.use(at: address, (client) async {
        final frame = matchServerFrame(
          await client.frames(),
          frameId: info.deviceId,
          host: device.host,
        );
        if (frame == null) return false;
        if (!current()) return true;
        await client.show(frame, photo.id);
        return true;
      });
      if (shown) await frames.refreshPicture();
      said = shown
          ? 'The frame shows the new picture'
          : '${device.name} is not on your PhotoFrame server yet.';
      if (!shown) {
        action = SnackBarAction(
          label: 'Add it',
          onPressed: () {
            if (navigator.mounted) navigator.push(_serverRoute());
          },
        );
      }
    } catch (e) {
      said = 'Failed: ${_reason(e)}';
    }
    done();
    if (!messenger.mounted || !current()) return;
    messenger.showSnackBar(SnackBar(content: Text(said), action: action));
  }

  /// Shows [photo] on one of the server's frames.
  Future<void> _showOnOne(ServerPhoto photo) async {
    final server = context.read<ServerProvider>();
    try {
      final frames = await server.frames();
      if (!mounted) return;
      if (frames.isEmpty) {
        return _say(
          'Your server has no frames yet. Add one with the server button.',
        );
      }
      final frame = frames.length == 1
          ? frames.single
          : await _choose<ServerFrame>(
              'Show it on',
              (context) => [
                for (final frame in frames)
                  ListTile(
                    title: Text(frame.name.isEmpty ? frame.host : frame.name),
                    onTap: () => Navigator.pop(context, frame),
                  ),
              ],
            );
      if (frame == null || !mounted) return;
      await _showOn(frame, photo);
    } catch (e) {
      _say(_reason(e));
    }
  }

  /// Has the server put [photo] on [frame], waking it if it can. [stored] is
  /// given if that frame is open.
  Future<void> _showOn(
    ServerFrame frame,
    ServerPhoto photo, {
    StoredSettings? stored,
  }) async {
    final server = context.read<ServerProvider>();
    final open = context.read<DeviceProvider>();
    final messenger = ScaffoldMessenger.of(context);
    final address = _address;
    final name = frame.name.isEmpty ? frame.host : frame.name;
    messenger
      ..clearSnackBars()
      ..removeCurrentSnackBar();
    final progress = messenger.showSnackBar(
      SnackBar(
        content: Text('Updating $name…'),
        duration: const Duration(minutes: 4),
      ),
    );
    var busy = true;
    unawaited(progress.closed.then((_) => busy = false));
    String said;
    try {
      await server.use(at: address, (c) => c.show(frame, photo.id));
      said = '$name shows the new picture';
    } catch (e) {
      said = 'Failed: ${_reason(e)}';
      stored = null;
    }
    if (messenger.mounted) {
      if (busy) progress.close();
      messenger.showSnackBar(SnackBar(content: Text(said)));
    }
    if (stored == null) return;
    try {
      final picture = await server.use(at: address, (c) => c.picture(frame));
      if (picture != null) open.showStoredPicture(stored, picture);
    } catch (e) {
      debugPrint('Picture of $name: $e');
    }
  }

  static Route<void> _serverRoute() =>
      MaterialPageRoute(builder: (_) => const ServerScreen());

  void _openServer() => Navigator.push(context, _serverRoute());

  Future<void> _move(ServerPhoto photo) async {
    final target = await showModalBottomSheet<({int? id})>(
      context: context,
      builder: (context) => SafeArea(
        child: ListView(
          shrinkWrap: true,
          children: [
            const ListTile(title: Text('Move to')),
            ListTile(
              leading: const Icon(Icons.photo_library_outlined),
              title: const Text('No album'),
              onTap: () => Navigator.pop(context, (id: null)),
            ),
            for (final album in _sources!.albums.where((a) => a.isGallery))
              ListTile(
                leading: const Icon(Icons.photo_album_outlined),
                title: Text(album.name),
                onTap: () => Navigator.pop(context, (id: album.id)),
              ),
          ],
        ),
      ),
    );
    if (target == null || !mounted) return;
    await _change((c) => c.movePhoto(photo.id, target.id), 'move');
  }

  Future<void> _delete(ServerPhoto photo) async {
    final sure = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Delete this photo?'),
        content: const Text(
          'It is deleted from your PhotoFrame server, for every frame.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text('Delete'),
          ),
        ],
      ),
    );
    if (sure != true || !mounted) return;
    await _change((c) => c.deletePhoto(photo.id), 'delete');
  }

  Future<void> _change(
    Future<void> Function(ServerClient) change,
    String verb,
  ) async {
    try {
      await context.read<ServerProvider>().use(change);
    } on ServerException catch (e) {
      return _say('Could not $verb the photo: ${e.message}');
    }
    if (mounted) await _load();
  }

  static String _tag(ServerPhoto photo) => 'server-photo:${photo.id}';

  Widget _thumbnail(ServerPhoto photo) {
    final scheme = Theme.of(context).colorScheme;
    final blank = ColoredBox(
      color: scheme.surfaceContainerHighest,
      child: const SizedBox.expand(),
    );
    // Signed out while it is on its way off screen
    final client = context.read<ServerProvider>().client;
    if (client == null) return blank;
    final url = client.thumbnailUrl(photo.id);
    return CachedNetworkImage(
      imageUrl: url,
      httpHeaders: client.imageHeaders,
      fit: BoxFit.cover,
      placeholder: (_, _) => blank,
      errorWidget: (_, _, _) => ColoredBox(
        color: scheme.surfaceContainerHighest,
        child: Icon(Icons.image_not_supported_outlined, color: scheme.outline),
      ),
      // What it couldn't show would be kept, and shown as broken again
      errorListener: (_) =>
          unawaited(CachedNetworkImage.evictFromCache(url).then((_) {})),
    );
  }

  @override
  Widget build(BuildContext context) {
    if (!context.watch<ServerProvider>().isConnected) {
      return Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Text('Your login to the server has ended.'),
            const SizedBox(height: 8),
            FilledButton(onPressed: _openServer, child: const Text('Sign in')),
          ],
        ),
      );
    }
    return Stack(
      children: [
        Column(
          children: [
            if (_sources case final sources?) ...[
              if (widget.forFrame)
                _sourceBar(sources)
              else
                _sourceChips(sources),
              if (_source != _none && _browsable) _albumChips(sources),
            ],
            Expanded(child: _content(context)),
          ],
        ),
        // Elsewhere photos come from the source itself
        if (_source == _none || _source == ServerSources.gallery)
          Positioned(
            right: 16,
            bottom: 16,
            child: _busy != null
                ? Card(
                    child: Padding(
                      padding: const EdgeInsets.all(16),
                      child: Text(_busy!),
                    ),
                  )
                : FloatingActionButton.extended(
                    heroTag: 'server-upload',
                    onPressed: _upload,
                    icon: const Icon(Icons.add),
                    label: const Text('Add photos'),
                  ),
          ),
      ],
    );
  }

  /// The source looked at, and what it is to the frame.
  Widget _sourceBar(ServerSources sources) {
    final theme = Theme.of(context), frame = _frame;
    final others = {...?frame?.keys}..remove(_source);
    final used = frame?.keys.contains(_source) ?? false;
    return Padding(
      padding: const EdgeInsets.fromLTRB(8, 0, 16, 0),
      child: Row(
        children: [
          Expanded(
            child: InkWell(
              onTap: _chooseSource,
              borderRadius: BorderRadius.circular(12),
              child: Padding(
                padding: const EdgeInsets.all(8),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Flexible(
                          child: Text(
                            sources.nameOf(_source),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: theme.textTheme.titleMedium,
                          ),
                        ),
                        const Icon(
                          Icons.expand_more,
                          size: 20,
                          semanticLabel: 'Choose another source',
                        ),
                      ],
                    ),
                    Text(
                      frame == null
                          ? 'This frame is not on your server yet'
                          : frame.schedules.isEmpty
                          ? 'This frame shows nothing from your server. '
                                'Choose it in Settings, Rotation schedule.'
                          : used && others.isEmpty
                          ? _shownAlbums.isEmpty
                                ? 'Shown by this frame'
                                : 'This frame shows the marked albums'
                          : used
                          ? 'Shown by some of its schedules'
                          : 'This frame shows '
                                '${others.map(sources.nameOf).join(', ')}',
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: theme.textTheme.bodySmall?.copyWith(
                        color: theme.colorScheme.onSurfaceVariant,
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
          if (frame != null && frame.canChange && (!used || others.isNotEmpty))
            FilledButton.tonal(
              onPressed: _binding ? null : _use,
              child: const Text('Use for frame'),
            ),
        ],
      ),
    );
  }

  Widget _chips(List<Widget> children) => SizedBox(
    height: 52,
    child: ListView(
      scrollDirection: Axis.horizontal,
      padding: const EdgeInsets.symmetric(horizontal: 16),
      children: [
        for (final child in children)
          Padding(padding: const EdgeInsets.only(right: 8), child: child),
      ],
    ),
  );

  /// The chip of the source shown, which may be out of sight
  final _chip = GlobalKey();

  Widget _sourceChips(ServerSources sources) => SizedBox(
    height: 52,
    child: Row(
      children: [
        if (!_overview)
          Padding(
            padding: const EdgeInsets.only(left: 8),
            child: IconButton(
              icon: const Icon(Icons.grid_view),
              tooltip: 'All sources',
              onPressed: back,
            ),
          ),
        Expanded(
          child: SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            padding: EdgeInsets.only(left: _overview ? 16 : 4, right: 16),
            child: Row(
              spacing: 8,
              children: [
                for (final MapEntry(:key, value: name) in _choices(
                  sources,
                ).entries)
                  ChoiceChip(
                    key: key == _source ? _chip : null,
                    label: Text(name),
                    selected: key == _source,
                    onSelected: (_) => _look(key),
                  ),
              ],
            ),
          ),
        ),
      ],
    ),
  );

  Widget _albumChips(ServerSources sources) {
    final several = _source.startsWith('any:');
    final gallery = _source == ServerSources.gallery;
    final marked = _shownAlbums, picks = _picks;
    final albums = sources.albumsOf(_source, also: marked);
    if (albums.isEmpty && !gallery) return const SizedBox.shrink();
    String nameOf(ServerAlbum album) => several && album.connection.isNotEmpty
        ? '${album.name} · ${album.connection}'
        : album.name;
    final chips = _chips([
      if (widget.forFrame) ...[
        FilterChip(
          label: const Text('All photos'),
          selected: marked.isEmpty,
          onSelected: (_) => marked.isEmpty ? null : _mark(const {}),
        ),
        for (final album in albums)
          FilterChip(
            label: Text(nameOf(album)),
            selected: marked.contains(album.id),
            onSelected: (on) => _mark(
              on ? {...marked, album.id} : ({...marked}..remove(album.id)),
            ),
          ),
      ] else ...[
        _albumChip('All albums', null),
        for (final album in albums) _albumChip(nameOf(album), album),
      ],
      if (gallery)
        ActionChip(
          avatar: const Icon(Icons.add),
          label: const Text('New album'),
          onPressed: _createAlbum,
        ),
    ]);
    if (!_differ(picks)) return chips;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 8),
          child: TextButton(
            onPressed: _choosePick,
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Flexible(
                  child: Text(
                    _whenOf(picks[_pick]),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
                const Icon(Icons.expand_more),
              ],
            ),
          ),
        ),
        chips,
      ],
    );
  }

  static String _whenOf(AlbumPick pick) =>
      pick.schedules.map((s) => s.when).join('; ');

  /// Chooses the schedule whose albums are marked.
  Future<void> _choosePick() async {
    final picks = _picks;
    final names = {for (final a in _sources!.albums) a.id: a.name};
    final chosen = await _choose<int>(
      'Albums shown by',
      (context) => [
        for (final (i, pick) in picks.indexed)
          ListTile(
            title: Text(_whenOf(pick)),
            subtitle: Text(
              pick.albums.isEmpty
                  ? 'All photos'
                  : pick.albums.map((id) => names[id]).nonNulls.join(', '),
            ),
            selected: i == _pick,
            onTap: () => Navigator.pop(context, i),
          ),
      ],
    );
    if (chosen == null || chosen == _pick || !mounted) return;
    if (chosen >= _picks.length) return;
    setState(() {
      _pick = chosen;
      _photos = const [];
      _load(again: false);
    });
  }

  Widget _albumChip(String label, ServerAlbum? album) => ChoiceChip(
    label: Text(label),
    selected: album?.id == _album?.id,
    onSelected: (_) => _select(album),
  );

  Widget _content(BuildContext context) {
    if (_error case final error?) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(error, textAlign: TextAlign.center),
              const SizedBox(height: 8),
              FilledButton(
                onPressed: () => setState(() {
                  _load();
                }),
                child: const Text('Try again'),
              ),
            ],
          ),
        ),
      );
    }
    if (!_browsable) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(32),
          child: Text(
            'There is nothing to browse here: the server gets or makes a '
            'picture each time a frame asks for one.',
            textAlign: TextAlign.center,
            style: TextStyle(
              color: Theme.of(context).colorScheme.onSurfaceVariant,
            ),
          ),
        ),
      );
    }
    if (_loading) return const Center(child: CircularProgressIndicator());
    return RefreshIndicator(
      onRefresh: _load,
      child: CustomScrollView(
        physics: const AlwaysScrollableScrollPhysics(),
        slivers: [
          if (_overview)
            _boxes()
          else ...[
            if (_photos.isEmpty)
              const SliverFillRemaining(
                hasScrollBody: false,
                child: Center(child: Text('No photos here yet')),
              ),
            SliverPadding(
              // Room for the upload button
              padding: const EdgeInsets.fromLTRB(16, 4, 16, 88),
              sliver: SliverGrid.builder(
                gridDelegate: const SliverGridDelegateWithMaxCrossAxisExtent(
                  maxCrossAxisExtent: 150,
                  crossAxisSpacing: 6,
                  mainAxisSpacing: 6,
                ),
                itemCount: _photos.length,
                itemBuilder: (context, index) {
                  if (index >= _photos.length - 12) {
                    WidgetsBinding.instance.addPostFrameCallback((_) {
                      if (mounted) _loadMore();
                    });
                  }
                  final photo = _photos[index];
                  return GestureDetector(
                    key: ValueKey(photo.id),
                    onTap: () => _open(photo),
                    child: Hero(
                      tag: _tag(photo),
                      child: ClipRRect(
                        borderRadius: BorderRadius.circular(6),
                        child: _thumbnail(photo),
                      ),
                    ),
                  );
                },
              ),
            ),
          ],
        ],
      ),
    );
  }

  /// Each source as an album: its newest photo, name and number of photos.
  Widget _boxes() {
    final theme = Theme.of(context), scheme = theme.colorScheme;
    const gap = 16.0;
    final scaler = MediaQuery.textScalerOf(context);
    // Each by itself: large text grows less than small
    double line(TextStyle? s) =>
        scaler.scale(s?.fontSize ?? 14) * (s?.height ?? 1.5);
    final labels =
        12 + line(theme.textTheme.titleSmall) + line(theme.textTheme.bodySmall);
    return SliverPadding(
      padding: const EdgeInsets.fromLTRB(16, 8, 16, 88),
      sliver: SliverLayoutBuilder(
        builder: (context, box) {
          final width = box.crossAxisExtent;
          // While it is laid out there may be no room yet
          if (width <= 2 * gap) return const SliverToBoxAdapter();
          final columns = (width / 240).ceil().clamp(2, 6);
          final side = (width - gap * (columns - 1)) / columns;
          return SliverGrid.count(
            crossAxisCount: columns,
            crossAxisSpacing: gap,
            mainAxisSpacing: gap,
            childAspectRatio: side / (side + labels),
            children: [
              for (final MapEntry(:key, value: name) in _choices(
                _sources!,
              ).entries)
                InkWell(
                  key: ValueKey(key),
                  onTap: () => _look(key),
                  borderRadius: BorderRadius.circular(12),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      SizedBox.square(
                        dimension: side,
                        child: ClipRRect(
                          borderRadius: BorderRadius.circular(12),
                          child: switch (_covers[key]?.photo) {
                            final photo? => _thumbnail(photo),
                            null => ColoredBox(
                              color: scheme.surfaceContainerHighest,
                              child: Icon(
                                Icons.photo_library_outlined,
                                color: scheme.outline,
                              ),
                            ),
                          },
                        ),
                      ),
                      const SizedBox(height: 8),
                      Text(
                        name,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: theme.textTheme.titleSmall,
                      ),
                      Text(
                        switch (_covers[key]?.total ?? 0) {
                          0 => 'No photos yet',
                          1 => '1 photo',
                          final total => '$total photos',
                        },
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: theme.textTheme.bodySmall?.copyWith(
                          color: scheme.onSurfaceVariant,
                        ),
                      ),
                    ],
                  ),
                ),
            ],
          );
        },
      ),
    );
  }
}
