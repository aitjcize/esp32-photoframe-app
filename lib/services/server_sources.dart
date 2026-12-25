import 'package:flutter/foundation.dart';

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

/// Where the PhotoFrame server gets photos from. A source goes by a key: its
/// name, 'conn:' and the account's number, or 'any:' and the name for every
/// account of it.
class ServerSources {
  const ServerSources({required this.connections, required this.albums});

  final List<ServerConnection> connections;
  final List<ServerAlbum> albums;

  /// The server's own photos
  static const gallery = 'gallery';

  /// The key of [source], from the account [connection] or, if null, from all.
  String keyOf(String source, int? connection) {
    if (!_providers.containsKey(source)) return source;
    // An account removed since counts as none
    if (connection != null && connections.any((c) => c.id == connection)) {
      return 'conn:$connection';
    }
    final only = connections.where((c) => c.source == source);
    return only.length == 1 ? 'conn:${only.single.id}' : 'any:$source';
  }

  int? connectionOf(String key) =>
      key.startsWith('conn:') ? int.tryParse(key.substring(5)) : null;

  String sourceOf(String key) {
    if (key.startsWith('any:')) return key.substring(4);
    final id = connectionOf(key);
    if (id == null) return key;
    return connections.where((c) => c.id == id).firstOrNull?.source ?? '';
  }

  /// The sources to choose from, by key, for something that has [current].
  Map<String, String> sources(String current) => {
    if (current.isEmpty) '': "The frame's usual photos",
    ..._builtIn,
    for (final MapEntry(key: source, value: label) in _providers.entries) ...{
      for (final c in connections.where((c) => c.source == source))
        'conn:${c.id}': c.name.isEmpty || c.name == label
            ? label
            : '$label · ${c.name}',
      if (connections.where((c) => c.source == source).length > 1 ||
          current == 'any:$source')
        'any:$source': 'All of $label',
    },
    // From a newer server
    if (!_known(current)) current: current,
  };

  bool _known(String key) =>
      key.isEmpty ||
      _builtIn.containsKey(key) ||
      _providers.containsKey(sourceOf(key));

  String nameOf(String key) => sources(key)[key]!;

  /// Whether it has photos to browse, rather than making or fetching one when
  /// a frame asks.
  bool hasPhotos(String key) {
    final source = sourceOf(key);
    return source == gallery || _providers.containsKey(source);
  }

  /// The albums of [key] with something to show, and those in [also], newest
  /// first.
  List<ServerAlbum> albumsOf(String key, {Set<int> also = const {}}) => [
    for (final a in _allOf(key))
      if (a.isGallery || (a.synced && a.count > 0) || also.contains(a.id)) a,
  ]..sort(ServerAlbum.newestFirst);

  Iterable<ServerAlbum> _allOf(String key) {
    final source = sourceOf(key), account = connectionOf(key);
    return albums.where(
      (a) =>
          a.source == source && (account == null || a.connectionId == account),
    );
  }

  /// Those of [picked] that are [key]'s. The server keeps the ones picked of
  /// another account for when the frame returns to it.
  Set<int> pickedOf(String key, Set<int> picked) => {
    for (final a in _allOf(key))
      if (picked.contains(a.id)) a.id,
  };
}

/// Whether [url] is where a frame fetches from the server that has its
/// pictures at [imageUrl], and knows [urls] as its own.
bool isServerImageUrl(String url, String imageUrl, Set<String> urls) {
  if (urls.contains(url.trim())) return true;
  // Older firmware has its token there
  final u = url.trim().replaceFirst(RegExp(r'\?token=[^&#]*$'), '');
  final rest = u.length > imageUrl.length && u.startsWith('$imageUrl/')
      ? u.substring(imageUrl.length + 1)
      : null;
  return u == imageUrl || (rest != null && !rest.contains(RegExp(r'[/?#]')));
}

/// One of a frame's schedules that shows the server's photos.
typedef ServedSchedule = ({
  String id,
  String when,
  String key,
  String order,

  /// Whether the source and albums are its own, not the frame's usual ones
  bool own,

  /// Those picked of the source, of any account. None: all of its photos.
  Set<int> albums,
});

/// What has a pick of albums to itself: one schedule, or all those that go by
/// the frame's usual one.
typedef AlbumPick = ({List<ServedSchedule> schedules, Set<int> albums});

/// What a frame shows from the server.
class FrameSources {
  const FrameSources({
    required this.frame,
    required this.schedules,
    this.news = false,
  });

  final ServerFrame frame;

  /// Empty if it fetches nothing from the server, as far as that knows
  final List<ServedSchedule> schedules;

  /// Whether the server has yet to read these schedules from the frame
  final bool news;

  /// The keys of the sources it shows, each once
  Set<String> get keys => {for (final s in schedules) s.key};

  /// Whether each schedule can be given a source. Older firmware has none of
  /// its own to tell apart.
  bool get canChange =>
      schedules.isNotEmpty && schedules.every((s) => s.id.isNotEmpty);

  /// The picks of albums among the schedules that show [key].
  List<AlbumPick> picksOf(ServerSources sources, String key) {
    final shown = schedules.where((s) => s.key == key);
    final usual = [...shown.where((s) => !s.own)];
    AlbumPick pick(List<ServedSchedule> of) =>
        (schedules: of, albums: sources.pickedOf(key, of.first.albums));
    return [
      if (usual.isNotEmpty) pick(usual),
      for (final s in shown.where((s) => s.own)) pick([s]),
    ];
  }

  /// This with [albums] of [key] for [picks].
  FrameSources withAlbums(
    ServerSources sources,
    String key,
    List<AlbumPick> picks,
    Set<int> albums,
  ) {
    final changed = {for (final p in picks) ...p.schedules};
    return FrameSources(
      frame: frame,
      news: news,
      schedules: [
        for (final s in schedules)
          changed.contains(s)
              ? (
                  id: s.id,
                  when: s.when,
                  key: s.key,
                  order: s.order,
                  own: s.own,
                  albums: s.albums
                      .difference(sources.pickedOf(key, s.albums))
                      .union(albums),
                )
              : s,
      ],
    );
  }

  /// Tells the server the albums of [key], which [withAlbums] has set for the
  /// [schedules] with these [ids].
  Future<void> saveAlbums(
    ServerClient client,
    ServerSources sources,
    String key,
    Set<String> ids,
  ) async {
    final source = sources.sourceOf(key);
    if (news) await client.readFrame(frame);
    var usual = false;
    for (final s in schedules.where((s) => ids.contains(s.id))) {
      if (s.own) {
        await client.setScheduleAlbums(frame, s.id, source, [...s.albums]);
      } else if (!usual) {
        usual = true;
        await client.setFrameAlbums(frame, source, [...s.albums]);
      }
    }
  }

  /// Null if the server doesn't have the frame. [own] are the schedules on the
  /// frame itself, if it told.
  static Future<FrameSources?> load(
    ServerClient client,
    ServerSources sources, {
    required List<ServerFrame> frames,
    int? number,
    required String frameId,
    required String host,
    List<Map<String, dynamic>>? own,
  }) async {
    final frame = matchServerFrame(
      frames,
      number: number,
      frameId: frameId,
      host: host,
    );
    if (frame == null) return null;
    final address = client.imageUrl(), told = client.frameConfig(frame);
    await Future.wait<Object?>([address, told]);
    final imageUrl = await address, config = await told;
    final usual = sources.keyOf(frame.source, frame.connection);
    Future<Set<int>>? usualAlbums;
    Future<Set<int>> albums(ServerBinding? own) async {
      final source = own?.source ?? frame.source;
      if (!sources.hasPhotos(source)) return const {};
      if (own != null) {
        return {...await client.scheduleAlbums(frame, own.schedule, source)};
      }
      return usualAlbums ??= client
          .frameAlbums(frame, source)
          .then((ids) => ids.toSet());
    }

    bool served(Object? url) =>
        url is String && isServerImageUrl(url, imageUrl, config.urls);
    if (own ?? config.schedules case final schedules?) {
      Set<(Object?, Object?)> known(List<Map<String, dynamic>>? of) => {
        for (final s in of ?? const []) (s['id'], s['url']),
      };
      final cards = {
        for (final card in cardsFromSchedules(schedules)) card.id: card,
      };
      return FrameSources(
        frame: frame,
        news: !setEquals(known(schedules), known(config.schedules)),
        schedules: [
          for (final s in schedules)
            if (s['source'] == 'url' && served(s['url']))
              if (frame.bindings.where((b) => b.schedule == s['id']).firstOrNull
                  case final own?)
                (
                  id: own.schedule,
                  when: describeCard(cards[own.schedule]!),
                  key: sources.keyOf(own.source, own.connection),
                  order: own.order,
                  own: true,
                  albums: await albums(own),
                )
              else
                (
                  id: '${s['id'] ?? ''}',
                  when: describeCard(cards['${s['id'] ?? ''}']!),
                  key: usual,
                  order: frame.order,
                  own: false,
                  albums: await albums(null),
                ),
        ],
      );
    }
    return FrameSources(
      frame: frame,
      schedules: [
        if (served(config.imageUrl))
          (
            id: '',
            when: '',
            key: usual,
            order: frame.order,
            own: false,
            albums: await albums(null),
          ),
      ],
    );
  }

  /// Has the schedules with [ids] show the photos of [key] from now on, of
  /// [albums] if given, else of those it showed of them last.
  Future<void> use(
    ServerClient client,
    ServerSources sources,
    String key,
    Set<String> ids, {
    Set<int>? albums,
  }) async {
    // It drops what is set for a schedule it doesn't know
    if (news) await client.readFrame(frame);
    for (final s in schedules.where((s) => ids.contains(s.id))) {
      if (s.key == key) continue;
      await client.bindSchedule(
        frame,
        ServerBinding(
          schedule: s.id,
          source: sources.sourceOf(key),
          connection: sources.connectionOf(key),
          order: s.order,
        ),
      );
      if (albums == null || !sources.hasPhotos(key)) continue;
      final source = sources.sourceOf(key);
      final last = {...await client.scheduleAlbums(frame, s.id, source)};
      await client.setScheduleAlbums(frame, s.id, source, [
        ...last.difference(sources.pickedOf(key, last)),
        ...albums,
      ]);
    }
  }
}
