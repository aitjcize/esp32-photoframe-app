import 'dart:async';
import 'dart:math' as math;

import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/foundation.dart' show listEquals, setEquals;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:image_picker/image_picker.dart';
import 'package:provider/provider.dart';

import '../models/page.dart';
import '../models/server.dart';
import '../providers/device_provider.dart';
import '../providers/server_provider.dart';
import '../services/cron.dart';
import '../services/pages.dart';
import '../services/server_client.dart';
import '../services/server_photo_pages.dart';
import '../services/server_sources.dart';
import '../services/stored_settings.dart';
import '../widgets/add_sheet.dart';
import '../widgets/dialogs.dart';
import '../widgets/page_setup.dart';
import '../widgets/page_shown.dart';
import '../widgets/server_thumbnail.dart';
import '../widgets/picture_maker_fields.dart';
import '../widgets/selectable_photo.dart';
import '../widgets/web_addresses.dart';
import 'account_screen.dart';
import 'page_setup_screen.dart';
import 'photo_view.dart';
import 'picture_style_screen.dart';
import 'schedule_editing.dart';
import 'server_screen.dart';
import 'sync_choice_screen.dart';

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
  /// or to be shown with it. Null while they are those it showed of it last.
  Set<int>? _marked;

  /// A page looked at that the schedule doesn't show
  PageOnFrame? _looked;

  /// The frame's schedule looked at
  String? _schedule;

  /// The changes to the frame's albums or page under way, and the last of them
  int _saves = 0;
  Future<bool> _saving = Future.value(true);

  /// Whether one of them failed, and the frame as the server last took it
  bool _unsaved = false;
  FrameSources? _saved;

  /// Whether what there is to choose from is still to be read, or again
  bool _stale = true;
  List<ServerPhoto> _photos = const [];
  ServerPhotoPages? _pages;

  /// The photos selected, to move or delete them together
  final Set<int> _selected = {};

  /// Whether the server is moving or deleting photos
  bool _changing = false;
  bool _loading = true;
  bool _loadingMore = false;
  String? _error;

  /// Whether the server is copying the photos of the source, and what went
  /// wrong last. Null if it hasn't said.
  ({bool running, String error})? _sync;
  Timer? _syncTimer;
  int _syncRound = 0;

  /// How choosing photos of a Google account goes, by its number
  (int, String)? _picking;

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
    _sync = null;
    _picking = null;
    _album = null;
    _marked = null;
    _looked = null;
    _schedule = null;
    _photos = const [];
    _selected.clear();
    if (address != null) unawaited(_load());
  }

  @override
  void dispose() {
    _syncTimer?.cancel();
    _albumRow.dispose();
    super.dispose();
  }

  @override
  void didUpdateWidget(ServerGallery oldWidget) {
    super.didUpdateWidget(oldWidget);
    // The settings can change what the frame shows, another tab add photos
    if (widget.active && !oldWidget.active && _address != null) _load();
    if (!widget.active) _syncTimer?.cancel();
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
      pages: (await frames).any((f) => f.hasPages),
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
    // Something else is looked at
    if (_photos.isEmpty) _selected.clear();
    _error = null;
    // A load that another ends early leaves this to it
    _stale |= again || _sources == null;
    try {
      if (_stale) {
        final frames = context.read<DeviceProvider>();
        // Or it would read what is about to change
        await _saving;
        if (!mounted || view != _view) return;
        final device = frames.device, stored = frames.stored;
        final (sources, frame) = await server.use(
          (c) => _survey(
            c,
            frameId: frames.systemInfo?.deviceId ?? device?.id ?? '',
            host: device?.address ?? '',
            number: stored?.frameAt(server.address)?.id,
            // Those stored are the server's own
            schedules: stored == null ? frames.config?.rotateSchedules : null,
          ),
        );
        if (!mounted || view != _view) return;
        _stale = false;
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
      if (_copied != null) unawaited(_watchSync());
      final pages = _browsable ? _newPages() : null;
      final photos = pages == null ? null : await server.use(pages.next);
      if (!mounted || view != _view) return;
      setState(() {
        _pages = pages;
        _photos = photos ?? const [];
        // Only what can be seen, and taken back
        _selected.retainAll({for (final p in _photos) p.id});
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
    final schedule = _schedule;
    _sources = sources;
    _frame = frame;
    if (_current == null) {
      _schedule = frame?.next(DateTime.now())?.id;
      _showChip();
    }
    if (!_chosen || !_choices(sources).containsKey(source)) {
      _chosen = false;
      _source = _itsSource;
    }
    _marked = switch (_marked) {
      final marked? when _source == source => sources.pickedOf(source, marked),
      _ => null,
    };
    // Of another schedule or source, or shown by now
    if (_source != ServerSources.page ||
        _schedule != schedule ||
        _used && _looked?.page.id == _current!.page) {
      _looked = null;
    }
    _album = _source == source
        ? sources.albumsOf(source).where((a) => a.id == album?.id).firstOrNull
        : null;
    // These were of what is gone
    if (_source != source ||
        _album?.id != album?.id ||
        !setEquals(_shownAlbums, shown)) {
      _photos = const [];
      _selected.clear();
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
      // Of an account since removed, or the page of this schedule: which one
      // another would show is chosen on the server's web page
      if (widget.forFrame && _frame != null)
        for (final FrameSchedule(:key) in _frame!.schedules)
          if (key.isNotEmpty &&
              !all.containsKey(key) &&
              (key != ServerSources.page || key == _current?.key))
            key: sources.nameOf(key),
    };
  }

  FrameSchedule? get _current => _frame?.of(_schedule);

  /// Where that gets its photos; the server's own if not from there
  String get _itsSource => !widget.forFrame
      ? _none
      : switch (_current?.key) {
          final key? when key.isNotEmpty => key,
          _ => ServerSources.gallery,
        };

  /// Whether the schedule shows the source looked at
  bool get _used =>
      _current != null && _current!.served && _current!.key == _source;

  /// Whether it can be given another source. Older firmware has no schedules to
  /// give one.
  bool get _canUse =>
      _used || (_current?.served ?? false) && _current!.id.isNotEmpty;

  /// Its pictures don't come from the server, and the owner hasn't asked to
  /// browse that: a source shown would look like the schedule's.
  bool get _elsewhere => !_chosen && _current != null && !_current!.served;

  /// What it is called: a frame's only schedule is the frame to its owner
  String get _who =>
      (_frame?.schedules.length ?? 0) > 1 ? 'This schedule' : 'This frame';

  bool get _browsable =>
      !_elsewhere &&
      (_source == _none || (_sources?.hasPhotos(_source) ?? true));

  /// Whether the sources themselves are shown, to choose from
  bool get _overview => !widget.forFrame && _source == _none;

  /// Ends selecting, or leaves a source for the overview. False if none was
  /// open there.
  bool back() {
    if (_selected.isNotEmpty) {
      setState(_selected.clear);
      return true;
    }
    if (widget.forFrame || _overview) return false;
    _look(_none);
    return true;
  }

  ServerPhotoPages _newPages() => ServerPhotoPages(
    source: _source == _none ? '' : _sources!.sourceOf(_source),
    connection: _sources!.connectionOf(_source),
    albums: widget.forFrame ? _shownAlbums : [?_album?.id],
  );

  /// The albums marked: those the schedule shows, or showed last of a source it
  /// doesn't show now. None is all of its photos.
  Set<int> get _shownAlbums => _used && _sources!.hasPhotos(_source)
      ? _sources!.pickedOf(_source, _current!.albums)
      : _marked ??
            _sources?.pickedOf(_source, _current?.kept ?? const {}) ??
            const {};

  /// Marks [albums], which the schedule shows from then on if it shows the
  /// source.
  void _mark(Set<int> albums) {
    // To where one just marked goes
    if (albums.length > _shownAlbums.length && _albumRow.hasClients) {
      _albumRow.animateTo(
        0,
        duration: const Duration(milliseconds: 250),
        curve: Curves.easeOut,
      );
    }
    setState(() {
      if (_used) {
        _saveAlbums(albums);
      } else {
        _marked = albums;
      }
      _photos = const [];
      _load(again: false);
    });
  }

  void _saveAlbums(Set<int> albums) {
    final sources = _sources!, id = _schedule!;
    _save(
      (frame) => frame.withAlbums(sources, id, albums),
      (c, frame) => frame.setAlbums(c, sources, id, albums),
    );
  }

  void _savePage(PageChoice page) {
    final sources = _sources!, id = _schedule!;
    setState(
      () => _save(
        (frame) => frame.withPage(id, page),
        (c, frame) => frame.setPage(c, sources, id, page),
      ),
    );
  }

  void _saveCollage(bool on) {
    final sources = _sources!, id = _schedule!;
    setState(
      () => _save(
        (frame) => frame.withCollage(id, on),
        (c, frame) => frame.setCollage(c, sources, id, on),
      ),
    );
  }

  /// Older firmware has no schedules to show a page on
  bool get _canAddWidgets =>
      _used &&
      _frame!.frame.hasPages &&
      _current!.id.isNotEmpty &&
      _source != ServerSources.page;

  /// Looks at the page with widgets on a photo, with the photos shown now.
  /// Nothing changes for the frame until that is used.
  Future<void> _addWidgets() async {
    final id = _schedule, source = _source;
    setState(() => _binding = true);
    try {
      final (data, page) = await context.read<ServerProvider>().use(
        at: _address,
        (c) async {
          await _saving;
          final data = (await PagesData.load(c))!;
          return (data, data.onPhoto ?? await c.savePage(data.newOnPhoto));
        },
      );
      if (!mounted || _schedule != id || _source != source || !_used) return;
      // As it is by now: albums may have been marked, or not been saved
      final frame = _frame!.frame, photos = _photosNow;
      final style = data.frames.where((f) => f.id == frame.id).firstOrNull;
      final known = frameDataFor(data, frame, photos);
      final first = data.kit.firstSpots(page, known);
      final last = _current!.setups[page.id];
      final setup = PageOnFrame(
        data: data,
        frame: frame,
        page: page,
        // As it was the last time, but with the photos of today
        spots: {
          if (last == null)
            ...data.kit.spotsFor(page, known, (style ?? frame).style)
          else ...{
            ...first,
            ...last,
          },
          for (final item in page.items)
            if (item.widget == PageWidget.photo) item.id: ?first[item.id],
        },
        photos: photos,
      );
      _look(ServerSources.page);
      setState(() => _looked = setup);
    } catch (e) {
      _say('Not added: ${_reason(e)}');
    } finally {
      if (mounted) setState(() => _binding = false);
    }
  }

  /// Shows the frame [as] changed, and has the server [change] it: one after
  /// another, for the last to win.
  void _save(
    FrameSources Function(FrameSources) as,
    Future<void> Function(ServerClient, FrameSources) change,
  ) {
    final server = context.read<ServerProvider>();
    final messenger = ScaffoldMessenger.of(context);
    final address = _address;
    if (_saves++ == 0) {
      _saved = _frame;
      _unsaved = false;
    }
    _frame = as(_frame!);
    _saving = _saving.then((_) async {
      // Not as shown: a change before this one may have failed
      final now = _saved!;
      var ok = true;
      try {
        await server.use(at: address, (c) => change(c, now));
        _saved = as(now);
      } catch (e) {
        ok = false;
        _unsaved = true;
        // Also when the screen is gone: it showed the change
        messenger
          ..hideCurrentSnackBar()
          ..showSnackBar(SnackBar(content: Text('Not changed: ${_reason(e)}')));
      }
      if (--_saves > 0 || !_unsaved) return ok;
      if (!mounted || address != _address) return ok;
      setState(() {
        _frame = _saved;
        _photos = const [];
      });
      // To what the frame does show, if the server can tell
      unawaited(_load());
      return ok;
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
      _marked = null;
      _looked = null;
      _photos = const [];
      _sync = null;
      _load(again: false);
    });
    _showChip();
  }

  /// The account open, if the server copies what the owner chooses of it. To
  /// be changed under Photos only: it concerns every frame.
  ServerConnection? get _copied => widget.forFrame
      ? null
      : _sources?.albumAccount(_source) ?? _sources?.topicAccount(_source);

  /// The account open, to be changed under Photos only.
  ServerConnection? get _account {
    if (widget.forFrame) return null;
    final id = _sources?.connectionOf(_source);
    return _sources?.connections.where((c) => c.id == id).firstOrNull;
  }

  /// Opens the settings of the account open.
  Future<void> _changeAccount() async {
    await Navigator.push(
      context,
      MaterialPageRoute<void>(
        builder: (_) => AccountScreen(account: _account!),
      ),
    );
    if (mounted) await _load();
  }

  Future<void> _addSource() async {
    final source = await chooseNewSource(context);
    if (source == null || !mounted) return;
    final added = await Navigator.push<ServerConnection>(
      context,
      MaterialPageRoute(builder: (_) => AccountScreen.add(source: source)),
    );
    if (!mounted) return;
    await _load();
    if (added == null || !mounted) return;
    _look('conn:${added.id}');
    // It copies nothing until told what
    if (_copied?.id == added.id) await _chooseSynced();
  }

  /// Has the owner choose photos of the Google account open, in the browser,
  /// and the server copy them.
  Future<void> _pickPhotos() async {
    final account = _account!.id, address = _address;
    final server = context.read<ServerProvider>();
    var problem = '';
    bool gone() => !mounted || _address != address || _picking?.$1 != account;
    void tell(String text) => setState(() => _picking = (account, text));
    tell('Opening Google Photos…');
    try {
      final session = await server.use(
        at: address,
        (c) => c.pickPhotos(account),
      );
      if (gone() || !mounted) return;
      await openInBrowser(context, Uri.parse(session.url));
      if (gone()) return;
      tell('Choose photos in your browser, then come back');
      await _until(
        gone,
        () => server.use(at: address, (c) => c.picked(account, session.id)),
      );
      if (gone()) return;
      await server.use(at: address, (c) => c.copyPicked(account, session.id));
      await _until(gone, () async {
        final now = await server.use(
          at: address,
          (c) => c.copyProgress(account, session.id),
        );
        if (now == null || gone()) return false;
        problem = now.error;
        tell(
          now.total == 0
              ? 'Getting photos…'
              : 'Getting photo ${now.done} of ${now.total}…',
        );
        return now.ended;
      });
    } catch (e) {
      problem = _reason(e);
    }
    if (gone()) return;
    setState(() => _picking = null);
    if (problem.isNotEmpty) _say('Not all photos were added: $problem');
    await _load();
  }

  /// Asks [done] every few seconds. The phone may be out of reach meanwhile.
  static Future<void> _until(
    bool Function() gone,
    Future<bool> Function() done,
  ) async {
    final end = DateTime.now().add(const Duration(minutes: 30));
    while (!gone()) {
      try {
        if (await done()) return;
      } on ServerException catch (e) {
        if (e.status != null) rethrow;
      }
      if (DateTime.now().isAfter(end)) {
        throw const ServerException('it took too long.');
      }
      await Future<void>.delayed(const Duration(seconds: 3));
    }
  }

  /// Asks how the copying goes, until it is done, and then shows the photos.
  Future<void> _watchSync() async {
    _syncTimer?.cancel();
    final account = _copied, address = _address, round = _syncRound;
    if (account == null || !widget.active) return;
    ({bool running, String error})? sync;
    try {
      sync = await context.read<ServerProvider>().use(
        at: address,
        (c) => c.syncStatus(account.id),
      );
    } catch (e) {
      debugPrint('Sync of ${account.source}: $e');
    }
    // Asked before another sync began, it tells of the last
    if (!mounted || address != _address || round != _syncRound) return;
    if (account.id != _copied?.id) return;
    final done = _sync?.running == true && sync?.running == false;
    // One that can't be told now may be later
    if (sync != null) setState(() => _sync = sync);
    if (done) return _load();
    if (_sync?.running == true && widget.active) {
      _syncTimer?.cancel();
      _syncTimer = Timer(const Duration(seconds: 3), _watchSync);
    }
  }

  Future<void> _syncNow() async {
    final account = _copied!, address = _address;
    _syncRound++;
    setState(() => _sync = (running: true, error: ''));
    try {
      await context.read<ServerProvider>().use(
        at: address,
        (c) => c.sync(account.id),
      );
    } catch (e) {
      if (!mounted || account.id != _copied?.id) return;
      setState(() => _sync = (running: false, error: _reason(e)));
      return;
    }
    if (!mounted || account.id != _copied?.id) return;
    _syncTimer?.cancel();
    _syncTimer = Timer(const Duration(seconds: 1), _watchSync);
  }

  Future<void> _chooseSynced() async {
    final account = _copied!;
    final saved = await Navigator.push<bool>(
      context,
      MaterialPageRoute(
        builder: (_) => _sources!.topicAccount(_source) != null
            ? SyncChoiceScreen.topics(account: account)
            : SyncChoiceScreen.albums(account: account),
      ),
    );
    if (saved != true || !mounted || account.id != _copied?.id) return;
    // Those no longer copied are gone at once
    unawaited(_load());
    await _syncNow();
  }

  /// What there is of the open account and how copying it goes, with what the
  /// owner can change of it.
  Widget _accountBar(ServerSources sources, ServerConnection account) {
    final picking = _picking?.$1 == account.id ? _picking!.$2 : null;
    final running = _sync?.running == true, error = _sync?.error ?? '';
    return _bar(
      picking != null
          ? picking
          : !account.connected
          ? 'Not connected'
          : running
          ? 'Getting photos…'
          : error.isNotEmpty
          ? 'Last sync failed: $error'
          : null,
      bad:
          picking == null &&
          (!account.connected || (!running && error.isNotEmpty)),
      [
        if (account.connected)
          TextButton(
            onPressed: picking != null
                ? null
                : _copied == null
                ? _pickPhotos
                : _chooseSynced,
            child: Text(
              _copied == null
                  ? 'Choose photos'
                  : sources.topicAccount(_source) != null
                  ? 'Choose topics'
                  : 'Choose albums',
            ),
          ),
        if (running || picking != null)
          const Padding(
            padding: EdgeInsets.all(14),
            child: SizedBox.square(
              dimension: 20,
              child: CircularProgressIndicator(strokeWidth: 2),
            ),
          )
        else if (_copied != null && account.connected)
          IconButton(
            icon: const Icon(Icons.sync),
            tooltip: 'Sync now',
            onPressed: _syncNow,
          ),
        IconButton(
          icon: const Icon(Icons.tune),
          tooltip: 'Account',
          onPressed: _changeAccount,
        ),
      ],
    );
  }

  /// [text], or else how many photos are shown, and [actions] on them.
  Widget _bar(String? text, List<Widget> actions, {bool bad = false}) {
    final theme = Theme.of(context);
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 0, 8, 0),
      child: Row(
        children: [
          Expanded(
            child: Text(
              text ??
                  switch (_loading ? null : _pages?.total) {
                    null => '',
                    1 => '1 photo',
                    final total => '$total photos',
                  },
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: theme.textTheme.bodySmall?.copyWith(
                color: bad
                    ? theme.colorScheme.error
                    : theme.colorScheme.onSurfaceVariant,
              ),
            ),
          ),
          ...actions,
        ],
      ),
    );
  }

  /// For an album of the server's own that is open.
  Widget _albumBar(ServerAlbum album) => _bar(null, [
    IconButton(
      icon: const Icon(Icons.edit_outlined),
      tooltip: 'Rename the album',
      onPressed: () => _renameAlbum(album),
    ),
    IconButton(
      icon: const Icon(Icons.delete_outline),
      tooltip: 'Delete the album',
      onPressed: () => _deleteAlbum(album),
    ),
  ]);

  /// For all of the server's own gallery.
  Widget _galleryBar() => _bar(null, [
    PopupMenuButton<void>(
      enabled: !_loading && !_changing,
      itemBuilder: (_) => [
        PopupMenuItem(onTap: _clear, child: const Text('Delete all photos…')),
      ],
    ),
  ]);

  Future<void> _clear() async {
    final sure = await confirm(
      context,
      title: 'Delete all photos of the gallery?',
      text:
          'They are deleted from your PhotoFrame server, for every frame. This '
          'cannot be undone. Albums stay, empty.',
      yes: 'Delete all',
    );
    if (!sure || !mounted) return;
    await _change((c) => c.clearGallery(), 'delete the photos');
  }

  Future<void> _renameAlbum(ServerAlbum album) async {
    final name = await askText(
      context,
      title: 'Rename the album',
      label: 'Name',
      initial: album.name,
    );
    if (name == null || name == album.name || !mounted) return;
    await _change((c) => c.renameAlbum(album.id, name), 'rename the album');
  }

  Future<void> _deleteAlbum(ServerAlbum album) async {
    var photos = false;
    final sure = await showDialog<bool>(
      context: context,
      builder: (context) => StatefulBuilder(
        builder: (context, setState) => AlertDialog(
          title: Text('Delete ${album.name}?'),
          content: CheckboxListTile(
            contentPadding: EdgeInsets.zero,
            controlAffinity: ListTileControlAffinity.leading,
            title: const Text('Delete its photos too'),
            subtitle: const Text('Else they stay in the gallery'),
            value: photos,
            onChanged: (on) => setState(() => photos = on == true),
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
      ),
    );
    if (sure != true || !mounted) return;
    await _change(
      (c) => c.deleteAlbum(album.id, photos: photos),
      'delete the album',
    );
  }

  void _showChip() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      final chip = _chip.currentContext;
      if (chip == null || !chip.mounted) return;
      // In its row only: the page stays where it is
      Scrollable.of(chip).position.ensureVisible(
        chip.findRenderObject()!,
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
    final choices = _choices(_sources!), who = _who.toLowerCase();
    final shown = _current?.key;
    final source = await _choose<String>(
      'Source',
      (context) => [
        // Its own source is given up for that
        if (_frame case final frame?
            when _current?.own == true && _current!.id.isNotEmpty)
          ListTile(
            title: const Text("The frame's usual photos"),
            subtitle: Text(
              '${_sources!.nameOf(_sources!.keyOf(frame.frame.source, frame.frame.connection))}'
              ', instead of its own',
            ),
            onTap: () => Navigator.pop(context, _none),
          ),
        for (final MapEntry(:key, value: name) in choices.entries)
          ListTile(
            title: Text(name),
            subtitle: key == shown ? Text('Shown by $who') : null,
            selected: key == _source,
            trailing: key == _source ? const Icon(Icons.check) : null,
            onTap: () => Navigator.pop(context, key),
          ),
      ],
    );
    if (source == null || !mounted) return;
    if (source != _none) return _look(source);
    final frame = _frame!, id = _schedule!;
    await _tell(
      (c) => frame.useUsual(c, id),
      "$_who shows the frame's usual photos from its next picture on",
    );
  }

  /// Looks at another of the frame's schedules.
  void _follow(FrameSchedule schedule) {
    if (schedule.id == _schedule) return;
    setState(() {
      _schedule = schedule.id;
      _chosen = false;
      _source = _itsSource;
      _marked = null;
      _looked = null;
      _photos = const [];
      _load(again: false);
    });
    _showChip();
  }

  /// Has the schedule show the source looked at.
  Future<void> _use() async {
    final frame = _frame!, sources = _sources!, source = _source;
    final id = _schedule!, name = sources.nameOf(source), who = _who;
    final albums = _shownAlbums;
    FramePrompt? prompt;
    List<String>? addresses;
    PageChoice? page;
    if (source == ServerSources.page) {
      page = await _askPage();
      if (page == null || !mounted) return;
    }
    if (source == ServerSources.web && _current!.addresses != null) {
      addresses = await _askAddresses();
      if (addresses == null || !mounted) return;
    }
    if (source == ServerSources.ai) {
      prompt = await _askPrompt();
      if (prompt == null || !mounted) return;
    }
    await _tell(
      (c) => frame.use(
        c,
        sources,
        source,
        id,
        albums: albums,
        prompt: prompt,
        addresses: addresses,
        page: page,
      ),
      '$who shows ${page == null ? name : 'the page'} from its next picture on',
    );
  }

  /// Has the server change what the frame shows, says whether it did, and
  /// reads it again.
  Future<void> _tell(
    Future<void> Function(ServerClient) change,
    String done,
  ) async {
    final server = context.read<ServerProvider>(), address = _address;
    setState(() => _binding = true);
    try {
      // Or an album marked just before would undo it
      await _saving;
      await server.use(at: address, change);
      // Follow the schedule again, also when it changes in the settings
      _chosen = false;
    } catch (e) {
      done = 'Not changed: ${_reason(e)}';
    }
    if (!mounted) return;
    setState(() => _binding = false);
    _say(done);
    // Some of it may have changed before it failed
    await _load();
  }

  /// Turns the schedule to the server, in the editor where that is saved.
  Future<void> _toServer() async {
    await editSchedules(context, toServer: _schedule);
    if (mounted) await _load();
  }

  bool _binding = false;

  /// Asks what the server should make for the schedule. Null if nothing is to
  /// change.
  Future<FramePrompt?> _askPrompt() async {
    final prompt = _current!.prompt;
    setState(() => _binding = true);
    try {
      final makers = await context.read<ServerProvider>().use(
        at: _address,
        (c) => c.pictureMakers(),
      );
      if (!mounted) return null;
      return await showDialog<FramePrompt>(
        context: context,
        builder: (_) => FramePromptDialog(makers: makers, prompt: prompt),
      );
    } catch (e) {
      _say('Not changed: ${_reason(e)}');
      return null;
    } finally {
      if (mounted) setState(() => _binding = false);
    }
  }

  Future<void> _changePrompt() async {
    final frame = _frame!, sources = _sources!, id = _schedule!, who = _who;
    final last = _current!.prompt;
    final prompt = await _askPrompt();
    if (prompt == null || prompt == last || !mounted) return;
    await _tell(
      (c) => frame.setPrompt(c, sources, id, prompt),
      '$who shows it from its next picture on',
    );
  }

  Future<List<String>?> _askAddresses() => showDialog<List<String>>(
    context: context,
    builder: (_) => WebAddressesDialog(addresses: _current!.addresses!),
  );

  Future<void> _changeAddresses() async {
    final frame = _frame!, sources = _sources!, id = _schedule!, who = _who;
    final last = _current!.addresses!;
    final addresses = await _askAddresses();
    if (addresses == null || listEquals(addresses, last) || !mounted) return;
    await _tell(
      (c) => frame.setAddresses(c, sources, id, addresses),
      '$who shows them from its next picture on',
    );
  }

  /// The page looked at, with what it still lacks asked for. Null if nothing is
  /// to change.
  Future<PageChoice?> _askPage() async {
    final page = _looked!, id = page.page.id;
    if (page.unfinished.firstOrNull case final first?) {
      return Navigator.push<PageChoice>(
        context,
        MaterialPageRoute(
          builder: (_) => PageSetupScreen(
            frame: page.frame,
            page: id,
            setups: {id: page.spots},
            photos: page.photos,
            pick: first.id,
          ),
        ),
      );
    }
    return (page: id, spots: page.spots);
  }

  /// What the schedule shows instead of a page, for the photos on one
  Map<String, dynamic>? get _photosNow {
    final now = _current!;
    return !now.served || now.key.isEmpty || now.key == ServerSources.page
        ? null
        : photosFrom(
            _sources!,
            ServerPick(
              now.key,
              order: now.order,
              collage: now.collage,
              albums: [...now.albums],
              prompt: now.prompt,
              addresses: now.addresses?.join('\n'),
            ),
          );
  }

  /// What the server makes for the schedule, to be changed.
  Widget _promptShown(FramePrompt prompt) => _toChange(
    prompt.text,
    none:
        'Your server can make pictures for ${_who.toLowerCase()} once you say '
        'what they should show.',
    set: 'Describe the pictures',
    change: _changePrompt,
  );

  /// The web addresses the schedule shows, to be changed.
  Widget _addressesShown(List<String> addresses) => _toChange(
    addresses.join('\n'),
    none:
        'Your server can show pictures from the web to ${_who.toLowerCase()} '
        'once you say where they are.',
    set: 'Enter addresses',
    change: _changeAddresses,
  );

  Widget _toChange(
    String now, {
    required String none,
    required String set,
    required VoidCallback change,
  }) {
    final theme = Theme.of(context);
    return Center(
      child: SingleChildScrollView(
        padding: const EdgeInsets.all(32),
        child: Column(
          spacing: 16,
          children: [
            Text(
              now.isEmpty ? none : now,
              textAlign: TextAlign.center,
              style: now.isEmpty
                  ? theme.textTheme.bodyMedium?.copyWith(
                      color: theme.colorScheme.onSurfaceVariant,
                    )
                  : theme.textTheme.titleMedium,
            ),
            FilledButton.tonal(
              onPressed: _binding ? null : change,
              child: Text(now.isEmpty ? set : 'Change'),
            ),
          ],
        ),
      ),
    );
  }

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
          heroTag: ServerThumbnail.tag(photo),
          image: CachedNetworkImageProvider(
            client.thumbnailUrl(photo.id),
            headers: client.imageHeaders,
          ),
          large: CachedNetworkImageProvider(
            client.photoUrl(photo.id),
            headers: client.imageHeaders,
          ),
          caption: photo.caption,
          onFrame: widget.forFrame,
          keepFaces: true,
          onPage: _onPage(photo),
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
        await _move({photo.id});
      case _PhotoAction.delete:
        await _delete({photo.id});
      case null:
    }
  }

  /// The open frame's schedule looked at, '' where it shows the frame's own. A
  /// photo is by itself on one that isn't served.
  String? get _shownOn => switch (widget.forFrame ? _current : null) {
    final now? => now.own || !now.served ? now.id : '',
    null => null,
  };

  /// The page the frame shows, with [photo] on it. Null if it has none; whether
  /// this schedule shows it is for the server to say, as when it is sent.
  Stream<({String page, Uint8List jpeg})>? _onPage(ServerPhoto photo) {
    final schedule = _shownOn, frame = _frame?.frame, address = _address;
    if (!widget.forFrame ||
        frame == null ||
        ![
          frame.source,
          for (final b in frame.bindings) b.source,
        ].contains(ServerSources.page)) {
      return null;
    }
    final server = context.read<ServerProvider>();
    return () async* {
      // The one drawn before at once, and then as it is now
      for (var fresh = false; ; fresh = true) {
        final drawn = await server.use(
          at: address,
          (c) =>
              c.previewShow(frame, photo.id, schedule: schedule, fresh: fresh),
        );
        if (drawn == null) return;
        yield (page: drawn.page, jpeg: drawn.jpeg);
        if (!drawn.old || fresh) return;
      }
    }();
  }

  /// Shows [photo] as the item of the page shown, [changed] first if given.
  /// Whether the page was saved like that.
  Future<bool> _showOnPage(
    ServerPhoto photo,
    int page,
    String item,
    PageChoice? changed,
  ) async {
    final id = _current?.id ?? '';
    if (changed != null) _savePage(changed);
    // It said what went wrong
    if (_saves > 0 && !await _saving) return false;
    if (!mounted) return true;
    final own = (_saves > 0 ? _saved : _frame)?.of(id)?.own ?? false;
    unawaited(
      _show(photo, at: (page: page, schedule: own ? id : '', item: item)),
    );
    return true;
  }

  /// Shows [photo] on the open frame, [at] its place on a page if given.
  Future<void> _show(ServerPhoto photo, {PhotoPlace? at}) async {
    final frames = context.read<DeviceProvider>();
    final server = context.read<ServerProvider>();
    final messenger = ScaffoldMessenger.of(context);
    final device = frames.device, api = frames.apiClient;
    final navigator = Navigator.of(context);
    final address = server.address, schedule = _shownOn;
    if (frames.stored case final stored?) {
      final frame = stored.frameAt(address);
      if (frame == null) return _say('This frame is on another server.');
      return _showOn(frame, photo, stored: stored, at: at, schedule: schedule);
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
          host: device.address,
        );
        if (frame == null) return false;
        if (!current()) return true;
        await client.show(frame, photo.id, at: at, schedule: schedule);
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
        return _say('Your server has no frames yet. Add one under Settings.');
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
    PhotoPlace? at,
    String? schedule,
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
      await server.use(
        at: address,
        (c) => c.show(frame, photo.id, at: at, schedule: schedule),
      );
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

  Future<void> _move(Set<int> photos) async {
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
    await _change(
      (c) => c.movePhotos(photos, target.id),
      'move the ${photos.length == 1 ? 'photo' : 'photos'}',
    );
  }

  Future<void> _delete(Set<int> photos) async {
    final one = photos.length == 1;
    final sure = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(
          one ? 'Delete this photo?' : 'Delete ${photos.length} photos?',
        ),
        content: Text(
          '${one ? 'It is' : 'They are'} deleted from your PhotoFrame server, '
          'for every frame.',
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
    await _change(
      (c) => c.deletePhotos(photos),
      'delete the ${one ? 'photo' : 'photos'}',
    );
  }

  Future<void> _change(
    Future<void> Function(ServerClient) change,
    String what,
  ) async {
    setState(() => _changing = true);
    try {
      await context.read<ServerProvider>().use(change);
      if (mounted) setState(_selected.clear);
    } on ServerException catch (e) {
      _say('Could not $what: ${e.message}');
    } finally {
      if (mounted) setState(() => _changing = false);
    }
    // An older server may have changed some of them before it failed
    if (mounted) await _load();
  }

  void _toggle(ServerPhoto photo) {
    if (_changing) return;
    setState(() {
      if (!_selected.remove(photo.id)) _selected.add(photo.id);
    });
  }

  /// What to do with the photos selected.
  Widget _selectionBar() => Card(
    elevation: 6,
    margin: EdgeInsets.zero,
    child: Padding(
      padding: const EdgeInsets.all(4),
      child: Row(
        children: [
          IconButton(
            icon: const Icon(Icons.close),
            tooltip: 'Stop selecting',
            onPressed: _changing ? null : () => setState(_selected.clear),
          ),
          Expanded(child: Text('${_selected.length} selected')),
          if (_changing)
            const Padding(
              padding: EdgeInsets.all(12),
              child: SizedBox.square(
                dimension: 24,
                child: CircularProgressIndicator(strokeWidth: 2),
              ),
            ),
          IconButton(
            icon: const Icon(Icons.select_all),
            tooltip: 'Select all',
            onPressed: _changing
                ? null
                : () => setState(
                    () => _selected.addAll([
                      for (final p in _photos)
                        if (p.isGallery) p.id,
                    ]),
                  ),
          ),
          if (_sources!.albums.any((a) => a.isGallery))
            IconButton(
              icon: const Icon(Icons.drive_file_move_outline),
              tooltip: 'Move selected',
              onPressed: _changing ? null : () => _move({..._selected}),
            ),
          IconButton(
            icon: const Icon(Icons.delete_outline),
            tooltip: 'Delete selected',
            onPressed: _changing ? null : () => _delete({..._selected}),
          ),
        ],
      ),
    ),
  );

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
    return PopScope(
      // Elsewhere the home screen asks [back]
      canPop: !widget.forFrame || _selected.isEmpty || !widget.active,
      onPopInvokedWithResult: (popped, _) {
        if (!popped && widget.forFrame) setState(_selected.clear);
      },
      child: Stack(
        children: [
          Column(
            children: [
              if (_sources case final sources?) ...[
                if (widget.forFrame) ...[
                  if (_frame case final frame? when frame.schedules.length > 1)
                    _scheduleChips(sources, frame),
                  if (!_elsewhere) _sourceBar(sources),
                ] else
                  _sourceChips(sources),
                if (_account case final account?) _accountBar(sources, account),
                if (_source != _none && _browsable) _albumChips(sources),
                if (_options case final chips when chips.isNotEmpty)
                  Align(
                    alignment: Alignment.centerLeft,
                    child: Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 16),
                      child: Wrap(spacing: 8, children: chips),
                    ),
                  ),
                if (_album case final album?
                    when !widget.forFrame && album.isGallery)
                  _albumBar(album)
                else if (!widget.forFrame &&
                    _source == ServerSources.gallery &&
                    (_pages?.total ?? 0) > 0)
                  _galleryBar(),
              ],
              Expanded(child: _content(context)),
            ],
          ),
          if (_selected.isNotEmpty)
            Positioned(left: 16, right: 16, bottom: 16, child: _selectionBar())
          // Elsewhere photos come from the source itself
          else if ((_source == _none || _source == ServerSources.gallery) &&
              !_elsewhere)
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
      ),
    );
  }

  /// The source looked at, and what it is to the frame.
  Widget _sourceBar(ServerSources sources) {
    final theme = Theme.of(context), schedule = _current;
    final who = _who;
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
                      _frame == null
                          ? 'This frame is not on your server yet'
                          : schedule == null
                          ? 'Your server does not know yet what this frame '
                                'shows'
                          : !schedule.served
                          ? _shows(schedule)
                          : _used && _looked != null
                          ? switch (_looked!.data.page(schedule.page)) {
                              final page? => '$who shows ${page.name}',
                              null => '$who has no page yet',
                            }
                          : _used && _shownAlbums.isNotEmpty
                          ? '$who shows the marked albums'
                          : _used
                          ? 'Shown by ${who.toLowerCase()}'
                          : schedule.key.isEmpty
                          ? '$who has no photos chosen yet'
                          : '$who shows ${sources.nameOf(schedule.key)}',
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
          if (_canUse && (!_used || _looked != null))
            FilledButton.tonal(
              onPressed:
                  _binding || _source == ServerSources.page && _looked == null
                  ? null
                  : _use,
              child: Text('Use for ${who.toLowerCase().substring(5)}'),
            )
          // A page has its own look: none of that is for it
          else if (_frame case final frame?
              when _source != ServerSources.page &&
                  (frame.frame.hasStyle || _used && !_canAddWidgets))
            OutlinedButton.icon(
              onPressed: () => Navigator.push(
                context,
                MaterialPageRoute<void>(
                  builder: (_) => PictureStyleScreen(frame: frame.frame),
                ),
              ),
              icon: const Icon(Icons.style_outlined, size: 18),
              label: const Text('Picture style'),
            ),
        ],
      ),
    );
  }

  /// What can be done with the pictures the schedule shows
  List<Widget> get _options => [
    if (_canAddWidgets)
      ActionChip(
        avatar: const Icon(Icons.add),
        label: const Text('Add date, weather or events'),
        onPressed: _binding ? null : _addWidgets,
      ),
    if (_current?.collage case final collage?
        when _used && _sources!.hasPhotos(_source))
      FilterChip(
        label: const Text('Collage'),
        tooltip:
            'Two portrait photos share a wide space, and two landscape photos '
            'a tall one',
        selected: collage,
        onSelected: _binding ? null : _saveCollage,
      ),
  ];

  /// Where a schedule that doesn't use the server gets its pictures.
  String _shows(FrameSchedule schedule) =>
      '$_who shows pictures from '
      '${schedule.from == PicturesFrom.storage ? 'the frame\'s own storage' : 'another web address'}'
      ', not from your server.';

  Widget _scheduleChips(ServerSources sources, FrameSources frame) => SizedBox(
    height: 52,
    child: SingleChildScrollView(
      scrollDirection: Axis.horizontal,
      padding: const EdgeInsets.symmetric(horizontal: 16),
      child: Row(
        spacing: 8,
        children: [
          for (final s in frame.schedules)
            ChoiceChip(
              key: s.id == _schedule ? _chip : null,
              label: Text('${s.when} · ${_from(sources, s)}'),
              selected: s.id == _schedule,
              onSelected: (_) => _follow(s),
            ),
        ],
      ),
    ),
  );

  static String _from(ServerSources sources, FrameSchedule schedule) =>
      switch (schedule.from) {
        PicturesFrom.storage => 'Frame storage',
        PicturesFrom.url => 'Web address',
        PicturesFrom.server =>
          schedule.key.isEmpty ? 'Nothing yet' : sources.nameOf(schedule.key),
      };

  final _albumRow = ScrollController();

  Widget _chips(List<Widget> children, {ScrollController? scroll}) => SizedBox(
    height: 52,
    child: ListView(
      controller: scroll,
      scrollDirection: Axis.horizontal,
      padding: const EdgeInsets.symmetric(horizontal: 16),
      children: [
        for (final child in children)
          Padding(padding: const EdgeInsets.only(right: 8), child: child),
      ],
    ),
  );

  /// The chip of the source or schedule shown, which may be out of sight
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
              onPressed: () => _look(_none),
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
    final marked = _shownAlbums;
    final albums = sources.albumsOf(_source, also: marked);
    if (albums.isEmpty && !gallery) return const SizedBox.shrink();
    String nameOf(ServerAlbum album) => several && album.connection.isNotEmpty
        ? '${album.name} · ${album.connection}'
        : album.name;
    return _chips([
      if (widget.forFrame) ...[
        FilterChip(
          label: const Text('All photos'),
          selected: marked.isEmpty,
          onSelected: (_) => marked.isEmpty ? null : _mark(const {}),
        ),
        // Those marked first
        for (final album in [
          ...albums.where((a) => marked.contains(a.id)),
          ...albums.where((a) => !marked.contains(a.id)),
        ])
          FilterChip(
            key: ValueKey(('album', album.id)),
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
    ], scroll: _albumRow);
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
    if (_elsewhere) {
      final canChange =
          _current!.id.isNotEmpty &&
          context.read<DeviceProvider>().config?.rotateSchedules != null;
      return Center(
        child: SingleChildScrollView(
          padding: const EdgeInsets.all(32),
          child: Column(
            spacing: 8,
            children: [
              Text(
                _shows(_current!),
                textAlign: TextAlign.center,
                style: TextStyle(
                  color: Theme.of(context).colorScheme.onSurfaceVariant,
                ),
              ),
              const SizedBox(height: 8),
              if (canChange)
                FilledButton.tonal(
                  onPressed: _toServer,
                  child: const Text('Use my server instead'),
                ),
              TextButton(
                onPressed: () => setState(() {
                  _chosen = true;
                  _load(again: false);
                }),
                child: const Text('Browse your server'),
              ),
            ],
          ),
        ),
      );
    }
    if (_source == ServerSources.page && _canUse) {
      final now = _current!;
      return PageShown(
        key: ValueKey(_schedule),
        frame: _frame!.frame,
        page: now.page,
        shown: _used,
        setups: now.setups,
        photos: _photosNow,
        looked: _looked,
        onLook: (page) => setState(() => _looked = page),
        onChange: _binding ? null : _savePage,
        onEdited: _load,
        onShow: _showOnPage,
      );
    }
    if (_source == ServerSources.ai && _used) {
      return _promptShown(_current!.prompt);
    }
    if (_current?.addresses case final addresses?
        when _source == ServerSources.web && _used) {
      return _addressesShown(addresses);
    }
    if (!_browsable) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(32),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            spacing: 16,
            children: [
              Text(
                _source == ServerSources.page
                    ? 'A page has photos and widgets: the date, the weather, '
                          'your calendar and more.'
                    : 'There is nothing to browse here: the server gets or '
                          'makes a picture each time a frame asks for one.',
                textAlign: TextAlign.center,
                style: TextStyle(
                  color: Theme.of(context).colorScheme.onSurfaceVariant,
                ),
              ),
              if (_source == ServerSources.web && _used)
                const Text(oldServerAddresses, textAlign: TextAlign.center),
            ],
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
          if (_overview) ...[
            _boxes(),
            _more(),
          ] else ...[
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
                    onTap: () => _selected.isEmpty || !photo.isGallery
                        ? _open(photo)
                        : _toggle(photo),
                    // The others belong to an account, not to the server
                    onLongPress: !photo.isGallery || _selected.isNotEmpty
                        ? null
                        : () {
                            HapticFeedback.selectionClick();
                            _toggle(photo);
                          },
                    child: SelectablePhoto(
                      selecting: _selected.isNotEmpty,
                      selected: _selected.contains(photo.id),
                      child: Hero(
                        tag: ServerThumbnail.tag(photo),
                        child: ClipRRect(
                          borderRadius: BorderRadius.circular(6),
                          child: ServerThumbnail(photo),
                        ),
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

  /// What else the photos can come from.
  Widget _more() => SliverPadding(
    // Room for the upload button
    padding: const EdgeInsets.only(top: 16, bottom: 88),
    sliver: SliverList.list(
      children: [
        ListTile(
          leading: const Icon(Icons.add_photo_alternate_outlined),
          title: const Text('Add a source'),
          subtitle: const Text('Immich, Google Photos, Synology and more'),
          trailing: const Icon(Icons.chevron_right),
          onTap: _addSource,
        ),
      ],
    ),
  );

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
    Widget box(String key, double side) => SizedBox(
      width: side,
      height: side + labels,
      child: InkWell(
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
                  final photo? => ServerThumbnail(photo),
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
              _sources!.nameInKind(key),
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
    );
    return SliverPadding(
      padding: const EdgeInsets.fromLTRB(16, 8, 16, 0),
      sliver: SliverToBoxAdapter(
        child: LayoutBuilder(
          builder: (context, space) {
            final width = space.maxWidth;
            // While it is laid out there may be no room yet
            if (width <= 2 * gap) return const SizedBox();
            final columns = (width / 240).ceil().clamp(2, 6);
            // Rounded down: a full row must not wrap
            final side = ((width - gap * (columns - 1)) / columns)
                .floorToDouble();
            // Kinds with few accounts share a row
            return Wrap(
              spacing: gap,
              runSpacing: 24,
              children: [
                for (final MapEntry(key: kind, value: keys)
                    in _sources!.kinds.entries)
                  SizedBox(
                    width:
                        side * math.min(keys.length, columns) +
                        gap * (math.min(keys.length, columns) - 1),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      spacing: 8,
                      children: [
                        Semantics(
                          header: true,
                          child: Text(
                            kind,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: theme.textTheme.titleMedium,
                          ),
                        ),
                        Wrap(
                          spacing: gap,
                          runSpacing: gap,
                          children: [for (final key in keys) box(key, side)],
                        ),
                      ],
                    ),
                  ),
              ],
            );
          },
        ),
      ),
    );
  }
}
