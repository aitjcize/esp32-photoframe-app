import 'dart:async';
import 'dart:convert';

import 'package:esp32_photoframe_app/models/device.dart';
import 'package:esp32_photoframe_app/services/device_discovery.dart';
import 'package:fake_async/fake_async.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:nsd/nsd.dart' as nsd;

nsd.Service service({
  String? name = 'esp32-pframe',
  String? host = '192.168.1.20',
  int? port = 80,
  String? txtName,
  String? txtHost,
}) => nsd.Service(
  name: name,
  type: '_esp32-pframe._tcp',
  host: host,
  port: port,
  txt: {
    if (txtName != null) 'name': utf8.encode(txtName),
    if (txtHost != null) 'host': utf8.encode(txtHost),
  },
);

void main() {
  late DeviceDiscovery discovery;
  late List<List<Device>> found;
  late List<Set<String>> online;

  setUp(() {
    discovery = DeviceDiscovery();
    found = [];
    online = [];
    discovery.devices.listen(found.add);
    discovery.onlineHosts.listen(online.add);
  });

  tearDown(() => discovery.dispose());

  group('advertisements', () {
    test('a frame is listed under its TXT name and .local host', () async {
      discovery.handleServiceFound(
        service(
          txtName: 'Living room',
          txtHost: 'living-room.local',
          port: 8080,
        ),
      );
      await pumpEventQueue();
      final d = found.single.single;
      expect(d.name, 'Living room');
      expect(d.host, 'living-room.local');
      expect(d.port, 8080);
      expect(discovery.currentDevices, [d]);
      // Found means it answered: online at once.
      expect(online.single, {'living-room.local'});
      expect(discovery.currentOnlineHosts, {'living-room.local'});
    });

    test(
      'without TXT records the service name and resolved host are used',
      () async {
        discovery.handleServiceFound(service(name: 'frame-1'));
        await pumpEventQueue();
        expect(found.single.single.name, 'frame-1');
        expect(found.single.single.host, '192.168.1.20');
      },
    );

    test('without a name at all the host names it', () async {
      discovery.handleServiceFound(service(name: null));
      await pumpEventQueue();
      expect(found.single.single.name, '192.168.1.20');
    });

    test('a service without host or port is ignored', () async {
      discovery.handleServiceFound(service(host: null));
      discovery.handleServiceFound(service(port: null));
      await pumpEventQueue();
      expect(found, isEmpty);
    });

    test('the same host found twice is listed once, updated', () async {
      discovery.handleServiceFound(service(txtName: 'Old'));
      discovery.handleServiceFound(service(txtName: 'New'));
      await pumpEventQueue();
      expect(found.last.map((d) => d.name), ['New']);
    });

    // A TXT host is used only when it is a .local name; the resolved host
    // only when it is .local or on the local network.
    for (final (resolved, txtHost, expected) in [
      ('192.168.1.20', 'evil.example.com', '192.168.1.20'),
      ('192.168.1.20', 'not a host', '192.168.1.20'),
      ('10.0.0.5', null, '10.0.0.5'),
      ('172.16.0.1', null, '172.16.0.1'),
      ('172.31.255.1', null, '172.31.255.1'),
      ('127.0.0.1', null, '127.0.0.1'),
      ('169.254.3.4', null, '169.254.3.4'),
      ('fd00::1', null, 'fd00::1'),
      ('fe80::1', null, 'fe80::1'),
      ('frame.local', null, 'frame.local'),
      ('8.8.8.8', 'frame.local', 'frame.local'),
      ('8.8.8.8', null, null),
      ('172.32.0.1', null, null),
      ('2001:db8::1', null, null),
      ('attacker.example.com', null, null),
      ('-bad-.local', null, null),
    ]) {
      test('resolved $resolved with TXT host $txtHost -> $expected', () async {
        discovery.handleServiceFound(service(host: resolved, txtHost: txtHost));
        await pumpEventQueue();
        if (expected == null) {
          expect(found, isEmpty);
        } else {
          expect(found.single.single.host, expected);
        }
      });
    }

    test('starting discovery clears what was found', () async {
      discovery.handleServiceFound(service());
      await pumpEventQueue();
      // The platform side is missing in a unit test; the list is cleared
      // before it is reached.
      await expectLater(discovery.startDiscovery(), throwsA(anything));
      await pumpEventQueue();
      expect(found.last, isEmpty);
      expect(discovery.currentDevices, isEmpty);
    });
  });

  group('online check', () {
    const study = Device(name: 'Study', host: 'study.local');
    const hall = Device(name: 'Hall', host: 'hall.local', port: 8080);
    const gone = Device(name: 'Gone', host: 'gone.local');

    /// Answers /api/time per host: 200, 401, an error status, or nothing.
    http.Client frames(List<http.Request> seen) => MockClient((r) async {
      seen.add(r);
      switch (r.url.host) {
        case 'study.local':
          return http.Response('{"time":1}', 200);
        case 'hall.local':
          return http.Response('{"error":"auth"}', 401);
        case 'gone.local':
          throw http.ClientException('unreachable');
      }
      return http.Response('', 500);
    });

    test('a frame that answers, even 401, is online', () async {
      final seen = <http.Request>[];
      await http.runWithClient(() async {
        discovery.startOnlineCheck([study, hall, gone]);
        await pumpEventQueue();
      }, () => frames(seen));
      expect(online.single, {'study.local', 'hall.local'});
      expect(
        seen.map((r) => r.url.toString()),
        unorderedEquals([
          'http://study.local/api/time',
          'http://hall.local:8080/api/time',
          'http://gone.local/api/time',
        ]),
      );
      // Pinged without the saved password, which could cost a lockout.
      expect(seen.every((r) => r.headers['authorization'] == null), isTrue);
    });

    test('frames are pinged again every 15 seconds until stopped', () {
      fakeAsync((async) {
        final seen = <http.Request>[];
        http.runWithClient(() {
          discovery.startOnlineCheck([study]);
        }, () => frames(seen));
        async.flushMicrotasks();
        expect(seen, hasLength(1));
        async.elapse(const Duration(seconds: 45));
        expect(seen, hasLength(4));
        http.runWithClient(
          () => discovery.updateSavedDevices([study, hall]),
          () => frames(seen),
        );
        async.flushMicrotasks();
        expect(seen, hasLength(6));
        async.elapse(const Duration(seconds: 15));
        expect(seen, hasLength(8));
        discovery.stopDiscovery();
        async.elapse(const Duration(minutes: 1));
        expect(seen, hasLength(8));
      });
    });

    test('a frame that stops answering drops out of the online set', () async {
      var up = true;
      await http.runWithClient(
        () async {
          discovery.startOnlineCheck([study]);
          await pumpEventQueue();
          up = false;
          discovery.updateSavedDevices([study]);
          await pumpEventQueue();
        },
        () => MockClient(
          (r) async => up
              ? http.Response('{}', 200)
              : throw http.ClientException('down'),
        ),
      );
      expect(online, [
        {'study.local'},
        <String>{},
      ]);
    });

    test('a frame that does not answer in 3 seconds is offline', () {
      fakeAsync((async) {
        http.runWithClient(() {
          discovery.startOnlineCheck([study]);
        }, () => MockClient((_) => Completer<http.Response>().future));
        async.elapse(const Duration(seconds: 2));
        expect(online, isEmpty);
        async.elapse(const Duration(seconds: 2));
        expect(online.single, isEmpty);
        discovery.stopDiscovery();
      });
    });
  });
}
