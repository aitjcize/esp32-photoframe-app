import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:http/http.dart' as http;

import '../models/added_widget.dart';
import '../models/page.dart';
import '../models/server.dart';
import 'hostname.dart';

class ServerException implements Exception {
  const ServerException(this.message, {this.status});

  final String message;

  /// Null when the server didn't answer
  final int? status;

  @override
  String toString() => message;
}

/// Nothing answered at the server's address.
class ServerUnreachableException extends ServerException {
  ServerUnreachableException(this.address)
    : super(
        "Can't reach your PhotoFrame server at "
        '${address.hasPort ? '${address.host}:${address.port}' : address.host}.',
      );

  final Uri address;

  /// What to do about it
  String get advice => isHomeOnly(address.host)
      ? 'Away from home, use an address that works there, such as its '
            'Tailscale name.'
      : 'Check that it is running, and that Tailscale is on if you use it.';
}

/// The login expired or was signed out on the server.
class ServerSignedOutException extends ServerException {
  const ServerSignedOutException()
    : super('Sign in to your PhotoFrame server again.', status: 401);
}

/// The server is new: its first account is still to be made.
class NoAccountException extends ServerException {
  const NoAccountException()
    : super('This server is new. Choose a username and password for it.');
}

/// The claims of a login token, or null if it isn't one.
Map<String, dynamic>? tokenClaims(String token) {
  final parts = token.split('.');
  if (parts.length != 3) return null;
  try {
    final json = utf8.decode(base64Url.decode(base64Url.normalize(parts[1])));
    return jsonDecode(json) as Map<String, dynamic>;
  } catch (_) {
    return null;
  }
}

/// A frame's API as the user's PhotoFrame server passes it on, for when the
/// phone is not on the frame's network.
class ServerRoute {
  const ServerRoute({required this.baseUrl, required this.headers});

  final String baseUrl;

  /// The login on the server, which can be renewed meanwhile
  final Map<String, String> Function() headers;

  bool leadsTo(Uri url) => '$url'.startsWith('$baseUrl/');
}

/// The PhotoFrame server's API, as the user signed in with [token].
class ServerClient {
  ServerClient({
    required this.address,
    required http.Client client,
    this.token = '',
    this.onToken,
    this.onReach,
    DateTime Function() now = DateTime.now,
  }) : _http = client,
       _now = now;

  final Uri address;
  String token;

  /// Called with a new token, to be kept in place of the last one.
  final Future<void> Function(String token)? onToken;

  /// Told after each request whether the server answered: null if it did.
  final void Function(ServerUnreachableException? failure)? onReach;

  final http.Client _http;
  final DateTime Function() _now;
  Future<void>? _refreshing;
  int _answers = 0;

  static const _timeout = Duration(seconds: 15);

  // For GitHub to answer, or a browser to draw a widget in each size
  static const _widgetTime = Duration(minutes: 2);

  /// For what the server has to ask another service
  static const _slow = Duration(seconds: 45);

  /// The server looks for the frame's radio, maybe through several proxies.
  static const _wakeTimeout = Duration(seconds: 90);

  /// A login lasts 30 days from its last refresh.
  static const _refreshAfter = Duration(days: 1);

  /// Whether a PhotoFrame server answers at [address], and has an account.
  Future<({bool found, bool initialized})> status({
    Duration timeout = _timeout,
  }) async {
    try {
      final json = await _send('GET', 'auth/status', timeout: timeout);
      final initialized = json is Map ? json['initialized'] : null;
      return (found: initialized is bool, initialized: initialized == true);
    } on ServerException catch (e) {
      if (e.status == null) rethrow;
      return (found: false, initialized: false);
    }
  }

  Future<void> login(String username, String password) async {
    final json = await _send(
      'POST',
      'auth/login',
      body: {'username': username, 'password': password},
    );
    token = _tokenIn(json);
    await onToken?.call(token);
  }

  /// Creates the server's first account and signs in with it.
  Future<void> register(String username, String password) async {
    final json = await _send(
      'POST',
      'auth/register',
      body: {'username': username, 'password': password},
    );
    token = _tokenIn(json);
    await onToken?.call(token);
  }

  /// Ends the login on the server too. The token names it.
  Future<void> signOut() async {
    final session = tokenClaims(token)?['key_id'];
    // Not _authed, which may first extend it
    if (session is int) await _send('DELETE', 'auth/sessions/$session');
  }

  Future<List<ServerFrame>> frames() async {
    final json = await _authed('GET', 'devices');
    return [
      for (final f in json as List? ?? const [])
        ServerFrame.fromJson(f as Map<String, dynamic>),
    ];
  }

  Future<ServerFrame> addFrame(String host, {String password = ''}) async =>
      ServerFrame.fromJson(
        await _authed(
              'POST',
              'devices',
              body: {
                'host': host,
                if (password.isNotEmpty) 'http_password': password,
              },
              timeout: const Duration(seconds: 60),
            )
            as Map<String, dynamic>,
      );

  /// The picture the server last sent to [frame], if it kept one. [large] is
  /// as large as the panel; an older server sends the small one.
  Future<Uint8List?> picture(ServerFrame frame, {bool large = false}) async {
    try {
      final body = await _authed(
        'GET',
        'devices/${frame.id}/picture',
        query: large ? const {'size': 'large'} : null,
        bytes: true,
      );
      return (body! as Uint8List).isEmpty ? null : body as Uint8List;
    } on ServerException catch (e) {
      if (e.status == 404) return null;
      rethrow;
    }
  }

  /// Has the server send [frame] its wake signal.
  Future<void> wake(ServerFrame frame) =>
      _authed('POST', 'devices/${frame.id}/wake', timeout: _wakeTimeout);

  Future<List<ServerAlbum>> allAlbums() async {
    final json = await _authed('GET', 'albums');
    return [
      for (final a in json as List? ?? const [])
        ServerAlbum.fromJson(a as Map<String, dynamic>),
    ];
  }

  /// [limit] photos from [offset] on, newest first: of [album], of a [source]
  /// or its account [connection], or all.
  Future<({List<ServerPhoto> photos, int total})> photos({
    int? album,
    String source = '',
    int? connection,
    int offset = 0,
    int limit = 60,
  }) async {
    final json =
        await _authed(
              'GET',
              'gallery/photos',
              query: {
                'limit': '$limit',
                'offset': '$offset',
                if (album != null) 'album': '$album',
                if (source.isNotEmpty) 'source': source,
                if (connection != null) 'connection_id': '$connection',
              },
            )
            as Map<String, dynamic>;
    return (
      photos: [
        for (final p in json['photos'] as List? ?? const [])
          ServerPhoto.fromJson(p as Map<String, dynamic>),
      ],
      total: (json['total'] as num?)?.toInt() ?? 0,
    );
  }

  /// The way to [frame]'s own API through the server. Older servers have none:
  /// they answer 404.
  ServerRoute routeTo(ServerFrame frame) => ServerRoute(
    baseUrl: '${_uri('devices/${frame.id}/frame')}',
    headers: () => imageHeaders,
  );

  /// Whether [frame] answers the server now, even to refuse its password.
  Future<bool> answers(ServerFrame frame) async {
    try {
      await _authed(
        'GET',
        'devices/${frame.id}/frame/api/time',
        timeout: const Duration(seconds: 8),
      );
      return true;
    } on ServerSignedOutException {
      rethrow;
    } on ServerException catch (e) {
      return e.status == 409 || e.status == 429;
    }
  }

  /// For the image widgets, which do their own fetching.
  String thumbnailUrl(int photo) => '${_uri('gallery/thumbnail/$photo')}';

  /// The same photo, large enough to look at by itself. An older server sends
  /// the thumbnail.
  String photoUrl(int photo) =>
      '${_uri('gallery/thumbnail/$photo', {'size': 'large'})}';

  /// The photo the picture on [frame] was made from, which it shows until
  /// [ServerFrame.photoAt] changes.
  String framePhotoUrl(ServerFrame frame) =>
      '${_uri('devices/${frame.id}/photo', {'at': frame.photoAt})}';
  Map<String, String> get imageHeaders => {'authorization': 'Bearer $token'};

  Future<void> upload(Uint8List bytes, String filename, {int? album}) =>
      _authed(
        'POST',
        'gallery/upload',
        file: http.MultipartFile.fromBytes('file', bytes, filename: filename),
        fields: {if (album != null) 'album_id': '$album'},
        timeout: const Duration(minutes: 3),
      );

  /// Uploads into the album of that [name] in the gallery, made if there is
  /// none. A server before it had albums keeps the photo without.
  Future<void> uploadTo(String name, Uint8List bytes, String filename) async {
    int? album;
    try {
      album =
          (await allAlbums())
              .where(
                (a) =>
                    a.isGallery &&
                    a.name.trim().toLowerCase() == name.toLowerCase(),
              )
              .firstOrNull
              ?.id ??
          (await createAlbum(name)).id;
    } on ServerException catch (e) {
      if (e.status != 404 && e.status != 405) rethrow;
    }
    await upload(bytes, filename, album: album);
  }

  Future<void> deletePhotos(Set<int> photos) => _forEach(
    photos,
    (all) => _authed('POST', 'gallery/photos/delete', body: {'ids': all}),
    (photo) => _authed('DELETE', 'gallery/photos/$photo'),
  );

  /// Deletes every photo of the server's own gallery. Its albums stay, empty.
  Future<void> clearGallery() => _authed(
    'DELETE',
    'gallery/photos',
    query: {'source': 'gallery'},
    timeout: _slow,
  );

  /// Files photos of the gallery under [album], or under none.
  Future<void> movePhotos(Set<int> photos, int? album) => _forEach(
    photos,
    (all) => _authed(
      'PUT',
      'gallery/photos/album',
      body: {'ids': all, 'album_id': album},
    ),
    (photo) => _authed(
      'PUT',
      'gallery/photos/$photo/album',
      body: {'album_id': album},
    ),
  );

  /// Several [together], or [each] by itself on a server before v1.28.
  static Future<void> _forEach(
    Set<int> photos,
    Future<void> Function(List<int>) together,
    Future<void> Function(int) each,
  ) async {
    if (photos.length > 1) {
      try {
        return await together([...photos]);
      } on ServerException catch (e) {
        if (e.status != 404 && e.status != 405) rethrow;
      }
    }
    for (final photo in photos) {
      await each(photo);
    }
  }

  Future<ServerAlbum> createAlbum(String name) async => ServerAlbum.fromJson(
    await _authed('POST', 'gallery/albums', body: {'name': name})
        as Map<String, dynamic>,
  );

  /// Shows a photo on [frame]. The server prepares it for the frame's panel,
  /// and the frame answers once it is drawn. [at] its place on a page if given,
  /// with the rest of that. Otherwise in place of the main photo of the page the
  /// frame shows on [schedule], or on any.
  Future<void> show(
    ServerFrame frame,
    int photo, {
    PhotoPlace? at,
    String? schedule,
  }) => _authed(
    'POST',
    'devices/${frame.id}/push',
    body: {
      'image_id': photo,
      'schedule_id': ?(at?.schedule ?? schedule),
      if (at != null) ...{'page_id': at.page, 'item': at.item},
    },
    timeout: const Duration(minutes: 3),
  );

  /// What [show] would put on a frame that shows a page on [schedule]. Null: the
  /// photo by itself. Unless [fresh], an `old` one may be handed out at once, to
  /// be asked for again.
  Future<({String page, Uint8List jpeg, bool old})?> previewShow(
    ServerFrame frame,
    int photo, {
    String? schedule,
    bool fresh = false,
  }) async {
    final json =
        await _authed(
              'POST',
              'devices/${frame.id}/push/preview',
              body: {
                'image_id': photo,
                'schedule_id': ?schedule,
                'fresh': fresh,
              },
              timeout: _slow,
            )
            as Map<String, dynamic>;
    final image = json['image'];
    if (image is! String) return null;
    return (
      page: json['page'] as String? ?? '',
      jpeg: base64Decode(image),
      old: json['old'] == true,
    );
  }

  /// The pages frames can show. Null if the server is too old to have any.
  Future<List<ServerPage>?> pages() async {
    try {
      final json = await _authed('GET', 'pages');
      return [
        for (final p in json as List? ?? const [])
          ServerPage.fromJson(p as Map<String, dynamic>),
      ];
    } on ServerException catch (e) {
      if (e.status == 404) return null;
      rethrow;
    }
  }

  /// What can be put on them, and how they can be divided.
  Future<
    ({List<PageWidget> widgets, List<PageLayout> layouts, bool homeAssistant})
  >
  widgets() async {
    final json = await _authed('GET', 'widgets') as Map<String, dynamic>;
    return (
      widgets: [
        for (final w in json['widgets'] as List? ?? const [])
          PageWidget.fromJson(w as Map<String, dynamic>),
      ],
      layouts: [
        for (final l in json['layouts'] as List? ?? const [])
          pageLayoutFrom(l as Map<String, dynamic>),
      ],
      homeAssistant: json['home_assistant'] != false,
    );
  }

  /// Those that people added, and the folders without one that can be used.
  Future<
    ({List<AddedWidget> widgets, List<({String id, String error})> broken})
  >
  addedWidgets() async {
    final json = await _authed('GET', 'widgets/installed') as Map;
    return (
      widgets: [
        for (final w in json['widgets'] as List? ?? const [])
          AddedWidget.fromJson((w as Map).cast()),
      ],
      broken: [
        for (final b in json['broken'] as List? ?? const [])
          (
            id: (b as Map)['id'] as String? ?? '',
            error: b['error'] as String? ?? '',
          ),
      ],
    );
  }

  /// What is at [address] on GitHub, without installing it. [commit] for one
  /// other than the latest.
  Future<LookedAtWidget> lookAtWidget(
    String address, {
    String commit = '',
  }) async => lookedAtWidgetFrom(
    (await _authed(
              'POST',
              'widgets/look',
              body: {'url': address, 'commit': commit},
              timeout: _widgetTime,
            )
            as Map)
        .cast(),
  );

  /// Pictures of one that isn't installed: its code runs for them.
  Future<List<WidgetPicture>> picturesAt(String address, String commit) async {
    final json = await _authed(
      'POST',
      'widgets/look',
      body: {'url': address, 'commit': commit, 'draw': true},
      timeout: _widgetTime,
    );
    return widgetPicturesFrom((json as Map)['pictures']);
  }

  Future<List<WidgetPicture>> widgetPictures(AddedWidget one) async =>
      widgetPicturesFrom(
        await _authed(
          'GET',
          'widgets/${one.widget.id}/pictures',
          timeout: _widgetTime,
        ),
      );

  /// Installs the very [commit] that was looked at.
  Future<void> installWidget(
    String address,
    String commit, {
    bool replace = false,
  }) => _authed(
    'POST',
    'widgets/install',
    body: {'url': address, 'commit': commit, 'replace': replace},
    timeout: _widgetTime,
  );

  /// The commit of a newer one, null if there is none.
  Future<String?> widgetUpdate(AddedWidget one) async {
    final json =
        await _authed(
              'GET',
              'widgets/${one.widget.id}/update',
              timeout: _widgetTime,
            )
            as Map;
    return json['newer'] == true ? json['commit'] as String? : null;
  }

  Future<void> removeWidget(String id) => _authed('DELETE', 'widgets/$id');

  Future<ServerPage> savePage(ServerPage page) async {
    final json = await _authed(
      page.id == 0 ? 'POST' : 'PUT',
      page.id == 0 ? 'pages' : 'pages/${page.id}',
      body: {'name': page.name, ..._pageJson(page)},
    );
    return ServerPage.fromJson(json as Map<String, dynamic>);
  }

  Future<void> deletePage(ServerPage page) =>
      _authed('DELETE', 'pages/${page.id}');

  /// Shows [page] on [frame] now, with what it has there.
  Future<void> showPage(ServerFrame frame, int page) => _authed(
    'POST',
    'devices/${frame.id}/push',
    body: {'page_id': page},
    timeout: const Duration(minutes: 3),
  );

  static Map<String, Object?> _pageJson(ServerPage page) => {
    'layout': page.layout,
    'html': ?page.html,
    if (!page.asWritten)
      'items': [for (final item in page.items) item.toJson()],
    if (page.settings.isNotEmpty) 'settings': page.settings,
  };

  /// [page] as HTML, to change it freely from there.
  Future<String> pageAsHtml(ServerPage page) async {
    final json = await _authed('POST', 'pages/html', body: _pageJson(page));
    return (json as Map<String, dynamic>)['html'] as String;
  }

  /// [page] as [panel] would show it. Unless [fresh], an `old` one may be
  /// handed out at once, to be asked for again. [chosen]: a photo to show on it,
  /// as the item with that ID.
  Future<PagePicture> previewPage(
    PagePanel panel,
    ServerPage page, {
    ({int image, String item})? chosen,
    bool fresh = false,
  }) async {
    final json =
        await _authed(
              'POST',
              'layout-preview',
              body: {
                'width': panel.width,
                'height': panel.height,
                'orientation': panel.orientation,
                'display_type': panel.displayType,
                'page': _pageJson(page),
                if (chosen != null) ...{
                  'image_id': chosen.image,
                  'item': chosen.item,
                },
                'fresh': fresh,
              },
              timeout: _slow,
            )
            as Map<String, dynamic>;
    if (json['image'] is! String) {
      throw const ServerException(
        'Update your PhotoFrame server to see its pages here.',
      );
    }
    double at(Object? n) => (n as num? ?? 0).toDouble();
    return (
      jpeg: base64Decode(json['image'] as String),
      width: at(json['width']),
      height: at(json['height']),
      boxes: [
        for (final b in json['boxes'] as List? ?? const [])
          (
            item: (b['item'] as num).toInt(),
            x: at(b['x']),
            y: at(b['y']),
            width: at(b['width']),
            height: at(b['height']),
            text: b['text'] as String? ?? '',
            cut: b['cut'] == true,
          ),
      ],
      items: switch (json['items']) {
        final List<dynamic> items => [
          for (final i in items) PageItem.fromJson(i as Map<String, dynamic>),
        ],
        _ => null,
      },
      unseen: {...?(json['unseen'] as List?)?.whereType<String>()},
      old: json['old'] == true,
    );
  }

  /// What Home Assistant has of the kinds [domain], and whether the server is
  /// connected to it.
  Future<({bool connected, List<HomeEntity> entities})> homeEntities(
    List<String> domain,
  ) async {
    final json =
        await _authed(
              'GET',
              'home-assistant/entities',
              query: {if (domain.isNotEmpty) 'domain': domain.join(',')},
              timeout: _slow,
            )
            as Map<String, dynamic>;
    return (
      connected: json['connected'] == true,
      entities: [
        for (final e in json['entities'] as List? ?? const [])
          (id: '${e['id']}', name: '${e['name'] ?? e['id']}'),
      ],
    );
  }

  Future<List<ServerConnection>> connections() async {
    final json = await _authed('GET', 'connections');
    return [
      for (final c in json as List? ?? const [])
        ServerConnection.fromJson(c as Map<String, dynamic>),
    ];
  }

  /// Where frames fetch their pictures: at the address the server was given
  /// for them, or else where this phone reaches it.
  Future<String> imageUrl() async {
    final json = await _authed('GET', 'settings') as Map<String, dynamic>;
    final given = json['device_image_base_url'];
    final base = given is String && given.trim().isNotEmpty
        ? given.trim()
        : '$address';
    return '${base.replaceFirst(RegExp(r'/+$'), '')}/image';
  }

  /// The URLs with which [frame] is known to fetch from this server.
  Future<Set<String>> frameUrls(ServerFrame frame) async =>
      (await frameConfig(frame)).urls;

  /// Where [frame] gets its pictures, as the server last heard from it: its
  /// schedules, or the one URL of firmware without them: empty if it shows its
  /// storage, null if the server doesn't know.
  Future<
    ({
      Set<String> urls,
      List<Map<String, dynamic>>? schedules,
      String? imageUrl,
    })
  >
  frameConfig(ServerFrame frame) async {
    final stored = await storedConfig(frame);
    final config = stored.config, urls = stored.urls;
    final schedules = config['rotate_schedules'];
    return (
      urls: urls,
      schedules: schedules is List
          ? [...schedules.whereType<Map<String, dynamic>>()]
          : null,
      imageUrl: switch (config['rotation_mode']) {
        null => null,
        'url' => '${config['image_url'] ?? ''}',
        _ => '',
      },
    );
  }

  /// The settings the server keeps for [frame], empty if it has none yet, with
  /// the URLs in them that are its own, how the frame makes its pictures and
  /// what its colors look like, whether the frame has yet to get some, and
  /// which version of them it is.
  Future<
    ({
      Map<String, dynamic> config,
      Set<String> urls,
      Map<String, dynamic>? processing,
      Map<String, dynamic>? palette,
      bool undelivered,
      Object? version,
    })
  >
  storedConfig(ServerFrame frame) async {
    final json =
        await _authed('GET', 'devices/${frame.id}/config')
            as Map<String, dynamic>;
    final config = json['config'];
    return (
      config: config is Map<String, dynamic> ? config : <String, dynamic>{},
      urls: {for (final u in json['server_urls'] as List? ?? const []) '$u'},
      processing: json['processing_settings'] as Map<String, dynamic>?,
      palette: json['color_palette'] as Map<String, dynamic>?,
      undelivered: json['undelivered'] == true,
      version: json['config_last_updated'],
    );
  }

  /// Replaces them with [config] and, if given, [processing] and [palette],
  /// and says whether the frame has it already: 'synced' if so.
  Future<String> saveConfig(
    ServerFrame frame,
    Map<String, dynamic> config, {
    Map<String, dynamic>? processing,
    Map<String, dynamic>? palette,
    // It may wake the frame first
    Duration timeout = const Duration(minutes: 3),
  }) async {
    final json = await _authed(
      'PUT',
      'devices/${frame.id}/config',
      body: {
        'config': config,
        'processing_settings': ?processing,
        'color_palette': ?palette,
      },
      timeout: timeout,
    );
    return json is Map ? '${json['push_result']}' : '';
  }

  /// The services the server can make pictures with, those it has a key for:
  /// 'openai' and 'google'.
  Future<Set<String>> pictureMakers() async {
    final json = await _authed('GET', 'settings') as Map<String, dynamic>;
    return {
      for (final maker in ['openai', 'google'])
        if (json['has_${maker}_api_key'] == true) maker,
    };
  }

  /// Changes [settings] of [frame] on the server, and nothing else.
  Future<ServerFrame> updateFrame(
    ServerFrame frame,
    Map<String, Object?> settings,
  ) async {
    // The server replaces all of a frame's settings, so send the latest back
    final all = await _authed('GET', 'devices') as List? ?? const [];
    final now = all.cast<Map<String, dynamic>>().firstWhere(
      (f) => f['id'] == frame.id,
      orElse: () => throw const ServerException(
        'this frame is no longer on your PhotoFrame server.',
      ),
    );
    final next = {...now, ...settings};
    await _authed('PUT', 'devices/${frame.id}', body: next);
    return ServerFrame.fromJson(next);
  }

  /// Sets what the server makes with AI for the schedules of [frame] without
  /// their own.
  Future<void> setPrompt(ServerFrame frame, FramePrompt prompt) =>
      updateFrame(frame, _promptJson(prompt));

  /// Sets the web addresses for the schedules of [frame] without their own.
  Future<void> setAddresses(ServerFrame frame, List<String> addresses) =>
      updateFrame(frame, {'image_urls': addresses});

  /// The calendars of a Google [account].
  Future<List<ServerCalendar>> calendars(int account) async {
    try {
      final json = await _authed(
        'GET',
        'connections/$account/calendars',
        timeout: _slow,
      );
      return [
        for (final c in json as List? ?? const [])
          (
            id: '${(c as Map)['id'] ?? ''}',
            name: '${c['summary'] ?? c['id'] ?? ''}',
            primary: c['primary'] == true,
          ),
      ];
    } on ServerException catch (e) {
      if (e.status != 403) rethrow;
      throw const ServerException(
        'This Google account has to be signed in again, on the web page of '
        'your PhotoFrame server.',
        status: 403,
      );
    }
  }

  /// The towns called [name]. Null if the server is too old to look.
  Future<List<WeatherPlace>?> places(String name) async {
    try {
      final json = await _authed(
        'GET',
        'weather/places',
        query: {'q': name},
        timeout: _slow,
      );
      return [
        for (final p in json as List? ?? const [])
          (
            name: '${(p as Map)['name'] ?? ''}',
            region: '${p['region'] ?? ''}',
            country: '${p['country'] ?? ''}',
            latitude: (p['lat'] as num).toDouble(),
            longitude: (p['lon'] as num).toDouble(),
          ),
      ];
    } on ServerException catch (e) {
      if (e.status == 404) return null;
      rethrow;
    }
  }

  /// Adds an account at a photo [source], or changes [account]: its [name]
  /// and those of its settings in [config]. The server keeps a secret that is
  /// empty.
  Future<ServerConnection> saveConnection({
    ServerConnection? account,
    String source = '',
    String? name,
    Map<String, Object?>? config,
  }) async {
    final json = await _authed(
      account == null ? 'POST' : 'PUT',
      account == null ? 'connections' : 'connections/${account.id}',
      body: {
        if (account == null) 'source': source,
        'name': ?name,
        'config': ?config,
      },
    );
    return ServerConnection.fromJson(json as Map<String, dynamic>);
  }

  /// Has the server try to reach [account], and returns it as it is then.
  /// [code] is of an authenticator app.
  Future<ServerConnection> testConnection(
    ServerConnection account, {
    String code = '',
  }) async => ServerConnection.fromJson(
    await _authed(
          'POST',
          'connections/${account.id}/test',
          body: {'otp_code': code},
          timeout: _slow,
        )
        as Map<String, dynamic>,
  );

  /// Ends the server's login at [account].
  Future<void> endConnection(ServerConnection account) =>
      _authed('POST', 'connections/${account.id}/logout', timeout: _slow);

  /// With the photos copied from it.
  Future<void> deleteConnection(ServerConnection account) =>
      _authed('DELETE', 'connections/${account.id}', timeout: _slow);

  /// Deletes the server's copies of the photos of [account].
  Future<void> clearConnection(ServerConnection account) =>
      _authed('POST', 'connections/${account.id}/clear', timeout: _slow);

  /// Starts a login at a Nextcloud, which goes on at the address returned.
  Future<String> nextcloudLogin(ServerConnection account) async {
    final json = await _authed(
      'POST',
      'connections/${account.id}/nextcloud/login',
      timeout: _slow,
    );
    return (json as Map)['login_url'] as String? ?? '';
  }

  /// Whether that login is still `pending`, `done` or `failed`, and why.
  Future<({String state, String error})> nextcloudLoginState(
    ServerConnection account,
  ) async {
    final json = await _authed(
      'GET',
      'connections/${account.id}/nextcloud/login',
    );
    return (
      state: (json as Map)['state'] as String? ?? '',
      error: json['error'] as String? ?? '',
    );
  }

  /// Starts choosing photos of a Google [account], at the address returned.
  Future<({String id, String url})> pickPhotos(int account) async {
    final json = await _authed(
      'GET',
      'connections/$account/google/picker/session',
      timeout: _slow,
    );
    return (
      id: (json as Map)['id'] as String? ?? '',
      url: json['pickerUri'] as String? ?? '',
    );
  }

  /// Whether the photos of that [session] have been chosen.
  Future<bool> picked(int account, String session) async {
    final json = await _authed(
      'GET',
      'connections/$account/google/picker/poll/${Uri.encodeComponent(session)}',
      timeout: _slow,
    );
    return (json as Map)['complete'] == true;
  }

  /// Has the server copy them.
  Future<void> copyPicked(int account, String session) => _authed(
    'POST',
    'connections/$account/google/picker/process/'
        '${Uri.encodeComponent(session)}',
  );

  /// How far it is with that. Null: it hasn't begun.
  Future<({int done, int total, bool ended, String error})?> copyProgress(
    int account,
    String session,
  ) async {
    try {
      final json =
          await _authed(
                'GET',
                'connections/$account/google/picker/progress/'
                    '${Uri.encodeComponent(session)}',
              )
              as Map;
      return (
        done: (json['processed'] as num?)?.toInt() ?? 0,
        total: (json['total'] as num?)?.toInt() ?? 0,
        // Before, it is `processing`, `listing` or `downloading`
        ended: const {'done', 'error'}.contains(json['status']),
        error: json['status'] == 'error'
            ? json['error'] as String? ?? 'it failed'
            : '',
      );
    } on ServerException catch (e) {
      if (e.status == 404) return null;
      rethrow;
    }
  }

  /// The server's own settings, all of them text or whether a secret is set.
  Future<Map<String, dynamic>> settings() async =>
      await _authed('GET', 'settings') as Map<String, dynamic>;

  /// Changes some of them, and removes the secrets in [clear].
  Future<void> saveSettings(
    Map<String, String> settings, {
    List<String> clear = const [],
  }) => _authed(
    'POST',
    'settings',
    body: {'settings': settings, if (clear.isNotEmpty) 'clear': clear},
  );

  /// Whether it reaches Home Assistant, and can wake frames through it; says
  /// why not.
  Future<void> checkHomeAssistant() =>
      _authed('POST', 'home-assistant/check', timeout: _slow);

  /// Its version. Empty if it doesn't say.
  Future<String> version() async {
    final json = await _authed('GET', 'status');
    return json is Map ? json['version'] as String? ?? '' : '';
  }

  /// Changes the account signed in with; [username] and [next] only if given.
  Future<void> updateAccount(
    String password, {
    String username = '',
    String next = '',
  }) => _authed(
    'POST',
    'auth/account',
    body: {
      'old_password': password,
      'new_username': username,
      'new_password': next,
    },
  );

  Future<List<ServerSession>> sessions() async {
    final json = await _authed('GET', 'auth/sessions');
    final ours = tokenClaims(token)?['key_id'];
    return [
      for (final s in json as List? ?? const [])
        (
          id: ((s as Map)['id'] as num).toInt(),
          agent: s['user_agent'] as String? ?? '',
          ip: s['ip'] as String? ?? '',
          since: DateTime.tryParse(s['created_at'] as String? ?? ''),
          ours: s['id'] == ours,
        ),
    ];
  }

  Future<void> endSession(int id) => _authed('DELETE', 'auth/sessions/$id');

  /// Removes [frame] with what the server knows of it. The frame stays as it
  /// is.
  Future<void> deleteFrame(ServerFrame frame) =>
      _authed('DELETE', 'devices/${frame.id}');

  /// The release channel of [frame], or what comes of switching it [to] another
  /// or of dropping the change to [notTo]. [known] is what was read before.
  Future<ServerChannel> channel(
    ServerFrame frame, {
    ServerChannel? known,
    String? to,
    String? notTo,
  }) async {
    final change = to ?? notTo;
    final json = await _authed(
      change == null
          ? 'GET'
          : to != null
          ? 'PUT'
          : 'DELETE',
      'devices/${frame.id}/ota/channel',
      query: change == null ? {'host': frame.host} : null,
      body: change == null
          ? null
          : {
              'host': frame.host,
              'device_id': known?.deviceId ?? '',
              'channel': change,
            },
      // It asks the frame first
      timeout: _slow,
    );
    String of(String key) =>
        json is Map && json[key] is String ? json[key] as String : '';
    return (
      channel: of('channel'),
      pending: of('pending'),
      deviceId: of('device_id'),
      state: of('state'),
    );
  }

  /// Tells the server the [password] the frame has; empty forgets it. Returns
  /// a warning if it could not try it.
  Future<String> setFramePassword(ServerFrame frame, String password) async {
    final json = await _authed(
      'PUT',
      'devices/${frame.id}/http-password',
      body: {'http_password': password},
      timeout: _slow,
    );
    return json is Map ? json['warning'] as String? ?? '' : '';
  }

  Future<void> renameAlbum(int album, String name) =>
      _authed('PUT', 'gallery/albums/$album', body: {'name': name});

  /// Its photos stay on the server unless [photos].
  Future<void> deleteAlbum(int album, {bool photos = false}) => _authed(
    'DELETE',
    'gallery/albums/$album',
    query: {if (photos) 'photos': 'true'},
  );

  /// The albums at the photo source [account], copied to the server or not.
  Future<List<RemoteAlbum>> remoteAlbums(ServerConnection account) async {
    Future<List<Map<String, dynamic>>> read(String what) async {
      final json = await _authed(
        'GET',
        'connections/${account.id}/$what',
        timeout: _slow,
      );
      return (json as List? ?? const []).cast();
    }

    final folders = account.source == 'synology_photos'
        ? read('remote-folders')
        : Future.value(const <Map<String, dynamic>>[]);
    final albums = read('remote-albums');
    await Future.wait([albums, folders]);
    return [
      for (final a in await albums)
        (
          id: '${a['id']}',
          name: '${a['name'] ?? a['albumName'] ?? ''}',
          count: ((a['count'] ?? a['assetCount']) as num?)?.toInt(),
          note: a['shared_with_me'] == true ? 'Shared with you' : '',
        ),
      for (final f in await folders)
        (
          id: '${f['id']}',
          name: '${f['name'] ?? ''}',
          count: null,
          note: 'Folder',
        ),
    ];
  }

  /// Has the server copy those [albums] of [account], and drop its copies of
  /// others.
  Future<void> setSyncedAlbums(ServerConnection account, Set<String> albums) =>
      _authed(
        'POST',
        'connections/${account.id}/sync-albums',
        body: {
          'album_ids': [
            for (final id in albums)
              if (!const {everyPhoto, favorites, memories}.contains(id)) id,
          ],
          'all': albums.contains(everyPhoto),
          'favorites': albums.contains(favorites),
          'memories': albums.contains(memories),
        },
        timeout: _slow,
      );

  /// What the server searches [account] for.
  Future<List<String>> topics(ServerConnection account) async {
    final json = await _authed('GET', 'connections/${account.id}/topics');
    return ((json as Map)['topics'] as List? ?? const []).cast();
  }

  Future<void> setTopics(ServerConnection account, List<String> topics) =>
      _authed(
        'POST',
        'connections/${account.id}/topics',
        body: {'topics': topics},
      );

  /// Starts copying the photos of [account], which goes on by itself.
  Future<void> sync(int account) =>
      _authed('POST', 'connections/$account/sync');

  /// Whether they are being copied, and what went wrong last if anything.
  Future<({bool running, String error})> syncStatus(int account) async {
    final json = await _authed('GET', 'connections/$account/sync-status');
    return (
      running: (json as Map)['running'] == true,
      error: json['last_error'] as String? ?? '',
    );
  }

  /// A new picture of what [prompt] says.
  Future<Uint8List> makePicture({
    required String maker,
    required String model,
    required String prompt,
    required bool portrait,
  }) async =>
      (await _authed(
            'POST',
            'ai/generate',
            body: {
              'provider': maker,
              'model': model,
              'prompt': prompt,
              'orientation': portrait ? 'portrait' : 'landscape',
            },
            // The service may take two minutes
            timeout: const Duration(seconds: 150),
            bytes: true,
          ))!
          as Uint8List;

  /// A new token with which [frame] fetches its pictures.
  Future<String> frameToken(ServerFrame frame) =>
      createToken(frame.name, frame: frame.id);

  /// A new token called [name], of [frame] or for an AI [agent]. The server doesn't
  /// show it again.
  Future<String> createToken(
    String name, {
    int? frame,
    bool agent = false,
  }) async => _tokenIn(
    await _authed(
      'POST',
      'auth/tokens',
      body: {'name': name, 'device_id': frame, if (agent) 'scope': 'agent'},
    ),
  );

  Future<List<ServerToken>> tokens() async {
    final json = await _authed('GET', 'auth/tokens');
    return [
      for (final t in json as List? ?? const [])
        (
          id: ((t as Map)['id'] as num).toInt(),
          name: t['name'] as String? ?? '',
          frame: (t['device_id'] as num?)?.toInt(),
          since: DateTime.tryParse(t['created_at'] as String? ?? ''),
          agent: (t['scope'] as String? ?? '').isNotEmpty,
        ),
    ];
  }

  /// Has the token [id] stand for [frame], or for none.
  Future<void> bindToken(int id, int? frame) =>
      _authed('PUT', 'auth/tokens/$id', body: {'device_id': frame});

  Future<void> revokeToken(int id) => _authed('DELETE', 'auth/tokens/$id');

  /// Makes every token and login useless, this one too.
  Future<void> revokeEverything() => _authed('POST', 'auth/rotate-secret');

  /// Has the server read [frame]'s settings, which must be awake.
  Future<void> readFrame(
    ServerFrame frame, {
    Duration timeout = const Duration(seconds: 60),
  }) => _authed('POST', 'devices/${frame.id}/refresh', timeout: timeout);

  /// The albums chosen for [schedule], of [source] if given.
  Future<List<int>> scheduleAlbums(
    ServerFrame frame,
    String schedule, [
    String? source,
  ]) async {
    final json =
        await _authed(
              'GET',
              'devices/${frame.id}/schedules/$schedule/albums',
              query: {'source': ?source},
            )
            as Map<String, dynamic>;
    return [
      for (final id in json['album_ids'] as List? ?? const [])
        (id as num).toInt(),
    ];
  }

  /// The albums of [source] the frame's schedules without a source of their own
  /// draw from.
  Future<List<int>> frameAlbums(ServerFrame frame, String source) async {
    final json =
        await _authed(
              'GET',
              'devices/${frame.id}/albums',
              query: {'source': source},
            )
            as Map<String, dynamic>;
    return [
      for (final id in json['album_ids'] as List? ?? const [])
        (id as num).toInt(),
    ];
  }

  Future<void> setFrameAlbums(
    ServerFrame frame,
    String source,
    List<int> albums,
  ) => _authed(
    'PUT',
    'devices/${frame.id}/albums',
    body: {'source': source, 'album_ids': albums},
  );

  Future<void> bindSchedule(ServerFrame frame, ServerBinding binding) async {
    final prompt = binding.prompt;
    final kept = await _authed(
      'PUT',
      'devices/${frame.id}/schedules/${binding.schedule}',
      body: {
        'source': binding.source,
        'image_connection_id': binding.connection,
        'rotation_order': binding.order,
        'collage': ?binding.collage,
        if (prompt != null) ..._promptJson(prompt),
        'image_urls': ?binding.addresses,
        'page_id': ?binding.page,
        'page_spots': ?switch (binding.spots) {
          final spots? => spotsJson(spots),
          _ => null,
        },
      },
    );
    // An older server has one for all of a frame's schedules
    if (prompt != null && !(kept is Map && kept.containsKey('ai_prompt'))) {
      await setPrompt(frame, prompt);
    }
  }

  static Map<String, Object?> _promptJson(FramePrompt prompt) => {
    'ai_provider': prompt.maker,
    'ai_model': prompt.model,
    'ai_prompt': prompt.text.trim(),
  };

  Future<void> setScheduleAlbums(
    ServerFrame frame,
    String schedule,
    String source,
    List<int> albums,
  ) => _authed(
    'PUT',
    'devices/${frame.id}/schedules/$schedule/albums',
    body: {'source': source, 'album_ids': albums},
  );

  static String _tokenIn(Object? json) {
    final token = json is Map ? json['token'] : null;
    if (token is! String || token.isEmpty) {
      throw const ServerException('The server sent an answer without a login.');
    }
    return token;
  }

  Future<Object?> _authed(
    String method,
    String path, {
    Object? body,
    Map<String, String>? query,
    http.MultipartFile? file,
    Map<String, String> fields = const {},
    Duration timeout = _timeout,
    bool bytes = false,
  }) async {
    await (_refreshing ??= _refreshIfDue().whenComplete(
      () => _refreshing = null,
    ));
    try {
      return await _send(
        method,
        path,
        body: body,
        query: query,
        file: file,
        fields: fields,
        timeout: timeout,
        bytes: bytes,
      );
    } on ServerException catch (e) {
      // An account's login may have expired instead of ours
      if (e.status == 401 &&
          (!path.startsWith('connections/') ||
              e.message.contains('authentication token'))) {
        throw const ServerSignedOutException();
      }
      rethrow;
    }
  }

  Future<void> _refreshIfDue() async {
    final issued = tokenClaims(token)?['iat'];
    if (issued is! int ||
        _now().difference(DateTime.fromMillisecondsSinceEpoch(issued * 1000)) <
            _refreshAfter) {
      return;
    }
    try {
      token = _tokenIn(await _send('POST', 'auth/refresh'));
      await onToken?.call(token);
    } on ServerException {
      // An older server can't, and the login may still be good
    }
  }

  Uri _uri(String path, [Map<String, String>? query]) => address.replace(
    path: '${address.path}/api/$path',
    queryParameters: query,
  );

  Future<Object?> _send(
    String method,
    String path, {
    Object? body,
    Map<String, String>? query,
    http.MultipartFile? file,
    Map<String, String> fields = const {},
    Duration timeout = _timeout,
    bool bytes = false,
  }) async {
    final http.BaseRequest request;
    if (file != null) {
      request = http.MultipartRequest(method, _uri(path, query))
        ..files.add(file)
        ..fields.addAll(fields);
    } else {
      final plain = request = http.Request(method, _uri(path, query));
      if (body != null) {
        plain.headers['content-type'] = 'application/json';
        plain.body = jsonEncode(body);
      }
    }
    // A login must not follow a redirect to another host
    request.followRedirects = false;
    if (token.isNotEmpty) request.headers['authorization'] = 'Bearer $token';
    final answers = _answers;
    final http.Response response;
    try {
      response = await () async {
        return http.Response.fromStream(await _http.send(request));
      }().timeout(timeout);
    } catch (e) {
      // Those with a time of their own wait for more than the server: a frame,
      // or another service
      if (e is TimeoutException && timeout != _timeout) {
        throw const ServerException('Your PhotoFrame server took too long.');
      }
      final failure = ServerUnreachableException(address);
      // Not if it answered another request meanwhile
      if (answers == _answers) onReach?.call(failure);
      throw failure;
    }
    _answers++;
    onReach?.call(null);
    final ok = response.statusCode >= 200 && response.statusCode < 300;
    if (ok && bytes) return response.bodyBytes;
    Object? json;
    try {
      json = jsonDecode(utf8.decode(response.bodyBytes));
    } on FormatException {
      json = null;
    }
    if (ok) return json;
    final error = json is Map ? json['error'] : null;
    throw ServerException(
      error is String && error.isNotEmpty
          ? error
          : 'The server answered with an error (${response.statusCode}).',
      status: response.statusCode,
    );
  }
}
