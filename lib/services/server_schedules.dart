import '../models/server.dart';
import 'cron.dart';
import 'server_client.dart';

const _builtIn = {
  'gallery': 'Gallery',
  'url_proxy': 'URL Proxy',
  'ai_generation': 'AI Generation',
  'fractal': 'Fractal',
  'dla': 'DLA',
};

const _providers = {
  'immich': 'Immich',
  'nextcloud_memories': 'Nextcloud Memories',
  'synology_photos': 'Synology Photos',
  'google_photos': 'Google Photos',
  'unsplash': 'Unsplash',
  'pexels': 'Pexels',
};

/// What the PhotoFrame server can show in a frame's schedules, and what it
/// shows in them now.
class ServerSchedules {
  ServerSchedules._({
    required this.frame,
    required this.imageUrl,
    required Set<String> urls,
    required List<ServerConnection> connections,
    required List<ServerAlbum> albums,
    required Map<String, ServerPick> picks,
    required Map<String, String> before,
    required String token,
  }) : _urls = urls,
       _connections = connections,
       _albums = albums,
       _picks = picks,
       _before = before,
       _token = token;

  final ServerFrame frame;

  /// Where a schedule fetches the server's photos
  final String imageUrl;
  final Set<String> _urls;
  final List<ServerConnection> _connections;
  final List<ServerAlbum> _albums;

  /// By schedule ID, as the server and the frame have them
  final Map<String, ServerPick> _picks;
  final Map<String, String> _before;

  /// One the server knows for this frame; empty if none is
  String _token;

  /// Null if the server doesn't have the frame. Fails rather than leave out a
  /// selection it couldn't read, which would be saved as everything.
  static Future<ServerSchedules?> load(
    ServerClient client, {
    required String frameId,
    required String host,
    required List<Map<String, dynamic>> schedules,
  }) async {
    final frame = matchServerFrame(
      await client.frames(),
      frameId: frameId,
      host: host,
    );
    if (frame == null) return null;
    final (imageUrl, urls, connections, albums) = await _all(
      client.imageUrl(),
      client.frameUrls(frame),
      client.connections(),
      client.allAlbums(),
    );
    final ids = {for (final s in schedules) s['id']};
    final picks = <String, ServerPick>{};
    for (final b in frame.bindings.where((b) => ids.contains(b.schedule))) {
      picks[b.schedule] = ServerPick(
        _keyOf(b, connections),
        order: b.order,
        albums: _providers.containsKey(b.source) || b.source == 'gallery'
            ? await client.scheduleAlbums(frame, b.schedule, b.source)
            : null,
      );
    }
    String text(Map<String, dynamic> s, String key) =>
        s[key] is String ? (s[key] as String).trim() : '';
    return ServerSchedules._(
      frame: frame,
      imageUrl: imageUrl,
      urls: urls,
      connections: connections,
      albums: albums,
      picks: picks,
      before: {
        for (final s in schedules)
          if (s['source'] == 'url') text(s, 'id'): text(s, 'url'),
      },
      token: schedules
          .where((s) => urls.contains(text(s, 'url')))
          .map((s) => text(s, 'access_token'))
          .firstWhere((t) => t.isNotEmpty, orElse: () => ''),
    );
  }

  /// Waits for all four, and fails as the first that did.
  static Future<(A, B, C, D)> _all<A, B, C, D>(
    Future<A> a,
    Future<B> b,
    Future<C> c,
    Future<D> d,
  ) async {
    await Future.wait<Object?>([a, b, c, d]);
    return (await a, await b, await c, await d);
  }

  static String _keyOf(ServerBinding b, List<ServerConnection> connections) {
    if (!_providers.containsKey(b.source)) return b.source;
    final id = b.connection;
    // An account removed since counts as none
    if (id != null && connections.any((c) => c.id == id)) return 'conn:$id';
    final only = connections.where((c) => c.source == b.source);
    return only.length == 1 ? 'conn:${only.single.id}' : 'any:${b.source}';
  }

  int? _connectionOf(String key) =>
      key.startsWith('conn:') ? int.tryParse(key.substring(5)) : null;

  String _sourceOf(String key) {
    if (key.startsWith('any:')) return key.substring(4);
    final id = _connectionOf(key);
    if (id == null) return key;
    return _connections.where((c) => c.id == id).firstOrNull?.source ?? '';
  }

  /// The sources to choose from, by [ServerPick.source], for a schedule that
  /// has [current].
  Map<String, String> sources(String current) => {
    if (current.isEmpty) '': "The frame's usual photos",
    ..._builtIn,
    for (final MapEntry(key: source, value: label) in _providers.entries) ...{
      for (final c in _connections.where((c) => c.source == source))
        'conn:${c.id}': c.name.isEmpty || c.name == label
            ? label
            : '$label · ${c.name}',
      if (_connections.where((c) => c.source == source).length > 1 ||
          current == 'any:$source')
        'any:$source': 'All of $label',
    },
    // From a newer server
    if (!_known(current)) current: current,
  };

  bool _known(String key) =>
      key.isEmpty ||
      _builtIn.containsKey(key) ||
      _providers.containsKey(_sourceOf(key));

  String labelOf(ServerPick pick) =>
      'Server: ${sources(pick.source)[pick.source]}';

  /// Whether [pick]'s source has photos to put in an order, and albums.
  bool ordered(ServerPick pick) {
    final source = _sourceOf(pick.source);
    return source == 'gallery' || _providers.containsKey(source);
  }

  /// The albums [pick] can choose from, those it has included.
  List<ServerAlbum> albumsFor(ServerPick pick) {
    final source = _sourceOf(pick.source), account = _connectionOf(pick.source);
    return [
      for (final a in _albums)
        if (a.source == source &&
            (account == null || a.connectionId == account) &&
            (a.isGallery || a.synced || pick.albums.contains(a.id)))
          a,
    ];
  }

  /// Whether [pick] shows every photo of its source. As on the server, only
  /// the albums listed count: those picked of another account are kept for
  /// when the schedule returns to it.
  bool showsAll(ServerPick pick) =>
      !albumsFor(pick).any((a) => pick.albums.contains(a.id));

  void showAll(ServerPick pick) {
    final listed = {for (final a in albumsFor(pick)) a.id};
    pick.albums.removeWhere(listed.contains);
  }

  void setSource(ServerPick pick, String source) {
    // Another kind of source has none of these albums
    if (_sourceOf(source) != _sourceOf(pick.source)) pick.albums = [];
    pick.source = source;
  }

  bool isServerUrl(String url) {
    final u = url.trim();
    if (_urls.contains(u)) return true;
    final rest = u.length > imageUrl.length && u.startsWith('$imageUrl/')
        ? u.substring(imageUrl.length + 1)
        : null;
    return u == imageUrl || (rest != null && !rest.contains(RegExp(r'[/?#]')));
  }

  /// Notes which of [cards] show the server's photos.
  void adopt(List<ScheduleCard> cards) {
    for (final card in cards) {
      if (card.source == 'url' && isServerUrl(card.url)) {
        card.pick ??= _picks[card.id]?.copy() ?? ServerPick('');
      }
    }
  }

  /// Turns [card] to the server's photos.
  void use(ScheduleCard card, List<ScheduleCard> cards) {
    card
      ..pick = _picks[card.id]?.copy() ?? ServerPick('gallery')
      ..source = 'url'
      ..url = _before[card.id] != null && isServerUrl(_before[card.id]!)
          ? _before[card.id]!
          : imageUrl
      // Were for another server
      ..accessToken = ''
      ..headerKey = ''
      ..headerValue = ''
      ..manageConfig = true;
    // Unless the owner turned that off for the other schedules
    adoptManageConfig(cards, card);
  }

  /// Turns [card] away from the server, whose token goes nowhere else.
  static void leave(ScheduleCard card) => card
    ..pick = null
    ..url = ''
    ..accessToken = ''
    ..manageConfig = false;

  /// Gives the schedules a token, before the frame gets them.
  Future<void> prepare(ServerClient client, List<ScheduleCard> cards) async {
    for (final card in cards) {
      if (card.pick == null || card.accessToken.isNotEmpty) continue;
      if (_token.isEmpty) _token = await client.frameToken(frame);
      card.accessToken = _token;
    }
  }

  /// Tells the server what to show, once the frame has the schedules. It must
  /// read them first: it drops what is set for a schedule at another URL.
  Future<void> store(ServerClient client, List<ScheduleCard> cards) async {
    final changed = [
      for (final card in cards)
        if (card.pick case final pick?
            when pick.source.isNotEmpty &&
                (!pick.sameAs(_picks[card.id]) ||
                    _before[card.id] != card.url.trim()))
          (card, pick),
    ];
    if (changed.isEmpty) return;
    await client.readFrame(frame);
    for (final (card, pick) in changed) {
      final source = _sourceOf(pick.source);
      await client.bindSchedule(
        frame,
        ServerBinding(
          schedule: card.id,
          source: source,
          connection: _connectionOf(pick.source),
          order: pick.order,
        ),
      );
      if (ordered(pick)) {
        await client.setScheduleAlbums(frame, card.id, source, pick.albums);
      }
    }
  }
}

/// Edited schedules that show the server's photos, still to be saved.
class ServerScheduleEdit {
  const ServerScheduleEdit(this.server, this.cards);
  final ServerSchedules server;
  final List<ScheduleCard> cards;
}
