import 'dart:convert';

import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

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

  final String host;
  bool up = true;
  bool initialized = true;

  /// Older servers have no refresh endpoint
  bool refreshes = true;
  DateTime now = DateTime.utc(2027, 1, 1);

  /// Tokens it accepts
  final tokens = <String>{};
  List<Map<String, Object?>> frames = [];

  /// What it answers a wake with, if not success
  (int, String)? wakeError;
  void Function()? onWake;

  /// What it sent to frames last, by its number for them
  Map<int, List<int>> pictures = {};

  /// Holds back those pictures while set
  Future<void>? picturesGate;

  /// The gallery, newest first
  List<Map<String, Object?>> photos = [];
  List<Map<String, Object?>> albums = [];

  /// What it answers uploads with once [uploadsLeft] have gone through
  (int, String) uploadError = (400, 'uploaded file is not a supported image');
  int uploadsLeft = 1000;

  List<Map<String, Object?>> connections = [];

  /// The address it was given for frames, if any
  String? frameBase;

  /// The URLs it knows a frame fetches from it at
  List<String> frameUrls = [];

  /// The settings it last had from a frame
  Map<String, Object?>? frameConfig;

  /// What it says of handing changed settings to the frame, and what holds that
  /// answer back while set
  String pushResult = 'offline';
  Future<void>? pushGate;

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

  /// Whether it is copying photos, and what went wrong last
  bool syncing = false;
  String syncError = '';

  /// The services it has an API key for, and what it answers a picture with
  Set<String> makers = {};
  http.Response Function()? onMake;
  Map<String, List<int>> scheduleAlbums = {};

  /// Holds back changes to a frame's albums while set
  Future<void>? albumsGate;

  /// Calls that fail, by their call
  final failing = <String>{};

  /// The same, the first time only
  final failingOnce = <String>{};

  /// Holds back the settings while set
  Future<void>? settingsGate;

  /// Holds back photo lists while set
  Future<void>? photosGate;

  /// Holds back sign-ins while set
  Future<void>? loginGate;
  final calls = <String>[];
  final bodies = <Object?>[];

  late final http.Client client = MockClient((request) async {
    final url = request.url;
    if (!up || url.host != host) throw http.ClientException('no route');
    final call = '${request.method} ${url.path}';
    calls.add(call);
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
    if (failing.contains(call) || failingOnce.remove(call)) {
      return json({'error': 'it broke'}, 500);
    }
    if (call == 'GET /api/devices') return json(frames);
    if (call == 'POST /api/ai/generate' && onMake != null) return onMake!();
    if (url.path.endsWith('/picture')) {
      await picturesGate;
      return switch (pictures[int.parse(url.pathSegments[2])]) {
        null => json({'error': 'no picture'}, 404),
        final bytes => http.Response.bytes(bytes, 200),
      };
    }
    if (call == 'GET /api/connections') return json(connections);
    if (url.path.endsWith('/remote-albums')) {
      return switch (remoteAlbums[int.parse(url.pathSegments[2])]) {
        null => json({'error': remoteError.$2}, remoteError.$1),
        final all => json(all),
      };
    }
    if (url.path.endsWith('/remote-folders')) return json(remoteFolders);
    if (call.startsWith('POST') &&
        (url.path.endsWith('/sync-albums') || url.path.endsWith('/topics'))) {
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
      });
    }
    if (call.startsWith('GET') && url.path.endsWith('/config')) {
      return json({'server_urls': frameUrls, 'config': ?frameConfig});
    }
    if (call.startsWith('PUT') && url.path.endsWith('/config')) {
      final pushed = pushResult;
      await pushGate;
      frameConfig = {...(jsonDecode(request.body) as Map)['config'] as Map};
      return json({'status': 'updated', 'push_result': pushed});
    }
    if (call == 'POST /api/auth/tokens') return json({'token': 'new-token'});
    if (request.method == 'PUT' && url.pathSegments.length == 5) {
      final frame = frames.firstWhere(
        (f) => '${f['id']}' == url.pathSegments[2],
      );
      final id = url.pathSegments[4];
      frame['schedule_bindings'] = [
        for (final b in frame['schedule_bindings'] as List? ?? const [])
          if ((b as Map)['schedule_id'] != id) b,
        {'schedule_id': id, ...jsonDecode(request.body) as Map},
      ];
      if (schedulePrompts) return json({'ai_prompt': ''});
    }
    if (url.path.endsWith('/albums') && url.path.contains('/devices/')) {
      // Of a schedule, or else the frame's usual ones
      final of = url.pathSegments.length > 4 ? url.pathSegments[4] : '';
      if (request.method == 'PUT') {
        final ids = (jsonDecode(request.body) as Map)['album_ids'] as List;
        scheduleAlbums = {...scheduleAlbums, of: ids.cast<int>()};
      }
      return json({'album_ids': scheduleAlbums[of] ?? []});
    }
    if (url.path.contains('/schedules/')) return json({});
    if (request.method == 'PUT' && url.pathSegments.length == 3) {
      final frame = frames.firstWhere(
        (f) => '${f['id']}' == url.pathSegments[2],
      )..addAll(jsonDecode(request.body) as Map<String, dynamic>);
      return json(frame);
    }
    if (url.path.endsWith('/refresh')) return json(frames.first);
    if (call == 'POST /api/devices') {
      final body = jsonDecode(request.body) as Map;
      final frame = {
        'id': frames.length + 1,
        'name': 'New',
        'host': body['host'],
        'frame_id': 'f${frames.length + 1}',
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
      final album = {
        'id': 50 + albums.length,
        'source': 'gallery',
        ...jsonDecode(request.body) as Map<String, dynamic>,
      };
      albums = [...albums, album];
      return json(album, 201);
    }
    if (request.method == 'PUT' && url.path.endsWith('/album')) {
      return json({'status': 'ok'});
    }
    if (url.path.endsWith('/push')) return json({'status': 'pushed'});
    if (request.method == 'DELETE' && url.path.contains('/photos/')) {
      photos = [
        for (final p in photos)
          if ('${p['id']}' != url.pathSegments.last) p,
      ];
    }
    if (request.method == 'DELETE') return json({'status': 'ok'});
    return json({'message': 'Not Found'}, 404);
  });

  String issue() {
    final token = fakeToken(now);
    tokens.add(token);
    return token;
  }
}
