import 'dart:async';
import 'dart:io';

import 'package:http/http.dart' as http;
import 'package:http/io_client.dart';

/// No connection was made, so the frame cannot have seen the request: the one
/// failure after which sending it again can't do it twice.
class NotConnectedException extends http.ClientException {
  NotConnectedException(this.cause, [Uri? uri]) : super('$cause', uri);

  final Object cause;

  @override
  String toString() => 'ClientException with $cause, uri=$uri';
}

typedef SocketConnect =
    Future<ConnectionTask<Socket>> Function(String host, int port);

/// A frame can fall asleep without closing its connections. One kept longer
/// than this may be dead, and a request sent on it can't safely be repeated.
const _wakeableIdle = Duration(seconds: 1);

class _FrameHttpClient extends IOClient {
  _FrameHttpClient(this._inner, this._wakeable)
    : _defaultIdle = _inner.idleTimeout,
      super(_inner);

  final HttpClient _inner;
  final bool Function() _wakeable;
  final Duration _defaultIdle;

  @override
  Future<IOStreamedResponse> send(http.BaseRequest request) async {
    final idle = _wakeable() ? _wakeableIdle : _defaultIdle;
    if (idle != _inner.idleTimeout) {
      // Zero first: it also closes those left from before the change
      _inner.idleTimeout = Duration.zero;
      await Future<void>.delayed(Duration.zero);
      _inner.idleTimeout = idle;
    }
    return super.send(request);
  }
}

/// A client that tells a failure to connect ([NotConnectedException]) from a
/// connection lost later. [connectTimeout] is asked for each request; null
/// leaves it to the system, which can take over a minute, and says that the
/// frame can't be woken.
http.Client frameHttpClient({
  Duration? Function()? connectTimeout,
  SocketConnect connect = Socket.startConnect,
  SocketConnect connectSecurely = SecureSocket.startConnect,
}) {
  final client = HttpClient();
  client.connectionFactory = (uri, proxyHost, proxyPort) async {
    Never failed(Object e) => throw NotConnectedException(e, uri);
    final ConnectionTask<Socket> task;
    try {
      // Dart leaves the encryption to this, except through a proxy
      task = uri.isScheme('https') && proxyHost == null
          ? await connectSecurely(uri.host, uri.port)
          : await connect(proxyHost ?? uri.host, proxyPort ?? uri.port);
    } catch (e) {
      failed(e);
    }
    var socket = task.socket;
    final limit = connectTimeout?.call();
    if (limit != null) {
      socket = socket.timeout(
        limit,
        onTimeout: () {
          // One that connects anyway must not linger
          task.socket.then((s) => s.destroy()).ignore();
          task.cancel();
          throw const SocketException('Connection timed out');
        },
      );
    }
    final result = socket.onError((Object e, _) => failed(e));
    // It may fail before HttpClient listens
    result.ignore();
    return ConnectionTask.fromSocket(result, task.cancel);
  };
  return _FrameHttpClient(client, () => connectTimeout?.call() != null);
}
