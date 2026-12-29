import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:esp32_photoframe_app/models/device.dart';
import 'package:esp32_photoframe_app/services/device_discovery.dart';
import 'package:esp32_photoframe_app/services/wifi_binding.dart';
import 'package:fake_async/fake_async.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:nsd/nsd.dart' as nsd;
import 'package:nsd_platform_interface/nsd_platform_interface.dart'
    show NsdPlatformInterface;

import 'support/harness.dart';

nsd.Service service({
  String? name = 'esp32-pframe',
  String? host = '192.168.1.20',
  int? port = 80,
  String? txtName,
  String? txtHost,
  String? id,
}) => nsd.Service(
  name: name,
  type: '_esp32-pframe._tcp',
  host: host,
  port: port,
  txt: {
    if (txtName != null) 'name': utf8.encode(txtName),
    if (txtHost != null) 'host': utf8.encode(txtHost),
    if (id != null) 'id': utf8.encode(id),
  },
);

/// The saved frames' pings among [seen], without the hotspot probes
List<http.Request> pings(List<http.Request> seen) =>
    seen.where((r) => r.url.path == '/api/time').toList();

class FakeNsd extends NsdPlatformInterface {
  int started = 0;
  final running = <nsd.Discovery>[];

  /// Called shortly after a search starts, to report services
  void Function(nsd.Discovery)? onStart;

  @override
  Future<nsd.Discovery> startDiscovery(
    String serviceType, {
    bool autoResolve = true,
    nsd.IpLookupType ipLookupType = nsd.IpLookupType.none,
  }) async {
    await Future<void>.delayed(Duration.zero);
    final discovery = nsd.Discovery('${++started}');
    running.add(discovery);
    Timer(const Duration(milliseconds: 1), () => onStart?.call(discovery));
    return discovery;
  }

  @override
  Future<void> stopDiscovery(nsd.Discovery discovery) async =>
      running.remove(discovery);

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  late DeviceDiscovery discovery;
  late List<List<Device>> found;
  late List<Set<String>> online;

  late List<bool> bindings;
  late FakeHotspotWifi hotspots;
  late FakeNsd platform;

  setUp(() {
    NsdPlatformInterface.instance = platform = FakeNsd();
    bindings = [];
    hotspots = FakeHotspotWifi();
    discovery = DeviceDiscovery(
      wifiBinding: WifiBinding((wifiOnly) async => bindings.add(wifiOnly)),
      hotspotWifi: hotspots,
    );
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

    test('a frame is found by its ID while it answers', () async {
      var up = true;
      discovery.handleServiceFound(
        service(txtHost: 'other.local', id: 'aabbccddeeff'),
      );
      discovery.handleServiceFound(
        service(txtHost: 'hall.local', id: 'aabbccd1a2b3'),
      );
      await http.runWithClient(
        () async {
          final frame = await discovery.findAwake(
            'PhotoFrame - 1A2B3',
            settle: Duration.zero,
          );
          expect(frame?.host, 'hall.local');
          up = false;
          expect(
            await discovery.findAwake(
              'PhotoFrame - 1A2B3',
              settle: Duration.zero,
            ),
            isNull,
          );
        },
        () => MockClient((r) async {
          expect(r.url.host, 'hall.local');
          // A password is an answer too
          if (up) return http.Response('authentication required', 401);
          throw const SocketException('asleep');
        }),
      );
    });

    test('a frame the phone could not resolve while it started is found by '
        'searching again', () async {
      await discovery.searchAgain();
      platform.onStart = (search) {
        // The first search after the wake still comes too early
        if (platform.started >= 3) {
          search.add(service(txtHost: 'hall.local', id: 'aabbccd1a2b3'));
        }
      };
      await http.runWithClient(() async {
        Device? frame;
        for (var i = 0; i < 20 && frame == null; i++) {
          frame = await discovery.findAwake(
            'PhotoFrame - 1A2B3',
            settle: const Duration(milliseconds: 10),
            stale: const Duration(milliseconds: 20),
          );
          await Future<void>.delayed(const Duration(milliseconds: 5));
        }
        expect(frame?.host, 'hall.local');
        expect(platform.started, 3);
      }, () => MockClient((_) async => http.Response('{}', 200)));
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
      await http.runWithClient(
        discovery.startDiscovery,
        () => MockClient((_) => throw http.ClientException('no hotspot')),
      );
      await pumpEventQueue();
      expect(found.last, isEmpty);
      expect(discovery.currentDevices, isEmpty);
    });
  });

  group('searching again', () {
    test('replaces the search and keeps what was found', () async {
      await discovery.searchAgain();
      platform.running.single.add(service(txtHost: 'old.local'));
      await discovery.searchAgain();
      expect(platform.started, 2);
      platform.running.single.add(service(txtHost: 'new.local'));
      expect(discovery.currentDevices.map((d) => d.host), [
        'old.local',
        'new.local',
      ]);
    });

    test('leaves one search when asked twice, none once stopped', () async {
      await Future.wait([discovery.searchAgain(), discovery.searchAgain()]);
      expect(platform.running, hasLength(1));
      final last = discovery.searchAgain();
      await discovery.stopDiscovery();
      await last;
      expect(platform.running, isEmpty);
    });
  });

  group('waiting for a frame that was set up', () {
    const id = 'aabbccd1a2b3';
    http.Response info(String id) =>
        http.Response(jsonEncode({'device_id': id}), 200);

    /// The wait's result after [time], with [answer] to each request at the
    /// name's own address, and [renamed] at the one a second frame gets
    Object? wait(
      http.Response Function(int request) answer, {
      http.Response Function()? renamed,
      Duration time = const Duration(seconds: 30),
      void Function()? during,
    }) => fakeAsync((async) {
      Object? up; // the frame, or false once the wait gave up
      var requests = 0;
      http.runWithClient(
        () {
          discovery
              .waitForFrame(name: 'Living Room', setupSsid: hotspotSsidFor(id))
              .then((value) => up = value ?? false);
        },
        () => MockClient((r) async {
          expect(r.url.path, '/api/system-info');
          if (r.url.host == 'living-room-2.local') return renamed!();
          expect(r.url.host, 'living-room.local');
          return answer(++requests);
        }),
      );
      async.elapse(const Duration(seconds: 5));
      during?.call();
      async.elapse(time);
      return up;
    });

    test('asks until it answers, then lists it', () {
      expect(
        wait((n) => n < 4 ? throw const SocketException('down') : info(id)),
        isA<SetUpFrame>().having((f) => f.info?.deviceId, 'id', id),
      );
      final d = discovery.currentDevices.single;
      expect((d.name, d.host), ('Living Room', 'living-room.local'));
    });

    test('is not satisfied by another frame of that name', () {
      expect(wait((_) => info('aabbccdffff0')), isNull);
      expect(discovery.currentDevices, isEmpty);
    });

    test('takes a frame that asks for its password', () {
      expect(
        wait((_) => http.Response('{"error":"authentication required"}', 401)),
        // Which it is stays unknown
        isA<SetUpFrame>().having((f) => f.info, 'info', isNull),
      );
    });

    test('forgets where it was before setup', () {
      discovery.handleServiceFound(service(txtHost: 'living-room.local'));
      wait(
        (_) => throw const SocketException('down'),
        during: () => expect(discovery.currentDevices, isEmpty),
      );
    });

    test('beside a frame of that name, takes the one that was set up', () {
      void find(String host) => discovery.handleServiceFound(
        service(txtName: 'Living Room', txtHost: host),
      );
      expect(
        wait(
          (_) => info('aabbccdffff0'),
          during: () => find('living-room.local'),
        ),
        isNull,
      );
      expect(
        wait(
          (_) => info('aabbccdffff0'),
          renamed: () => info(id),
          during: () => find('living-room-2.local'),
        ),
        isA<SetUpFrame>().having(
          (f) => f.device.host,
          'host',
          'living-room-2.local',
        ),
      );
    });

    test('gives up in the end, and when the screen is left', () {
      http.Response down(int _) => throw const SocketException('down');
      expect(wait(down, time: const Duration(minutes: 2)), isFalse);
      expect(wait(down, during: discovery.stopDiscovery), isFalse);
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
        pings(seen).map((r) => r.url.toString()),
        unorderedEquals([
          'http://study.local/api/time',
          'http://hall.local:8080/api/time',
          'http://gone.local/api/time',
        ]),
      );
      // Pinged without the saved password, which could cost a lockout.
      expect(seen.every((r) => r.headers['authorization'] == null), isTrue);
    });

    test('the server is asked only when no frame answers here', () async {
      final asked = <List<Device>>[];
      discovery.askServer = (devices) async {
        asked.add([...devices]);
        return {gone};
      };
      await http.runWithClient(() async {
        discovery.startOnlineCheck([study, gone]);
        await pumpEventQueue();
        expect(asked, isEmpty);
        expect(online.last, {'study.local'});

        discovery.updateSavedDevices([gone]);
        await pumpEventQueue();
        expect(asked, [
          [gone],
        ]);
        expect(online.last, {'gone.local'});
        expect(await discovery.isReachable(gone), isTrue);

        const remote = Device(name: 'Remote', host: 'study.tail1.ts.net');
        asked.clear();
        await http.runWithClient(
          () async {
            discovery.updateSavedDevices([remote, gone]);
            await pumpEventQueue();
          },
          () => MockClient((r) async {
            if (r.url.host != remote.host) throw http.ClientException('no');
            return http.Response('{}', 200);
          }),
        );
        expect(asked, [
          [gone],
        ], reason: 'a frame on Tailscale answers away from home too');
        expect(online.last, {remote.host, 'gone.local'});
        asked.clear();
        await http.runWithClient(() async {
          discovery.updateSavedDevices([remote]);
          await pumpEventQueue();
        }, () => MockClient((_) async => http.Response('{}', 200)));
        expect(asked, isEmpty, reason: 'there is nothing to ask');

        discovery.askServer = (_) async => throw Exception('signed out');
        discovery.updateSavedDevices([gone]);
        await pumpEventQueue();
        expect(online.last, isEmpty);
        expect(await discovery.isReachable(gone), isFalse);
        expect(await discovery.isReachable(study), isTrue);
      }, () => frames([]));
    });

    test('a frame that reports to the server shows up and goes at once', () {
      fakeAsync((async) {
        var up = <Device>{}, awake = false;
        final asked = <List<Device>>[];
        discovery.askReported = (devices) async {
          asked.add([...devices]);
          return up;
        };
        http.runWithClient(
          () => discovery.startOnlineCheck([study, gone]),
          () => MockClient((r) async {
            // A sleeping frame keeps the check waiting
            if (r.url.host == gone.host && !awake) {
              return Completer<Never>().future;
            }
            return http.Response('{}', 200);
          }),
        );
        async.elapse(const Duration(seconds: 4));
        expect(online.last, {study.host});

        up = {gone};
        awake = true;
        async.elapse(const Duration(seconds: 1));
        expect(online.last, {study.host, gone.host});
        up = {};
        awake = false;
        async.elapse(const Duration(seconds: 8));
        expect(online.last, {study.host}, reason: 'before the next sweep');

        expect(asked.length, 3);
        expect(asked.first, [study, gone]);
        discovery.stopDiscovery();
        async.elapse(const Duration(minutes: 1));
        expect(asked.length, 3);
      });
    });

    test('a frame that reports is online while it draws a picture', () {
      fakeAsync((async) {
        var draws = false;
        discovery.askReported = (_) async => {gone};
        http.runWithClient(
          () => discovery.startOnlineCheck([study, gone]),
          () => MockClient((r) async {
            if (r.url.host == gone.host && draws) {
              return Completer<Never>().future;
            }
            return http.Response('{}', 200);
          }),
        );
        async.elapse(const Duration(seconds: 1));
        online.clear();
        for (var i = 0; i < 3; i++) {
          draws = true;
          async.elapse(const Duration(seconds: 45));
          draws = false;
          async.elapse(const Duration(seconds: 30));
        }
        expect(online, everyElement({study.host, gone.host}));
        discovery.stopDiscovery();
        expect(async.pendingTimers, isEmpty);
      });
    });

    test('one that drew as the list was opened is online too', () {
      fakeAsync((async) {
        discovery.askReported = (_) =>
            Future.delayed(const Duration(seconds: 4), () => {gone});
        http.runWithClient(
          () => discovery.startOnlineCheck([study, gone]),
          () => frames([]),
        );
        async.elapse(const Duration(seconds: 5));
        online.clear();
        async.elapse(const Duration(seconds: 45));
        expect(online, everyElement({study.host, gone.host}));
        discovery.stopDiscovery();
      });
    });

    test('a frame silent for longer than it draws is offline', () {
      fakeAsync((async) {
        discovery.askReported = (_) async => {gone};
        http.runWithClient(
          () => discovery.startOnlineCheck([study, gone]),
          () => frames([]),
        );
        async.elapse(const Duration(seconds: 55));
        expect(online.last, {study.host, gone.host});
        async.elapse(const Duration(seconds: 25));
        online.clear();
        async.elapse(const Duration(minutes: 5));
        expect(online, isNotEmpty);
        expect(online, everyElement({study.host}));
        discovery.stopDiscovery();
      });
    });

    test('a silent frame that does not report is offline', () {
      fakeAsync((async) {
        discovery.askReported = (_) async => {study};
        http.runWithClient(
          () => discovery.startOnlineCheck([study, gone]),
          () => frames([]),
        );
        async.elapse(const Duration(seconds: 20));
        expect(online, everyElement({study.host}));
        discovery.stopDiscovery();
      });
    });

    test('a ping under way does not undo a report', () {
      fakeAsync((async) {
        var up = <Device>{}, pinged = 0;
        discovery.askReported = (_) async => up;
        http.runWithClient(
          () => discovery.startOnlineCheck([gone]),
          () => MockClient((r) async {
            if (r.url.host != gone.host) throw http.ClientException('no');
            // The sweep at 15 s starts just before the frame does
            if (++pinged <= 2) return Completer<Never>().future;
            await Future<void>.delayed(const Duration(milliseconds: 2500));
            return http.Response('{}', 200);
          }),
        );
        async.elapse(const Duration(milliseconds: 14999));
        expect(online.last, isEmpty);
        up = {gone};
        async.elapse(const Duration(milliseconds: 1));
        online.clear();
        async.elapse(const Duration(seconds: 6));
        expect(pinged, 3);
        expect(online, everyElement({gone.host}));
        discovery.stopDiscovery();
      });
    });

    test('frames up all along are checked once', () {
      fakeAsync((async) {
        discovery.askReported = (_) async => {study, gone};
        final asked = <http.Request>[];
        http.runWithClient(
          () => discovery.startOnlineCheck([study, gone]),
          () => frames(asked),
        );
        async.elapse(const Duration(seconds: 4));
        expect(asked.where((r) => r.url.host == study.host).length, 1);
        discovery.stopDiscovery();
      });
    });

    test('a frame reported once the server is back shows at once', () {
      fakeAsync((async) {
        var tries = 0;
        discovery.askReported = (_) async =>
            tries++ == 0 ? throw Exception('away') : {gone};
        http.runWithClient(
          () => discovery.startOnlineCheck([study, gone]),
          () => frames([]),
        );
        async.elapse(const Duration(seconds: 4));
        expect(online.last, {study.host});
        async.elapse(const Duration(seconds: 2));
        expect(online.last, {study.host, gone.host});
        discovery.stopDiscovery();
      });
    });

    test('a server out of reach says nothing about the frames', () {
      fakeAsync((async) {
        var fails = false;
        discovery.askReported = (_) async =>
            fails ? throw http.ClientException('no') : {gone};
        http.runWithClient(
          () => discovery.startOnlineCheck([study, gone]),
          () => frames([]),
        );
        async.elapse(const Duration(seconds: 4));
        online.clear();
        for (fails = true; ; fails = false) {
          async.elapse(const Duration(seconds: 5));
          if (!fails) break;
        }
        expect(online, everyElement({study.host}));
        discovery.stopDiscovery();
      });
    });

    test('a slow server is not asked again meanwhile', () {
      fakeAsync((async) {
        var asks = 0;
        discovery.askReported = (_) {
          asks++;
          return Completer<Set<Device>>().future;
        };
        http.runWithClient(
          () => discovery.startOnlineCheck([study]),
          () => frames([]),
        );
        async.elapse(const Duration(seconds: 14));
        expect(asks, 1);
        expect(online.last, {study.host});
        discovery.stopDiscovery();
      });
    });

    test('a server that is off holds up a check for five seconds', () {
      fakeAsync((async) {
        discovery.askServer = (_) => Completer<Set<Device>>().future;
        bool? up;
        http.runWithClient(
          () => discovery.isReachable(gone).then((v) => up = v),
          () => frames([]),
        );
        async.elapse(const Duration(seconds: 5));
        expect(up, isFalse);
      });
    });

    test('frames are pinged again every 15 seconds until stopped', () {
      fakeAsync((async) {
        final seen = <http.Request>[];
        http.runWithClient(() {
          discovery.startOnlineCheck([study]);
        }, () => frames(seen));
        async.flushMicrotasks();
        expect(pings(seen), hasLength(1));
        async.elapse(const Duration(seconds: 45));
        expect(pings(seen), hasLength(4));
        http.runWithClient(
          () => discovery.updateSavedDevices([study, hall]),
          () => frames(seen),
        );
        async.flushMicrotasks();
        expect(pings(seen), hasLength(6));
        async.elapse(const Duration(seconds: 15));
        expect(pings(seen), hasLength(8));
        // Each sweep also looks for a frame on its own hotspot
        expect(seen.length - pings(seen).length, 6);
        discovery.stopDiscovery();
        async.elapse(const Duration(minutes: 1));
        expect(pings(seen), hasLength(8));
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

  group('a frame on its own hotspot (esp32-photoframe #90)', () {
    Future<void> probe(http.Response Function(http.Request) answer) =>
        http.runWithClient(
          discovery.probeHotspot,
          () => MockClient((r) async => answer(r)),
        );

    test('is listed by its name when it answers as a frame', () async {
      await probe((r) {
        expect(r.url.toString(), 'http://192.168.4.1/api/system-info');
        return http.Response(
          jsonEncode({'device_name': 'Booth', 'device_id': 'aabbcc'}),
          200,
        );
      });
      await pumpEventQueue();
      expect(discovery.currentDevices.single.name, 'Booth');
      expect(discovery.currentDevices.single.host, kHotspotHost);
      expect(discovery.currentOnlineHosts, contains(kHotspotHost));
      // Over WiFi, kept for the frame found, let go when discovery stops
      expect(bindings, [true]);
      await discovery.stopDiscovery();
      expect(bindings, [true, false]);
    });

    test('is told apart from other hotspot frames by its id', () async {
      await probe(
        (_) => http.Response(
          jsonEncode({'device_name': 'Booth', 'device_id': '3c84271a2b3c'}),
          200,
        ),
      );
      final found = discovery.currentDevices.single;
      expect(found.hotspotSsid, 'PhotoFrame - A2B3C');
      expect(discovery.currentOnlineHosts, contains(found.onlineKey));
    });

    test('a saved one is online while the phone sees its hotspot', () async {
      const booth = Device(
        name: 'Booth',
        host: kHotspotHost,
        hotspotSsid: 'PhotoFrame - AAAAA',
      );
      const hall = Device(
        name: 'Hall',
        host: kHotspotHost,
        hotspotSsid: 'PhotoFrame - BBBBB',
      );
      hotspots.visible = {'HomeNet', 'PhotoFrame - AAAAA'};
      final seen = <http.Request>[];
      await http.runWithClient(
        () async {
          discovery.startOnlineCheck([booth, hall]);
          await pumpEventQueue();
        },
        () => MockClient((r) async {
          seen.add(r);
          throw const SocketException('not on its hotspot');
        }),
      );
      // Not pinged: unreachable unless the phone is on its hotspot
      expect(pings(seen), isEmpty);
      expect(online.last, {booth.onlineKey});
    });

    test('with a password, still listed, by a generic name', () async {
      await probe(
        (_) => http.Response('{"error":"authentication required"}', 401),
      );
      expect(discovery.currentDevices.single.name, 'PhotoFrame');
    });

    test('anything else at that address is not taken for a frame', () async {
      await probe((_) => http.Response('<html>router</html>', 200));
      await probe((_) => http.Response('{"model":"router"}', 200));
      await probe((_) => http.Response('denied', 401));
      expect(discovery.currentDevices, isEmpty);
    });

    test('a frame that left its hotspot drops off the list', () async {
      await probe((_) => http.Response(jsonEncode({'device_id': 'a'}), 200));
      expect(discovery.currentDevices, hasLength(1));
      await probe((_) => throw const SocketException('gone'));
      await pumpEventQueue();
      expect(discovery.currentDevices, isEmpty);
      expect(found.last, isEmpty);
    });

    test(
      'a frame replaced by something else is dropped, the WiFi let go',
      () async {
        await probe((_) => http.Response(jsonEncode({'device_id': 'a'}), 200));
        await probe((_) => http.Response('{"model":"router"}', 200));
        await pumpEventQueue();
        expect(discovery.currentDevices, isEmpty);
        expect(bindings.last, isFalse);
      },
    );

    test('one joined by hand is known to be awake', () async {
      // iOS lists no hotspots in range
      hotspots.visible = null;
      Future<bool?> ask(String ssid) => http.runWithClient(
        () => discovery.isReachable(
          Device(name: 'Booth', host: kHotspotHost, hotspotSsid: ssid),
        ),
        () => MockClient(
          (_) async => http.Response(
            jsonEncode({'device_name': 'Booth', 'device_id': '3c84271a2b3c'}),
            200,
          ),
        ),
      );
      expect(await ask('PhotoFrame - A2B3C'), isTrue);
      expect(await ask('PhotoFrame - BBBBB'), isNull);
    });

    test('nothing there leaves the list alone', () async {
      await probe((_) => throw const SocketException('unreachable'));
      expect(discovery.currentDevices, isEmpty);
      expect(bindings, [true, false]); // WiFi let go again
    });
  });

  test('a hotspot just joined is waited for until the app is bound to it', () {
    fakeAsync((async) {
      var checks = 0;
      final binding = WifiBinding((_) async {}, () async => ++checks >= 3);
      bool? bound;
      binding.waitUntilBound().then((b) => bound = b);
      async.elapse(const Duration(seconds: 2));
      expect(bound, isTrue);
      expect(checks, 3);

      final never = WifiBinding((_) async {}, () async => false);
      bound = null;
      never.waitUntilBound(timeout: const Duration(seconds: 3)).then((b) {
        bound = b;
      });
      async.elapse(const Duration(seconds: 4));
      expect(bound, isFalse);
    });
  });

  test('the WiFi binding stays while anyone holds it', () async {
    final calls = <bool>[];
    final binding = WifiBinding((wifiOnly) async => calls.add(wifiOnly));
    final frame = Object(), probe = Object();
    await binding.hold(frame);
    await binding.hold(frame);
    // A new holder binds again, to a network joined since (setup's hotspot)
    await binding.hold(probe);
    await binding.release(probe); // the device list closing
    expect(calls, [true, true]);
    expect(binding.isHeldBy(frame), isTrue);
    await binding.release(frame);
    await binding.release(frame);
    expect(calls, [true, true, false]);
  });

  test(
    'an internet request goes out unbound, and the binding comes back',
    () async {
      final calls = <bool>[];
      final binding = WifiBinding((wifiOnly) async => calls.add(wifiOnly));
      final frame = Object();
      expect(await binding.overInternet(() async => 1), 1);
      expect(calls, isEmpty); // nobody held it
      await binding.hold(frame);
      final gate = Completer<void>();
      final first = binding.overInternet(() => gate.future);
      final second = binding.overInternet(() async {});
      await binding.hold(Object()); // waits for the requests
      expect(calls, [true, false]);
      gate.complete();
      await Future.wait([first, second]);
      expect(calls, [true, false, true]);
      await expectLater(
        binding.overInternet(() async => throw StateError('offline')),
        throwsStateError,
      );
      expect(calls, [true, false, true, false, true]);
    },
  );

  test('a ping that answers after discovery stopped is dropped', () async {
    final answer = Completer<http.Response>();
    await http.runWithClient(
      () async => discovery.startOnlineCheck([
        const Device(name: 'Study', host: 'study.local'),
      ]),
      () => MockClient((r) => answer.future),
    );
    await discovery.stopDiscovery();
    answer.complete(http.Response('{}', 200));
    await pumpEventQueue();
    expect(online, isEmpty);
  });

  test('only a picture is taken for what a frame shows', () async {
    const device = Device(name: 'A', host: 'a.local');
    Future<List<int>?> answer(String type, {int status = 200}) =>
        http.runWithClient(
          () => discovery.picture(device),
          () => MockClient(
            (_) async =>
                http.Response('body', status, headers: {'content-type': type}),
          ),
        );
    expect(await answer('image/jpeg'), 'body'.codeUnits);
    // Another device now has the address
    expect(await answer('text/html'), isNull);
    expect(await answer('image/jpeg', status: 404), isNull);
  });

  test('only a frame tells its battery, and without a password', () async {
    final asked = <Uri>[];
    Future<BatteryInfo?> answer(String body, {String password = ''}) =>
        http.runWithClient(
          () => discovery.battery(
            Device(name: 'A', host: 'a.local', password: password),
          ),
          () => MockClient((r) async {
            asked.add(r.url);
            return http.Response(body, 200);
          }),
        );
    const told = '{"battery_level": 70, "battery_connected": true}';
    expect((await answer(told))?.level, 70);
    expect(asked.single.path, '/api/battery');
    // Another device now has the address
    expect(await answer('<html>'), isNull);
    expect(await answer('{"battery_level": null}'), isNull);
    expect(await answer(told, password: 'pw'), isNull);
    expect(asked, hasLength(3));
  });

  test('only a frame tells its version, and without a password', () async {
    final asked = <Uri>[];
    Future<String?> answer(
      String body, {
      String password = '',
      String id = '',
    }) => http.runWithClient(
      () => discovery.firmware(
        Device(name: 'A', host: 'a.local', id: id, password: password),
      ),
      () => MockClient((r) async {
        asked.add(r.url);
        return http.Response(body, 200);
      }),
    );
    const told = '{"version": "v2.28.0", "board_name": "xiao_ee02"}';
    expect(await answer(told), 'v2.28.0');
    expect(asked.single.path, '/api/system-info');
    // Another device now has the address
    expect(await answer('<html>'), isNull);
    expect(await answer('{"version": "1.0"}'), isNull);
    expect(await answer('{"version": 3, "board_name": "x"}'), isNull);
    expect(await answer(told, password: 'pw'), isNull);
    expect(asked, hasLength(4));
    // Or another frame does
    const named =
        '{"version": "v2.28.0", "board_name": "xiao_ee02", '
        '"device_id": "aabbcc"}';
    expect(await answer(named, id: 'aabbcc'), 'v2.28.0');
    expect(await answer(named, id: 'ddeeff'), isNull);
    expect(await answer(told, id: 'ddeeff'), 'v2.28.0');
  });
}
