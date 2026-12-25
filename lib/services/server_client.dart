import 'dart:async';
import 'dart:convert';

import 'package:http/http.dart' as http;

import '../models/server.dart';

class ServerException implements Exception {
  const ServerException(this.message, {this.status});

  final String message;

  /// Null when the server didn't answer
  final int? status;

  @override
  String toString() => message;
}

/// The login expired or was signed out on the server.
class ServerSignedOutException extends ServerException {
  const ServerSignedOutException()
    : super('Sign in to your PhotoFrame server again.', status: 401);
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

/// The PhotoFrame server's API, as the user signed in with [token].
class ServerClient {
  ServerClient({
    required this.address,
    required http.Client client,
    this.token = '',
    this.onToken,
    DateTime Function() now = DateTime.now,
  }) : _http = client,
       _now = now;

  final Uri address;
  String token;

  /// Called with a new token, to be kept in place of the last one.
  final Future<void> Function(String token)? onToken;

  final http.Client _http;
  final DateTime Function() _now;
  Future<void>? _refreshing;

  static const _timeout = Duration(seconds: 15);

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

  /// Has the server send [frame] its wake signal.
  Future<void> wake(ServerFrame frame) =>
      _authed('POST', 'devices/${frame.id}/wake', timeout: _wakeTimeout);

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
    Duration timeout = _timeout,
  }) async {
    await (_refreshing ??= _refreshIfDue().whenComplete(
      () => _refreshing = null,
    ));
    try {
      return await _send(method, path, body: body, timeout: timeout);
    } on ServerException catch (e) {
      if (e.status == 401) throw const ServerSignedOutException();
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

  Future<Object?> _send(
    String method,
    String path, {
    Object? body,
    Duration timeout = _timeout,
  }) async {
    final request =
        http.Request(method, address.replace(path: '${address.path}/api/$path'))
          // A login must not follow a redirect to another host
          ..followRedirects = false;
    if (token.isNotEmpty) request.headers['authorization'] = 'Bearer $token';
    if (body != null) {
      request.headers['content-type'] = 'application/json';
      request.body = jsonEncode(body);
    }
    final http.Response response;
    try {
      response = await () async {
        return http.Response.fromStream(await _http.send(request));
      }().timeout(timeout);
    } catch (_) {
      throw ServerException(
        'Your PhotoFrame server at $_shown did not answer.',
      );
    }
    Object? json;
    try {
      json = jsonDecode(utf8.decode(response.bodyBytes));
    } on FormatException {
      json = null;
    }
    if (response.statusCode >= 200 && response.statusCode < 300) return json;
    final error = json is Map ? json['error'] : null;
    throw ServerException(
      error is String && error.isNotEmpty
          ? error
          : 'The server answered with an error (${response.statusCode}).',
      status: response.statusCode,
    );
  }

  String get _shown =>
      address.hasPort ? '${address.host}:${address.port}' : address.host;
}
