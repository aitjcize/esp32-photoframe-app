import 'package:flutter/foundation.dart';

import '../models/server.dart';
import 'cron.dart';
import 'picture_services.dart';
import 'server_client.dart';
import 'server_sources.dart';

/// What the PhotoFrame server can show in a frame's schedules, and what it
/// shows in them now.
class ServerSchedules extends ServerSources {
  ServerSchedules._({
    required this.frame,
    required this.imageUrl,
    required Set<String> urls,
    required super.connections,
    required super.albums,
    required Map<String, ServerPick> picks,
    required Map<String, String> before,
    required String token,
    required this.makers,
  }) : _urls = urls,
       _picks = picks,
       _before = before,
       _token = token;

  final ServerFrame frame;

  /// The services the server can make pictures with
  final Set<String> makers;

  /// Where a schedule fetches the server's photos
  final String imageUrl;
  final Set<String> _urls;

  /// By schedule ID, as the server and the frame have them
  final Map<String, ServerPick> _picks;
  final Map<String, String> _before;

  /// One the server knows for this frame; empty if none is
  String _token;

  /// Null if the server doesn't have the frame. Fails rather than leave out a
  /// selection it couldn't read, which would be saved as everything. [number]
  /// is the frame's on the server, if known.
  static Future<ServerSchedules?> load(
    ServerClient client, {
    int? number,
    required String frameId,
    required String host,
    required List<Map<String, dynamic>> schedules,
  }) async {
    final frame = matchServerFrame(
      await client.frames(),
      number: number,
      frameId: frameId,
      host: host,
    );
    if (frame == null) return null;
    final making = client.pictureMakers();
    final (imageUrl, urls, connections, albums) = await _all(
      client.imageUrl(),
      client.frameUrls(frame),
      client.connections(),
      client.allAlbums(),
    );
    final sources = ServerSources(connections: connections, albums: albums);
    final ids = {for (final s in schedules) s['id']};
    final makers = await making;
    final picks = <String, ServerPick>{};
    for (final b in frame.bindings.where((b) => ids.contains(b.schedule))) {
      picks[b.schedule] = ServerPick(
        sources.keyOf(b.source, b.connection),
        order: b.order,
        albums: await client.scheduleAlbums(frame, b.schedule),
        prompt: usablePrompt(
          b.prompt == null || b.prompt!.text.isEmpty ? frame.prompt : b.prompt!,
          makers,
        ),
        addresses:
            (b.addresses?.isNotEmpty == true ? b.addresses : frame.addresses)
                ?.join('\n'),
      );
    }
    String text(Map<String, dynamic> s, String key) =>
        s[key] is String ? (s[key] as String).trim() : '';
    return ServerSchedules._(
      frame: frame,
      makers: makers,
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

  String labelOf(ServerPick pick) => 'Server: ${nameOf(pick.source)}';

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

  /// One of [source] for a schedule that had none
  ServerPick _newPick(String source) => ServerPick(
    source,
    prompt: usablePrompt(frame.prompt, makers),
    addresses: frame.addresses?.join('\n'),
  );

  bool isServerUrl(String url) => isServerImageUrl(url, imageUrl, _urls);

  /// Notes which of [cards] show the server's photos.
  void adopt(List<ScheduleCard> cards) {
    for (final card in cards) {
      if (card.source == 'url' && isServerUrl(card.url)) {
        card.pick ??= _picks[card.id]?.copy() ?? _newPick('');
      }
    }
  }

  /// Turns [card] to the server's photos.
  void use(ScheduleCard card, List<ScheduleCard> cards) {
    card
      ..pick = card.lastPick ?? _picks[card.id]?.copy() ?? _newPick('gallery')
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
    ..lastPick = card.pick ?? card.lastPick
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
  /// read them first, unless it [hasThem]: it drops what is set for a schedule
  /// at another URL. It also reads a frame that was just given its status
  /// update URL ([gotStatusUrl]), to know that later if the owner clears it.
  Future<void> store(
    ServerClient client,
    List<ScheduleCard> cards, {
    bool hasThem = false,
    bool gotStatusUrl = false,
  }) async {
    final changed = [
      for (final card in cards)
        if (card.pick case final pick?
            when pick.source.isNotEmpty &&
                (!pick.sameAs(_picks[card.id]) ||
                    _before[card.id] != card.url.trim()))
          (card, pick),
    ];
    if (changed.isEmpty) {
      if (hasThem || !gotStatusUrl) return;
      try {
        await client.readFrame(frame);
      } on ServerException catch (e) {
        debugPrint('Reading the frame: $e'); // It does with a later picture
      }
      return;
    }
    if (!hasThem) await client.readFrame(frame);
    for (final (card, pick) in changed) {
      final source = sourceOf(pick.source);
      await client.bindSchedule(
        frame,
        ServerBinding(
          schedule: card.id,
          source: source,
          connection: connectionOf(pick.source),
          order: pick.order,
          prompt: usesAi(pick) ? pick.prompt : null,
          addresses: switch (pick.addresses) {
            final text? when usesWeb(pick) => addressesIn(text),
            _ => null,
          },
        ),
      );
      if (ordered(pick)) {
        // The server refuses albums of another source
        final others = {
          for (final a in albums)
            if (a.source != source) a.id,
        };
        await client.setScheduleAlbums(frame, card.id, source, [
          for (final id in pick.albums)
            if (!others.contains(id)) id,
        ]);
      }
    }
  }
}

/// The status update URL next to [imageUrl], on a PhotoFrame server.
String? statusUrlFor(String imageUrl) {
  // As written: Uri would change the host's case and drop a default port, and
  // it is compared with what the server made of the same address
  final base = RegExp(
    r'^(https?://[^/?#]+(?:/[^?#]*)?)/image(?:/[^/?#]*)?(?:[?#].*)?$',
    caseSensitive: false,
  ).firstMatch(imageUrl.trim())?[1];
  if (base == null) return null;
  final status = '$base/api/frame-status';
  return status.length < 256 ? status : null; // All the frame takes
}

/// The status update URL of a frame whose schedules change from [before] to
/// [after], in which it is [current]; null to leave it. As on the server: the
/// server's is filled in when a schedule starts to use it ([shown] are its
/// image URLs there) and may manage the frame, and moves with it. It stays
/// without one, and goes when another server's schedule takes over. An empty one
/// was cleared by the owner if the server [filled] it in before.
String? newStatusUrl(
  String? current,
  List<Map<String, dynamic>> before,
  List<Map<String, dynamic>> after, {
  Set<String> shown = const {},
  bool? filled,
}) {
  if (current == null) return null; // Older firmware
  // Next to the image URLs, and whether that schedule may manage the frame
  Iterable<({String url, String status, bool managed, bool login})> urls(
    List<Map<String, dynamic>> list,
  ) => [
    for (final s in list)
      if (s case {'source': 'url', 'url': final String url})
        if (statusUrlFor(url) case final status?)
          (
            url: url.trim(),
            status: status,
            managed: s['manage_config'] == true,
            login:
                (s['access_token'] ?? '') != '' ||
                RegExp(r'[?&]token=[^&#]').hasMatch(url),
          ),
  ];
  final had = urls(before), has = urls(after);
  final ours = [
    for (final u in has)
      if (u.managed && shown.contains(u.url)) u.status,
  ];
  if (current.isEmpty) {
    if (filled == true) return null;
    // From a server that doesn't tell: left empty by the owner, if the frame
    // used it before
    final offered = {
      if (filled == null)
        for (final u in had)
          if (u.managed) u.status,
    };
    return ours.where((status) => !offered.contains(status)).firstOrNull;
  }
  if (!had.any((u) => u.status == current)) return null;
  // Still in use, by the server or another one
  if (has.any(
    (u) => u.status == current && (u.managed || !shown.contains(u.url)),
  )) {
    return null;
  }
  if (ours.isNotEmpty) return ours.first;
  final left = !has.any((u) => shown.contains(u.url) || u.status == current);
  return left && has.any((u) => u.login) ? '' : null;
}

/// Edited schedules that show the server's photos, still to be saved.
class ServerScheduleEdit {
  const ServerScheduleEdit(this.server, this.cards);
  final ServerSchedules server;
  final List<ScheduleCard> cards;
}
