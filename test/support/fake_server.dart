import 'dart:convert';

import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

import 'fake_pages.dart';

/// A login token as the server makes them, issued at [issued].
String fakeToken(DateTime issued, {int session = 7}) {
  String part(Object json) =>
      base64Url.encode(utf8.encode(jsonEncode(json))).replaceAll('=', '');
  return '${part({'alg': 'HS256'})}.'
      '${part({'key_id': session, 'iat': issued.millisecondsSinceEpoch ~/ 1000})}'
      '.${issued.millisecondsSinceEpoch}';
}

/// A PhotoFrame server, reached at [host] only.
class FakeServer {
  FakeServer({this.host = 'nas.local'});

  String host;
  bool up = true;
  bool initialized = true;

  /// Older servers have no refresh endpoint
  bool refreshes = true;
  DateTime now = DateTime.utc(2027, 1, 1);

  /// Tokens it accepts
  final tokens = <String>{};
  List<Map<String, Object?>> frames = [];

  /// The frames it reaches, by its number for them, and whether it is new
  /// enough to pass requests on to them
  Map<int, Future<http.Response> Function(http.Request)> reaches = {};
  bool passesOn = true;

  /// What it answers a wake with, if not success
  (int, String)? wakeError;
  void Function()? onWake;

  /// What it sent to frames last, by its number for them
  Map<int, List<int>> pictures = {};

  /// Called before a large one is answered
  void Function()? onLargePicture;

  /// The same as large as the panel, where the server has them
  Map<int, List<int>> largePictures = {};

  /// What a photo sent to a frame would look like there
  Map<String, Object?> Function(Map<dynamic, dynamic> asked) pushPreview =
      fakePushPreview;

  /// Holds back those pictures while set
  Future<void>? picturesGate;

  /// Holds back the list of frames while set
  Future<void>? framesGate;

  /// The gallery, newest first
  List<Map<String, Object?>> photos = [];
  List<Map<String, Object?>> albums = [];

  /// What it answers uploads with once [uploadsLeft] have gone through
  (int, String) uploadError = (400, 'uploaded file is not a supported image');
  int uploadsLeft = 1000;

  List<Map<String, Object?>> connections = [];

  /// Why it can't reach an account it is told to try, if so, and the code
  /// that helps. Null for none
  String? testError;
  String? testCode;

  /// How a login at a Nextcloud goes, one answer after another
  List<Map<String, Object?>> nextcloudLogins = [
    {'state': 'done'},
  ];

  /// How choosing and then copying photos of a Google account goes
  List<bool> picks = [true];
  List<Map<String, Object?>> copies = [
    {'status': 'done', 'total': 2, 'processed': 2},
  ];

  /// Its own settings, the secrets among them by name
  Map<String, String> settings = {};
  Set<String> secrets = {};
  String? homeAssistantError;

  /// Whether it has one for its widgets, null if it is too old to tell
  bool? homeAssistant;

  /// Whether it is an app of Home Assistant
  bool inHomeAssistant = false;

  List<Map<String, Object?>> sessions = [];

  /// What frames fetch pictures with, as it lists them
  List<Map<String, Object?>> accessTokens = [];

  /// The address it was given for frames, if any
  String? frameBase;

  /// The URLs it knows a frame fetches from it at
  List<String> frameUrls = [];

  /// The settings it last had from a frame
  Map<String, Object?>? frameConfig;

  /// Whether the frame has yet to get some of them
  bool undelivered = false;

  Map<String, Object?>? frameProcessing;
  Map<String, Object?>? framePalette;

  /// Whether it can't reach the frames it is told to add
  bool unreachedFrames = false;

  /// What it says of handing changed settings to the frame, and what holds that
  /// answer back while set
  String pushResult = 'offline';

  /// Why it refuses settings, if so
  String? configRefusal;

  /// Of the settings it has
  int? configVersion;

  /// Called when it is to read the frame; whether that answered
  bool Function()? onRead;

  /// Called with settings it is given, as if to hand them to the frame
  void Function(Map<String, dynamic> body)? onConfig;
  Future<void>? pushGate;

  /// Whether several photos can be moved or deleted at once
  bool photoBatches = true;

  /// Whether a schedule can have an AI picture of its own
  bool schedulePrompts = true;

  /// The calendars of its Google accounts, by connection. Null: signed in
  /// without them
  Map<int, List<Map<String, Object?>>?> calendars = {};

  /// The towns it finds, null if it is too old to look
  List<Map<String, Object?>>? places = [];

  /// The albums of its accounts, by connection, the error it gives for others,
  /// and the folders of any
  Map<int, List<Map<String, Object?>>> remoteAlbums = {};
  (int, String) remoteError = (500, 'no route to the photo source');
  List<Map<String, Object?>> remoteFolders = [];

  /// Refuses to stop copying what a frame shows, saying so
  String? inUse;
  List<String> topics = [];

  /// Holds back changes to what it copies while set
  Future<void>? syncGate;

  /// Whether it is copying photos, and what went wrong last
  bool syncing = false;
  String syncError = '';

  /// The services it has an API key for, and what it answers a picture with
  Set<String> makers = {};
  http.Response Function()? onMake;
  Map<String, List<int>> scheduleAlbums = {};

  Map<String, dynamic> widgets = fakeWidgets;

  /// The widgets people added to it, and what is on GitHub to add
  List<Map<String, Object?>> added = [];
  Map<String, Object?>? onGitHub;

  /// The commit of a newer one there
  String? newerCommit;

  /// Its pages of widgets, null if it is too old to have any
  List<Map<String, Object?>>? pages;

  /// Called for each preview of a page, in place of its usual answer
  http.Response Function(Map<dynamic, dynamic> asked)? onPreview;

  /// What Home Assistant has, null if the server isn't connected to it
  List<Map<String, Object?>>? entities = [];

  /// Holds back changes to a frame's albums while set
  Future<void>? albumsGate;

  /// Calls that fail, by their call
  final failing = <String>{};

  /// What answers to calls wait for
  final gates = <String, Future<void>>{};

  /// The same, the first time only
  final failingOnce = <String>{};

  /// Holds back the settings while set
  Future<void>? settingsGate;

  /// Holds back photo lists while set
  Future<void>? photosGate;
  Future<void>? deleteGate;

  /// Holds back sign-ins while set
  Future<void>? loginGate;
  final calls = <String>[];
  final bodies = <Object?>[];
  final queries = <Map<String, String>>[];

  http.Response? _added(String call, http.Request request) {
    if (!call.contains(' /api/widgets/')) return null;
    final body = request.body.isEmpty ? null : jsonDecode(request.body) as Map;
    if (call == 'GET /api/widgets/installed') {
      return _json({
        'widgets': [
          for (final w in added)
            if (w['error'] == null) w,
        ],
        'broken': [
          for (final w in added)
            if (w['error'] != null) w,
        ],
      });
    }
    if (call == 'POST /api/widgets/look') {
      final found = onGitHub;
      if (found == null) return _json({'error': 'no widget.yaml'}, 400);
      return _json({
        ...found,
        if (body!['draw'] == true) 'pictures': fakeWidgetPictures,
      });
    }
    if (call == 'POST /api/widgets/install') {
      final one = {
        ...onGitHub!['widget']! as Map<String, Object?>,
        'origin': onGitHub!['origin'],
      };
      added = [
        for (final w in added)
          if (w['id'] != one['id']) w,
        one,
      ];
      return _json(one);
    }
    if (call.startsWith('GET /api/widgets/')) {
      if (call.endsWith('/pictures')) return _json(fakeWidgetPictures);
      if (call.endsWith('/update')) {
        return _json({
          'commit': newerCommit ?? 'aaa',
          'newer': newerCommit != null,
        });
      }
    }
    if (call.startsWith('DELETE /api/widgets/')) {
      if (inUse case final said?) return _json({'error': said}, 409);
      added = [
        for (final w in added)
          if (!call.endsWith('/${w['id']}')) w,
      ];
      return _json({'status': 'ok'});
    }
    return null;
  }

  http.Response? _pages(String call, http.Request request) {
    final all = pages;
    if (all == null) return null;
    final body = request.body.isEmpty ? null : jsonDecode(request.body) as Map;
    final id = int.tryParse(request.url.pathSegments.last);
    switch (call.replaceFirst(RegExp(r'/\d+$'), '/N')) {
      case 'GET /api/pages':
        return _json(all);
      case 'GET /api/widgets':
        return _json({...widgets, 'home_assistant': ?homeAssistant});
      case 'GET /api/home-assistant/entities':
        return _json({
          'connected': entities != null,
          'entities': entities ?? const [],
        });
      case 'POST /api/layout-preview':
        return onPreview?.call(body!) ?? _json(fakePreview(body!));
      case 'POST /api/pages/html':
        return _json({'html': '<widget id="a" type="core/date"></widget>'});
      case 'POST /api/pages':
        final page = {'id': all.length + 1, ...body!.cast<String, Object?>()};
        pages = [...all, page];
        return _json(page, 201);
      case 'PUT /api/pages/N':
        pages = [
          for (final p in all)
            p['id'] == id ? {...p, ...body!.cast<String, Object?>()} : p,
        ];
        return _json(pages!.firstWhere((p) => p['id'] == id));
      case 'DELETE /api/pages/N':
        if (inUse case final said?) return _json({'error': said}, 409);
        pages = [
          for (final p in all)
            if (p['id'] != id) p,
        ];
        return _json({'status': 'ok'});
    }
    return null;
  }

  late final http.Client client = MockClient((request) async {
    final url = request.url;
    if (!up || url.host != host) throw http.ClientException('no route');
    final call = '${request.method} ${url.path}';
    calls.add(call);
    queries.add(url.queryParameters);
    final multipart = (request.headers['content-type'] ?? '').startsWith(
      'multipart/',
    );
    bodies.add(
      multipart
          ? latin1.decode(request.bodyBytes)
          : request.body.isEmpty
          ? null
          : jsonDecode(request.body),
    );
    http.Response json(Object? body, [int status = 200]) =>
        http.Response(jsonEncode(body), status);
    if (call == 'GET /api/auth/status') {
      return json({'initialized': initialized});
    }
    if (call == 'POST /api/auth/register') {
      if (initialized) return json({'error': 'already set up'}, 403);
      initialized = true;
      return json({'token': issue()});
    }
    if (call == 'POST /api/auth/login') {
      await loginGate;
      final body = jsonDecode(request.body) as Map;
      if (body['password'] != 'pw') {
        return json({'error': 'invalid credentials'}, 401);
      }
      return json({'token': issue()});
    }
    final auth = request.headers['authorization'] ?? '';
    if (!tokens.contains(auth.replaceFirst('Bearer ', ''))) {
      return json({'error': 'invalid authentication token'}, 401);
    }
    if (call == 'POST /api/auth/refresh') {
      if (!refreshes) return json({'message': 'Not Found'}, 404);
      return json({'token': issue()});
    }
    if (request.method == 'PUT' && url.path.endsWith('/albums')) {
      await albumsGate;
    }
    await gates[call];
    if (failing.contains(call) || failingOnce.remove(call)) {
      return json({'error': 'it broke'}, 500);
    }
    if (call == 'GET /api/devices') {
      await framesGate;
      return json(frames);
    }
    if (url.pathSegments.length > 4 && url.pathSegments[3] == 'frame') {
      final id = int.parse(url.pathSegments[2]);
      final path = url.pathSegments.skip(4).join('/');
      if (!passesOn) return json({'message': 'Not Found'}, 404);
      final onFrame = http.Request(request.method, url.replace(path: path))
        ..headers.addAll({...request.headers}..remove('authorization'))
        ..bodyBytes = request.bodyBytes;
      try {
        final frame = reaches[id] ?? (throw http.ClientException('asleep'));
        final answer = await frame(onFrame);
        return answer.statusCode == 401
            ? json({'error': 'refused', 'code': 'frame_auth_required'}, 409)
            : answer;
      } on http.ClientException {
        return json({'error': 'no', 'code': 'frame_unreachable'}, 502);
      }
    }
    if (call == 'POST /api/ai/generate' && onMake != null) return onMake!();
    if (url.path.endsWith('/picture')) {
      await picturesGate;
      final id = int.parse(url.pathSegments[2]);
      final large = url.queryParameters['size'] == 'large';
      if (large) onLargePicture?.call();
      return switch ((large ? largePictures[id] : null) ?? pictures[id]) {
        null => json({'error': 'no picture'}, 404),
        final bytes => http.Response.bytes(bytes, 200),
      };
    }
    if (call == 'GET /api/connections') {
      return json([
        for (final c in connections) {'connected': true, ...c},
      ]);
    }
    if (_added(call, request) case final answer?) return answer;
    if (_pages(call, request) case final answer?) return answer;
    if (!multipart) {
      if (_account(request, url) case final answer?) return answer;
      if (_own(call, request) case final answer?) return answer;
    }
    if (url.path.endsWith('/remote-albums')) {
      return switch (remoteAlbums[int.parse(url.pathSegments[2])]) {
        null => json({'error': remoteError.$2}, remoteError.$1),
        final all => json(all),
      };
    }
    if (url.path.endsWith('/remote-folders')) return json(remoteFolders);
    if (call.startsWith('POST') &&
        (url.path.endsWith('/sync-albums') || url.path.endsWith('/topics'))) {
      await syncGate;
      if (inUse != null) return json({'error': inUse, 'code': 'in_use'}, 409);
      if (url.path.endsWith('/topics')) {
        topics = ((jsonDecode(request.body) as Map)['topics'] as List).cast();
      }
      return json({'status': 'ok', 'topics': topics});
    }
    if (url.path.endsWith('/topics')) return json({'topics': topics});
    if (url.path.endsWith('/sync')) {
      syncing = true;
      return json({'status': 'synced'});
    }
    if (url.path.endsWith('/sync-status')) {
      return json({'running': syncing, 'last_error': syncError});
    }
    if (url.path.endsWith('/calendars')) {
      return switch (calendars[int.parse(url.pathSegments[2])]) {
        null => json({'error': 'calendar_not_authorized'}, 403),
        final all => json(all),
      };
    }
    if (call == 'GET /api/weather/places' && places != null) {
      final name = url.queryParameters['q']!.toLowerCase();
      return json([
        for (final p in places!)
          if ('${p['name']}'.toLowerCase().startsWith(name)) p,
      ]);
    }
    if (call == 'GET /api/settings') {
      await settingsGate;
      return json({
        'device_image_base_url': ?frameBase,
        for (final m in ['openai', 'google'])
          'has_${m}_api_key': makers.contains(m),
        ...settings,
        for (final s in secrets) 'has_$s': true,
        'home_assistant_app': inHomeAssistant,
      });
    }
    if (call.startsWith('GET') && url.path.endsWith('/config')) {
      return json({
        'server_urls': frameUrls,
        'config': ?frameConfig,
        'processing_settings': ?frameProcessing,
        'color_palette': ?framePalette,
        if (undelivered) 'undelivered': true,
        'config_last_updated': ?configVersion,
      });
    }
    if (call.startsWith('PUT') && url.path.endsWith('/config')) {
      final pushed = pushResult;
      await pushGate;
      final body = jsonDecode(request.body) as Map<String, dynamic>;
      if (configRefusal case final why?) return json({'error': why}, 400);
      onConfig?.call(body);
      frameConfig = {...body['config'] as Map};
      frameProcessing =
          body['processing_settings'] as Map<String, Object?>? ??
          frameProcessing;
      framePalette =
          body['color_palette'] as Map<String, Object?>? ?? framePalette;
      return json({'status': 'updated', 'push_result': pushed});
    }
    if (call == 'POST /api/auth/tokens') {
      accessTokens = [
        ...accessTokens,
        {
          'id': 100 + accessTokens.length,
          ...jsonDecode(request.body) as Map<String, dynamic>,
          'created_at': '2027-01-01T00:00:00Z',
        },
      ];
      return json({'token': 'new-token'});
    }
    if (request.method == 'PUT' && url.pathSegments.length == 5) {
      final frame = frames.firstWhere(
        (f) => '${f['id']}' == url.pathSegments[2],
      );
      final id = url.pathSegments[4], bound = jsonDecode(request.body) as Map;
      final known = (frame['schedule_bindings'] as List? ?? const []).any(
        (b) => (b as Map)['schedule_id'] == id,
      );
      // One on the frame's source starts with the usual albums of that
      if (!known && bound['source'] == frame['source']) {
        scheduleAlbums = {...scheduleAlbums, id: scheduleAlbums[''] ?? []};
      }
      frame['schedule_bindings'] = [
        for (final b in frame['schedule_bindings'] as List? ?? const [])
          if ((b as Map)['schedule_id'] != id) b,
        {'schedule_id': id, ...bound},
      ];
      if (schedulePrompts) return json({'ai_prompt': ''});
    }
    if (url.path.endsWith('/albums') && url.path.contains('/devices/')) {
      // Of a schedule, or else the frame's usual ones
      final of = url.pathSegments.length > 4 ? url.pathSegments[4] : '';
      if (request.method == 'PUT') {
        final body = jsonDecode(request.body) as Map;
        final ids = (body['album_ids'] as List).cast<int>();
        if (ids.any((id) => !_isOf(id, body['source']))) {
          return json({'error': 'album not found for source'}, 400);
        }
        scheduleAlbums = {
          ...scheduleAlbums,
          of: [
            for (final id in scheduleAlbums[of] ?? const <int>[])
              if (!_isOf(id, body['source'])) id,
            ...ids,
          ],
        };
      }
      final source = url.queryParameters['source'];
      return json({
        'album_ids': [
          for (final id in scheduleAlbums[of] ?? const <int>[])
            if (source == null || _isOf(id, source)) id,
        ],
      });
    }
    if (url.path.contains('/schedules/')) return json({});
    if (request.method == 'PUT' && url.pathSegments.length == 3) {
      final frame = frames.firstWhere(
        (f) => '${f['id']}' == url.pathSegments[2],
      )..addAll(jsonDecode(request.body) as Map<String, dynamic>);
      return json(frame);
    }
    if (url.path.endsWith('/refresh')) {
      if (onRead case final read? when !read()) {
        return json({'error': 'failed to fetch from device'}, 503);
      }
      return json(frames.first);
    }
    if (call == 'POST /api/devices') {
      final body = jsonDecode(request.body) as Map;
      final frame = {
        'id': frames.length + 1,
        'name': 'New',
        'host': body['host'],
        'frame_id': unreachedFrames ? '' : 'f${frames.length + 1}',
      };
      frames = [...frames, frame];
      return json(frame, 201);
    }
    if (url.path.endsWith('/wake')) {
      if (wakeError case (final status, final error)) {
        return json({'error': error}, status);
      }
      onWake?.call();
      return json({'status': 'sent'});
    }
    if (call == 'GET /api/albums') return json(albums);
    if (call == 'GET /api/gallery/photos') {
      await photosGate;
      final query = url.queryParameters;
      final album = query['album'];
      final all = [
        for (final p in photos)
          if ((album == null || '${p['album']}' == album) &&
              (query['source'] ?? p['source']) == p['source'] &&
              (query['connection_id'] ?? '${p['connection_id']}') ==
                  '${p['connection_id']}')
            p,
      ];
      final page = all
          .skip(int.parse(query['offset'] ?? '0'))
          .take(int.parse(query['limit'] ?? '50'))
          .toList();
      // As the server does: null, not an empty list
      return json({'photos': page.isEmpty ? null : page, 'total': all.length});
    }
    if (call == 'POST /api/gallery/upload') {
      if (uploadsLeft-- <= 0) {
        return json({'error': uploadError.$2}, uploadError.$1);
      }
      photos = [
        {'id': 1000 + photos.length, 'source': 'gallery'},
        ...photos,
      ];
      return json({'id': photos.first['id']}, 201);
    }
    if (call == 'POST /api/gallery/albums') {
      if (!galleryAlbums) return json({'message': 'Not Found'}, 404);
      final album = {
        'id': 50 + albums.length,
        'source': 'gallery',
        ...jsonDecode(request.body) as Map<String, dynamic>,
      };
      albums = [...albums, album];
      return json(album, 201);
    }
    if (photoBatches && call == 'POST /api/gallery/photos/delete') {
      await deleteGate;
      final ids = (jsonDecode(request.body) as Map)['ids'] as List;
      photos = [
        for (final p in photos)
          if (!ids.contains(p['id'])) p,
      ];
      return json({'status': 'deleted'});
    }
    if (!photoBatches && call == 'PUT /api/gallery/photos/album') {
      return json({'message': 'Not Found'}, 404);
    }
    if (request.method == 'PUT' && url.path.endsWith('/album')) {
      return json({'status': 'ok'});
    }
    if (url.path.endsWith('/push')) return json({'status': 'pushed'});
    if (url.path.endsWith('/push/preview')) {
      return json(pushPreview(jsonDecode(request.body) as Map));
    }
    if (call == 'DELETE /api/gallery/photos') {
      final source = url.queryParameters['source'];
      photos = [
        for (final p in photos)
          if (source != null && p['source'] != source) p,
      ];
      return json({'status': 'deleted'});
    }
    if (request.method == 'DELETE' && url.path.contains('/photos/')) {
      photos = [
        for (final p in photos)
          if ('${p['id']}' != url.pathSegments.last) p,
      ];
    }
    if (request.method == 'DELETE') return json({'status': 'ok'});
    return json({'message': 'Not Found'}, 404);
  });

  /// Whether the album [id] is of [source], as far as is known
  bool _isOf(int id, Object? source) =>
      albums.where((a) => a['id'] == id).every((a) => a['source'] == source);

  static http.Response _json(Object? body, [int status = 200]) =>
      http.Response(jsonEncode(body), status);

  /// What there is of its accounts, beyond what they copy
  http.Response? _account(http.Request request, Uri url) {
    final path = url.pathSegments;
    if (path[1] != 'connections') return null;
    final body = request.body.isEmpty ? null : jsonDecode(request.body);
    if (path.length == 2) {
      final added = {
        'id': 90 + connections.length,
        'connected': false,
        'name': '',
        ...body as Map<String, dynamic>,
      };
      connections = [...connections, added];
      return _json(added, 201);
    }
    final account = connections
        .where((c) => '${c['id']}' == path[2])
        .firstOrNull;
    if (account == null) return null;
    final rest = path.skip(3).join('/');
    if (rest.isEmpty && request.method == 'PUT') {
      account.addAll({
        ...body as Map<String, dynamic>,
        'config': {...?account['config'] as Map?, ...?body['config'] as Map?},
      });
      return _json(account);
    }
    if (rest.isEmpty) {
      if (inUse != null) return _json({'error': inUse}, 409);
      connections = [
        for (final c in connections)
          if (c != account) c,
      ];
      return _json({'status': 'ok'});
    }
    if (rest == 'test') {
      final helped = testCode != null && (body as Map)['otp_code'] == testCode;
      if (testError != null && !helped) return _json({'error': testError}, 400);
      account['connected'] = true;
      return _json(account);
    }
    if (rest == 'logout' || rest == 'clear') return _json({'status': 'ok'});
    if (rest == 'nextcloud/login') {
      if (request.method == 'POST') {
        return _json({'login_url': 'https://cloud.local/login'});
      }
      return _json(
        nextcloudLogins.length > 1
            ? nextcloudLogins.removeAt(0)
            : nextcloudLogins.single,
      );
    }
    if (rest == 'google/picker/session') {
      return _json({'id': 's 1', 'pickerUri': 'https://photos.local/pick'});
    }
    if (rest.startsWith('google/picker/poll/')) {
      return _json({
        'complete': picks.length > 1 ? picks.removeAt(0) : picks.single,
      });
    }
    if (rest.startsWith('google/picker/process/')) {
      return _json({'status': 'processing'}, 202);
    }
    if (rest.startsWith('google/picker/progress/')) {
      return _json(copies.length > 1 ? copies.removeAt(0) : copies.single);
    }
    return null;
  }

  /// Its own settings, account and addresses
  http.Response? _own(String call, http.Request request) {
    final body = request.body.isEmpty || !request.body.startsWith('{')
        ? null
        : jsonDecode(request.body) as Map;
    final id = request.url.pathSegments.last;
    switch (call) {
      case 'GET /api/status':
        return _json({'status': 'ok', 'version': '9.8.7'});
      case 'POST /api/settings':
        secrets.removeAll(body!['clear'] as List? ?? const []);
        for (final MapEntry(:key, :value)
            in (body['settings'] as Map<String, dynamic>).entries) {
          final secret = key.endsWith('_key') || key.endsWith('_token');
          secret ? secrets.add(key) : settings[key] = value as String;
        }
        if (settings['home_assistant_url'] case final url? when url != '') {
          homeAssistant = true;
        }
        return _json({'status': 'ok'});
      case 'POST /api/home-assistant/check':
        return homeAssistantError == null
            ? _json({'status': 'ok'})
            : _json({'error': homeAssistantError}, 502);
      case 'POST /api/auth/account':
        return body!['old_password'] == 'pw'
            ? _json({'status': 'ok'})
            : _json({'error': 'wrong password'}, 400);
      case 'GET /api/auth/sessions':
        return _json(sessions);
      case 'GET /api/auth/tokens':
        return _json(accessTokens);
      case 'POST /api/auth/rotate-secret':
        tokens.clear();
        return _json({'status': 'ok'});
    }
    if (call.contains(' /api/auth/tokens/')) {
      accessTokens = [
        for (final t in accessTokens)
          if ('${t['id']}' != id)
            t
          else if (request.method == 'PUT')
            {...t, ...body!},
      ];
      return _json({'status': 'ok'});
    }
    if (call.startsWith('DELETE /api/auth/sessions/')) {
      sessions = [
        for (final s in sessions)
          if ('${s['id']}' != id) s,
      ];
      return _json({'status': 'ok'});
    }
    if (call.contains(' /api/gallery/albums/')) {
      albums = [
        for (final a in albums)
          if ('${a['id']}' != id)
            a
          else if (request.method == 'PUT')
            {...a, ...body!},
      ];
      return _json({'status': 'ok'});
    }
    if (call.endsWith('/ota/channel')) {
      final kept = channel;
      if (kept == null) return _json({'message': 'Not Found'}, 404);
      switch (request.method) {
        case 'PUT':
          kept['pending'] = body!['channel'] as String;
        case 'DELETE':
          kept['pending'] = '';
      }
      return _json(kept);
    }
    if (call.endsWith('/http-password')) {
      final frame = frames.firstWhere(
        (f) => '${f['id']}' == request.url.pathSegments[2],
      );
      if (body!['http_password'] == 'bad') {
        return _json({'error': 'The frame rejected this password'}, 409);
      }
      final has = frame['http_password_set'] = body['http_password'] != '';
      return _json({'http_password_set': has, 'verified': true});
    }
    if (call.startsWith('DELETE /api/devices/')) {
      frames = [
        for (final f in frames)
          if ('${f['id']}' != id) f,
      ];
      return _json({'status': 'ok'});
    }
    return null;
  }

  /// Whether it is new enough to have albums in its gallery
  bool galleryAlbums = true;

  /// The release channel it knows of a frame. Null: an older server
  Map<String, String>? channel;

  String issue() {
    final token = fakeToken(now);
    tokens.add(token);
    return token;
  }
}
