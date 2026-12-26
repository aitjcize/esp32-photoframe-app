import 'dart:async';
import 'dart:io';

import 'package:esp32_photoframe_app/services/frame_http_client.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;

void main() {
  final url = Uri.parse('http://frame/api/rotate');

  test('a refused connection never carried the request', () async {
    final client = frameHttpClient(
      connect: (_, _) async => ConnectionTask.fromSocket(
        Future(() => throw const SocketException('No route to host')),
        () {},
      ),
    );
    addTearDown(client.close);
    await expectLater(
      client.post(url),
      throwsA(
        isA<NotConnectedException>().having(
          (e) => '$e',
          'text',
          'ClientException with SocketException: No route to host, uri=$url',
        ),
      ),
    );
  });

  test('a connection that cannot even start is one too', () async {
    final client = frameHttpClient(
      connect: (_, _) => throw const SocketException('Failed host lookup'),
    );
    addTearDown(client.close);
    await expectLater(client.post(url), throwsA(isA<NotConnectedException>()));
  });

  test('a server with https gets an encrypted connection', () async {
    final asked = <String>[];
    SocketConnect refuse(String how) => (host, port) {
      asked.add('$how $host:$port');
      throw const SocketException('No route to host');
    };
    final client = frameHttpClient(
      connect: refuse('plain'),
      connectSecurely: refuse('secure'),
    );
    addTearDown(client.close);
    for (final url in ['https://server/api', 'http://server:9607/api']) {
      await expectLater(
        client.get(Uri.parse(url)),
        throwsA(isA<NotConnectedException>()),
      );
    }
    expect(asked, ['secure server:443', 'plain server:9607']);
  });

  test('a silent frame is given up on, and the attempt cancelled', () async {
    var cancelled = false;
    final client = frameHttpClient(
      connectTimeout: () => const Duration(milliseconds: 20),
      connect: (_, _) async => ConnectionTask.fromSocket(
        Completer<Socket>().future,
        () => cancelled = true,
      ),
    );
    addTearDown(client.close);
    await expectLater(client.post(url), throwsA(isA<NotConnectedException>()));
    expect(cancelled, isTrue);
  });

  test(
    'no request goes out on a connection the frame may have slept through',
    () async {
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => server.close(force: true));
      server.listen((request) => request.response.close());
      var connections = 0;
      var asleep = false;
      Duration? limit;
      final client = frameHttpClient(
        connectTimeout: () => limit,
        connect: (_, _) {
          if (asleep) throw const SocketException('No route to host');
          connections++;
          return Socket.startConnect(InternetAddress.loopbackIPv4, server.port);
        },
      );
      addTearDown(client.close);
      // A frame that can't be woken keeps its connection
      await client.get(url);
      await Future<void>.delayed(const Duration(milliseconds: 1100));
      await client.get(url);
      expect(connections, 1);
      // Not once it can be
      limit = const Duration(seconds: 5);
      await client.get(url);
      expect(connections, 2);
      await client.get(url);
      expect(connections, 2);
      asleep = true;
      await Future<void>.delayed(const Duration(milliseconds: 1100));
      await expectLater(
        client.post(url),
        throwsA(isA<NotConnectedException>()),
      );
    },
  );

  test('a connection lost after it was made may have carried it', () async {
    final server = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(server.close);
    server.listen((socket) => socket.listen((_) => socket.destroy()));
    final client = frameHttpClient(
      connect: (_, _) =>
          Socket.startConnect(InternetAddress.loopbackIPv4, server.port),
    );
    addTearDown(client.close);
    await expectLater(
      client.post(url, body: 'x'),
      throwsA(
        allOf(isA<http.ClientException>(), isNot(isA<NotConnectedException>())),
      ),
    );
  });
}
