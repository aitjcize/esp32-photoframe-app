import 'package:flutter/foundation.dart';

import '../models/config.dart';
import '../models/page.dart';
import '../models/server.dart';
import 'cron.dart';
import 'server_client.dart';

const _builtIn = {
  'gallery': 'Gallery',
  'url_proxy': 'Web addresses',
  ServerSources.ai: 'AI generation',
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

/// Not of photos, but an account like theirs
const _calendar = 'google_calendar';

/// Where the PhotoFrame server gets photos from. A source goes by a key: its
/// name, 'conn:' and the account's number, or 'any:' and the name for every
/// account of it.
class ServerSources {
  const ServerSources({
    required this.connections,
    required this.albums,
    this.pages = false,
  });

  final List<ServerConnection> connections;
  final List<ServerAlbum> albums;

  /// Whether the server is new enough to be told which page to show
  final bool pages;

  /// The key of the pages of widgets
  static const page = 'page';

  /// The key of the pictures the server makes with AI
  static const ai = 'ai_generation', web = 'url_proxy';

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
    if (pages || current == page) page: kindOf(page),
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
      key == page ||
      _builtIn.containsKey(key) ||
      _providers.containsKey(sourceOf(key));

  /// The keys of what has photos to browse, by kind.
  Map<String, List<String>> get kinds => {
    'Built-in': const [gallery],
    for (final MapEntry(key: source, value: label) in _providers.entries)
      if (connections.where((c) => c.source == source).toList() case final of
          when of.isNotEmpty)
        label: [for (final c in of) 'conn:${c.id}'],
  };

  /// What [key] is called below the name of its kind.
  String nameInKind(String key) {
    final id = connectionOf(key), kind = kindOf(sourceOf(key));
    final name = connections.where((c) => c.id == id).firstOrNull?.name ?? '';
    return name.isEmpty ? kind : name;
  }

  String nameOf(String key) => sources(key)[key]!;

  /// The account [key] is, if the server copies albums of it that the owner
  /// chooses.
  ServerConnection? albumAccount(String key) =>
      _account(key, const {'immich', 'nextcloud_memories', 'synology_photos'});

  /// The same if it copies what it finds for topics.
  ServerConnection? topicAccount(String key) =>
      _account(key, const {'unsplash', 'pexels'});

  ServerConnection? _account(String key, Set<String> of) {
    final id = connectionOf(key);
    return connections
        .where((c) => c.id == id && of.contains(c.source))
        .firstOrNull;
  }

  /// What a kind of source is called.
  static String kindOf(String source) =>
      _providers[source] ??
      _builtIn[source] ??
      switch (source) {
        page => 'Page',
        _calendar => 'Google Calendar',
        _ => source,
      };

  /// Whether it has photos to browse, rather than making or fetching one when
  /// a frame asks.
  bool hasPhotos(String key) => canBrowse(sourceOf(key));

  static bool canBrowse(String source) =>
      source == gallery || _providers.containsKey(source);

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

  /// Whether [pick]'s source has photos to put in an order, and albums.
  bool ordered(ServerPick pick) => hasPhotos(pick.source);

  /// The albums [pick] can choose from, those it has included.
  List<ServerAlbum> albumsFor(ServerPick pick) {
    final source = sourceOf(pick.source), account = connectionOf(pick.source);
    return [
      for (final a in albums)
        if (a.source == source &&
            (account == null || a.connectionId == account) &&
            (a.isGallery || a.synced || pick.albums.contains(a.id)))
          a,
    ];
  }

  /// The albums listed that [pick] shows, empty for all.
  Set<int> chosen(ServerPick pick) => {
    for (final a in albumsFor(pick))
      if (pick.albums.contains(a.id)) a.id,
  };

  /// Whether [pick] shows every photo of its source. As on the server, only
  /// the albums listed count: those picked of another account are kept for
  /// when the schedule returns to it.
  bool showsAll(ServerPick pick) => chosen(pick).isEmpty;

  void showAll(ServerPick pick) {
    final listed = {for (final a in albumsFor(pick)) a.id};
    pick.albums.removeWhere(listed.contains);
  }

  /// Whether the server makes the pictures of [pick] with AI.
  static bool usesAi(ServerPick pick) => pick.source == ServerSources.ai;

  /// Whether [pick] shows pictures at web addresses.
  static bool usesWeb(ServerPick pick) => pick.source == ServerSources.web;

  /// Those of [picked] that are [key]'s. The server keeps the ones picked of
  /// another account for when the frame returns to it.
  Set<int> pickedOf(String key, Set<int> picked) => {
    for (final a in _allOf(key))
      if (picked.contains(a.id)) a.id,
  };
}

/// Of a server without pages to set up from here
const oldServerPages = 'To set up pages here, update your PhotoFrame server.';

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

/// Whether the frame with [config], [frameId] and [host] changes its picture
/// by itself to one of the server's.
Future<bool> rotatesFromServer(
  ServerClient client,
  DeviceConfig config, {
  required String frameId,
  required String host,
}) async {
  if (!config.autoRotate) return false;
  final urls = switch (config.rotateSchedules) {
    final schedules? => [
      for (final s in schedules)
        if (s case {'source': 'url', 'url': final String url}) url,
    ],
    null => [if (config.rotationMode == 'url') config.imageUrl],
  };
  if (urls.isEmpty) return false;
  final frame = matchServerFrame(
    await client.frames(),
    frameId: frameId,
    host: host,
  );
  if (frame == null) return false;
  final address = client.imageUrl(), known = client.frameUrls(frame);
  await Future.wait<Object?>([address, known]);
  final imageUrl = await address, own = await known;
  return urls.any((url) => isServerImageUrl(url, imageUrl, own));
}

/// Where a schedule gets its pictures.
enum PicturesFrom { server, storage, url }

/// One of a frame's schedules.
class FrameSchedule {
  const FrameSchedule({
    required this.id,
    this.when = '',
    this.cron = const [],
    this.from = PicturesFrom.server,
    this.key = '',
    this.order = 'random',
    this.collage,
    this.own = false,
    this.albums = const {},
    this.kept = const {},
    this.prompt = noPrompt,
    this.addresses,
    this.page,
    this.setups = const {},
  });

  /// Empty for firmware without schedules: the frame itself
  final String id;
  final String when;
  final List<String> cron;
  final PicturesFrom from;

  /// The source on the server, and the order of its photos
  final String key;
  final String order;

  /// Whether two of them go together. Null if the server is too old for that.
  final bool? collage;

  /// Whether the source and albums are its own, not the frame's usual ones
  final bool own;

  /// Those picked of the source, of any account. None: all of its photos.
  final Set<int> albums;

  /// Those it has of every source, for when it returns to one. If it goes by
  /// the frame's usual source, it starts from the albums of that.
  final Set<int> kept;

  /// What the server makes for it with AI
  final FramePrompt prompt;

  /// On the web, of its pictures. Null if the server is too old for that.
  final List<String>? addresses;

  /// The page it shows, and what it has on each it showed so far
  final int? page;
  final Map<int, Spots> setups;

  bool get served => from == PicturesFrom.server;

  FrameSchedule copyWith({
    bool? collage,
    bool? own,
    Set<int>? albums,
    Set<int>? kept,
    int? page,
    Map<int, Spots>? setups,
  }) => FrameSchedule(
    id: id,
    when: when,
    cron: cron,
    from: from,
    key: key,
    order: order,
    collage: collage ?? this.collage,
    own: own ?? this.own,
    albums: albums ?? this.albums,
    kept: kept ?? this.kept,
    prompt: prompt,
    addresses: addresses,
    page: page ?? this.page,
    setups: setups ?? this.setups,
  );
}

/// A page to show, and what is on it there.
typedef PageChoice = ({int page, Spots spots});

/// What the schedule [id] of [frame] has on the pages it showed, by page. One
/// without its [own] source goes by the frame's.
Map<int, Spots> setupsOf(ServerFrame frame, String id, {required bool own}) => {
  for (final s in frame.pageSetups)
    if (s.schedule == id) s.page: s.spots,
  if (!own)
    for (final s in frame.pageSetups)
      if (s.schedule.isEmpty) s.page: s.spots,
};

/// What a frame shows, from the server or not.
class FrameSources {
  const FrameSources({
    required this.frame,
    required this.schedules,
    this.news = false,
  });

  final ServerFrame frame;

  /// Empty if the server doesn't know
  final List<FrameSchedule> schedules;

  /// Whether the server has yet to read these schedules from the frame
  final bool news;

  FrameSchedule? of(String? id) =>
      schedules.where((s) => s.id == id).firstOrNull;

  /// The schedule that changes the picture next.
  FrameSchedule? next(DateTime now) {
    FrameSchedule? first;
    DateTime? soonest;
    for (final s in schedules) {
      final run = nextRuns(s.cron, from: now, count: 1).firstOrNull;
      if (first != null &&
          (run == null || (soonest != null && !run.isBefore(soonest)))) {
        continue;
      }
      first = s;
      soonest = run;
    }
    return first;
  }

  /// Whether changing the frame's usual albums changes those of [schedule]
  /// alone.
  bool _hasUsual(FrameSchedule schedule) =>
      !schedule.own && schedules.where((s) => s.served && !s.own).length == 1;

  /// This with the schedule [id] changed.
  FrameSources _changed(
    String id,
    FrameSchedule Function(FrameSchedule) change,
  ) => FrameSources(
    frame: frame,
    news: news,
    schedules: [for (final s in schedules) s.id == id ? change(s) : s],
  );

  /// This with [albums] of its source for the schedule [id].
  FrameSources withAlbums(ServerSources sources, String id, Set<int> albums) =>
      _changed(
        id,
        (s) => s.copyWith(
          own: !_hasUsual(s),
          albums: _with(sources, s.key, s.albums, albums),
          kept: _with(sources, s.key, s.kept, albums),
        ),
      );

  /// This with [page] as set up there for the schedule [id], which shows one.
  FrameSources withPage(String id, PageChoice page) => _changed(
    id,
    (s) => s.copyWith(
      own: s.own || id.isNotEmpty,
      page: page.page,
      setups: {...s.setups, page.page: page.spots},
    ),
  );

  /// This with collages [on] or off for the schedule [id].
  FrameSources withCollage(String id, bool on) =>
      _changed(id, (s) => s.copyWith(own: s.own || id.isNotEmpty, collage: on));

  /// [last] with [albums] of [key]: those of another account stay.
  static Set<int> _with(
    ServerSources sources,
    String key,
    Set<int> last,
    Set<int> albums,
  ) => {...last.difference(sources.pickedOf(key, last)), ...albums};

  Future<void> _bind(
    ServerClient client,
    ServerSources sources,
    FrameSchedule schedule,
    String key, {
    FramePrompt? prompt,
    List<String>? addresses,
    PageChoice? page,
    bool? collage,
  }) => client.bindSchedule(
    frame,
    ServerBinding(
      schedule: schedule.id,
      source: sources.sourceOf(key),
      connection: sources.connectionOf(key),
      order: schedule.order,
      collage: sources.hasPhotos(key) ? collage ?? schedule.collage : null,
      prompt: prompt,
      addresses: addresses,
      page: page?.page,
      spots: page?.spots,
    ),
  );

  /// Has the schedule [id] show [albums] of its source.
  Future<void> setAlbums(
    ServerClient client,
    ServerSources sources,
    String id,
    Set<int> albums,
  ) async {
    final s = of(id)!, source = sources.sourceOf(s.key);
    final all = [..._with(sources, s.key, s.albums, albums)];
    // The server drops what is set for a schedule it doesn't know
    if (news) await client.readFrame(frame);
    if (_hasUsual(s)) return client.setFrameAlbums(frame, source, all);
    // The others go on with the usual ones
    if (!s.own) await _bind(client, sources, s, s.key);
    await client.setScheduleAlbums(frame, id, source, all);
  }

  /// Has the schedule [id], which shows photos, put two together or not.
  Future<void> setCollage(
    ServerClient client,
    ServerSources sources,
    String id,
    bool on,
  ) async {
    if (id.isEmpty) {
      await client.updateFrame(frame, {'enable_collage': on});
      return;
    }
    final s = of(id)!;
    if (news) await client.readFrame(frame);
    await _bind(client, sources, s, s.key, collage: on);
    if (s.own) return;
    // The usual ones, which it has no more
    await client.setScheduleAlbums(frame, id, sources.sourceOf(s.key), [
      ...s.albums,
    ]);
  }

  /// Has the server make [prompt] for the schedule [id], which shows that.
  Future<void> setPrompt(
    ServerClient client,
    ServerSources sources,
    String id,
    FramePrompt prompt,
  ) async {
    if (id.isEmpty) return client.setPrompt(frame, prompt);
    if (news) await client.readFrame(frame);
    await _bind(client, sources, of(id)!, ServerSources.ai, prompt: prompt);
  }

  /// Has the schedule [id], which shows web addresses, show [addresses].
  Future<void> setAddresses(
    ServerClient client,
    ServerSources sources,
    String id,
    List<String> addresses,
  ) async {
    if (id.isEmpty) return client.setAddresses(frame, addresses);
    if (news) await client.readFrame(frame);
    await _bind(
      client,
      sources,
      of(id)!,
      ServerSources.web,
      addresses: addresses,
    );
  }

  /// Has the schedule [id], which shows a page, show [page] as set up there.
  Future<void> setPage(
    ServerClient client,
    ServerSources sources,
    String id,
    PageChoice page,
  ) async {
    if (id.isEmpty) {
      await client.updateFrame(frame, {
        'page_id': page.page,
        'page_spots': spotsJson(page.spots),
      });
      return;
    }
    if (news) await client.readFrame(frame);
    await _bind(client, sources, of(id)!, ServerSources.page, page: page);
  }

  /// Has the schedule [id] show the photos of [key] from now on, of [albums]
  /// or all if none, or what [prompt] says, or [addresses], or [page].
  Future<void> use(
    ServerClient client,
    ServerSources sources,
    String key,
    String id, {
    required Set<int> albums,
    FramePrompt? prompt,
    List<String>? addresses,
    PageChoice? page,
  }) async {
    if (news) await client.readFrame(frame);
    await _bind(
      client,
      sources,
      of(id)!,
      key,
      prompt: prompt,
      addresses: addresses,
      page: page,
    );
    if (!sources.hasPhotos(key)) return;
    // Also as it had them: the server may have others by now
    final source = sources.sourceOf(key);
    final last = {...await client.scheduleAlbums(frame, id, source)};
    await client.setScheduleAlbums(frame, id, source, [
      ..._with(sources, key, last, albums),
    ]);
  }

  /// Has the schedule [id] show the frame's usual photos again.
  Future<void> useUsual(ServerClient client, String id) async {
    if (news) await client.readFrame(frame);
    await client.bindSchedule(
      frame,
      ServerBinding(schedule: id, source: '', order: of(id)!.order),
    );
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
    Future<Set<int>>? usualAlbums;
    Future<Set<int>> albums() async => !sources.hasPhotos(frame.source)
        ? const {}
        : await (usualAlbums ??= client
              .frameAlbums(frame, frame.source)
              .then((ids) => ids.toSet()));

    Future<FrameSchedule> schedule(
      Object? url, {
      String id = '',
      String when = '',
      List<String> cron = const [],
    }) async {
      if (url is! String || !isServerImageUrl(url, imageUrl, config.urls)) {
        return FrameSchedule(
          id: id,
          when: when,
          cron: cron,
          from: url == null ? PicturesFrom.storage : PicturesFrom.url,
        );
      }
      final own = frame.bindings.where((b) => b.schedule == id).firstOrNull;
      final prompt = own?.prompt;
      final kept = own == null
          ? await albums()
          : {...await client.scheduleAlbums(frame, own.schedule)};
      return FrameSchedule(
        id: id,
        when: when,
        cron: cron,
        key: own == null
            ? sources.keyOf(frame.source, frame.connection)
            : sources.keyOf(own.source, own.connection),
        order: own?.order ?? frame.order,
        collage: frame.collageOf(own),
        own: own != null,
        albums: own == null ? kept : sources.pickedOf(own.source, kept),
        kept: kept,
        prompt: prompt == null || prompt.text.isEmpty ? frame.prompt : prompt,
        addresses: own?.addresses?.isNotEmpty == true
            ? own!.addresses
            : frame.addresses,
        page: own == null ? frame.page : own.page,
        setups: setupsOf(frame, id, own: own != null),
      );
    }

    final schedules = own ?? config.schedules, url = config.imageUrl;
    Set<(Object?, Object?)> known(List<Map<String, dynamic>>? of) => {
      for (final s in of ?? const []) (s['id'], s['url']),
    };
    return FrameSources(
      frame: frame,
      news:
          schedules != null &&
          !setEquals(known(schedules), known(config.schedules)),
      schedules: [
        // An empty list would become a new schedule to edit
        if (schedules != null && schedules.isEmpty)
          ...const <FrameSchedule>[]
        else if (schedules != null)
          for (final card in cardsFromSchedules(schedules))
            await schedule(
              card.source == 'url' ? card.url : null,
              id: card.id,
              when: shortCard(card),
              cron: compileCard(card),
            )
        else if (url != null)
          await schedule(url.isEmpty ? null : url),
      ],
    );
  }
}
