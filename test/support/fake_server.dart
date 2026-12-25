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

  /// Holds back sign-ins while set
  Future<void>? loginGate;
  final calls = <String>[];
  final bodies = <Object?>[];

  late final http.Client client = MockClient((request) async {
    final url = request.url;
    if (!up || url.host != host) throw http.ClientException('no route');
    final call = '${request.method} ${url.path}';
    calls.add(call);
    bodies.add(request.body.isEmpty ? null : jsonDecode(request.body));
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
    if (call == 'GET /api/devices') return json(frames);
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
    if (request.method == 'DELETE') return json({'status': 'ok'});
    return json({'message': 'Not Found'}, 404);
  });

  String issue() {
    final token = fakeToken(now);
    tokens.add(token);
    return token;
  }
}
