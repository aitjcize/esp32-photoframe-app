// The screenshots for the stores, the README and the website: the real app
// against made-up frames, photos and a made-up server. Run by
// scripts/screenshots.py, which takes each picture when asked to.
import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:esp32_photoframe_app/main.dart';
import 'package:esp32_photoframe_app/models/device.dart';
import 'package:esp32_photoframe_app/screens/preview_screen.dart';
import 'package:esp32_photoframe_app/services/saved_devices.dart';
import 'package:flutter/material.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:integration_test/integration_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../test/support/fake_discovery.dart';
import '../test/support/fake_frame.dart';
import '../test/support/fake_server.dart';

/// Where scripts/screenshots.py answers. Without it there is nothing to do.
const _studio = String.fromEnvironment('STUDIO');

const _serverHost = 'homeassistant.local';
const _serverUrl = 'http://$_serverHost:9607/image';

/// Leads the made-up names to the fakes' own sockets.
base class _MadeUpNames extends IOOverrides {
  final ports = <String, int>{};

  @override
  Future<ConnectionTask<Socket>> socketStartConnect(
    dynamic host,
    int port, {
    dynamic sourceAddress,
    int sourcePort = 0,
  }) => switch (ports[host]) {
    final to? => super.socketStartConnect(InternetAddress.loopbackIPv4, to),
    null => super.socketStartConnect(host, port),
  };
}

typedef _Frame = ({
  String host,
  String name,
  String board,
  int width,
  int height,
  String photo,
  bool awake,
  int battery,
});

const List<_Frame> _frames = [
  (
    host: 'living-room',
    name: 'Living room',
    board: 'XIAO EE02',
    width: 1200,
    height: 1600,
    photo: '82p',
    awake: true,
    battery: 85,
  ),
  (
    host: 'kitchen',
    name: 'Kitchen',
    board: 'reTerminal E1002',
    width: 800,
    height: 480,
    photo: '49',
    awake: true,
    battery: 62,
  ),
  (
    host: 'study',
    name: 'Study',
    board: 'PhotoPainter 7.3"',
    width: 800,
    height: 480,
    photo: 'taipei',
    awake: true,
    battery: 94,
  ),
  (
    host: 'bedroom',
    name: 'Bedroom',
    board: 'Bloomin8 13.3"',
    width: 1200,
    height: 1600,
    photo: '15p',
    awake: false,
    battery: 78,
  ),
];

/// The photos of each source, newest first; numbers are its connection's
const _photos = {
  (0, 'gallery'): ['taipei', '57', '84', '74'],
  (3, 'immich'): [
    '49', '28', '76', '102', '13', '29', '106', '85', '77', //
    '62', '16', '95', '110', '69', '112', '54', '10', '82',
  ],
  (4, 'google_photos'): ['77', '85', '16', '112'],
  (5, 'synology_photos'): ['106', '69', '110', '10'],
  (6, 'unsplash'): ['29', '62', '54'],
  (7, 'nextcloud_memories'): ['76', '95', '13'],
};

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized().framePolicy =
      LiveTestWidgetsFlutterBindingFramePolicy.fullyLive;

  testWidgets('screenshots', skip: _studio.isEmpty, (tester) async {
    WidgetsApp.debugAllowBannerOverride = false;
    addTearDown(() => WidgetsApp.debugAllowBannerOverride = true);
    final names = _MadeUpNames();
    IOOverrides.global = names;
    addTearDown(() => IOOverrides.global = null);

    final kept = <String, Uint8List>{};
    Future<Uint8List> photo(String name) async => kept[name] ??=
        (await http.get(Uri.parse('$_studio/photos/$name.jpg'))).bodyBytes;

    Future<void> serve(
      String host,
      Future<http.Response> Function(http.Request) handle,
    ) async {
      final server = await serveFake(handle);
      addTearDown(() => server.close(force: true));
      names.ports[host] = server.port;
    }

    final prefs = await SharedPreferences.getInstance();
    await prefs.clear();
    await const FlutterSecureStorage().deleteAll();

    // The frames
    final shown = <String, Uint8List>{};
    // A new one for each look around, as the app closes them
    FakeDiscovery discovery() => FakeDiscovery(
      online: {
        for (final f in _frames)
          if (f.awake) f.host,
      },
    )..pictures.addAll(shown);
    for (final f in _frames) {
      final frame = FakeFrame(
        deviceName: f.name,
        width: f.width,
        height: f.height,
        albums: {'Default': [], 'Trips': []},
        config: {
          'display_orientation': f.width < f.height ? 'portrait' : 'landscape',
          'timezone': 'UTC0',
          'rotate_schedules': [
            {
              'id': '00000001',
              'cron': ['0 7 *'],
              'source': 'url',
              'url': _serverUrl,
              'access_token': 'a-token',
              'manage_config': true,
            },
            {
              'id': '00000002',
              'cron': ['0 18 *'],
              'source': 'url',
              'url': _serverUrl,
              'access_token': 'a-token',
              'manage_config': true,
            },
          ],
        },
      );
      frame.systemInfo['board_name'] = f.board;
      frame.systemInfo['device_id'] = f.host;
      frame.systemInfo['version'] = 'v2.28.0';
      frame.battery!['battery_level'] = f.battery;
      frame.picture = await photo(f.photo);
      shown[f.host] = frame.picture!;
      await serve(f.host, frame.handle);
    }
    await SavedDevices.save([
      for (final f in _frames) Device(name: f.name, host: f.host, id: f.host),
    ]);

    // The server
    final files = <int, String>{};
    final photos = <Map<String, Object?>>[];
    for (final MapEntry(key: (connection, source), value: of)
        in _photos.entries) {
      for (final (i, name) in of.indexed) {
        final id = 100 * (connection + 1) + i;
        files[id] = name;
        photos.add({
          'id': id,
          'source': source,
          'connection_id': connection == 0 ? null : connection,
          'album': connection == 0 ? 1 : 10 * connection + i % 2,
          'photo_taken_at': DateTime.utc(2026, 12, 20 - i).toIso8601String(),
        });
      }
    }
    final now = DateTime.now().toUtc().toIso8601String();
    final server = FakeServer(host: _serverHost)
      ..now = DateTime.now().toUtc()
      ..photos = photos
      ..connections = [
        {'id': 3, 'source': 'immich', 'name': 'Home'},
        {'id': 4, 'source': 'google_photos', 'name': 'Family'},
        {'id': 5, 'source': 'synology_photos', 'name': 'NAS'},
        {'id': 6, 'source': 'unsplash', 'name': 'Landscapes'},
        {'id': 7, 'source': 'nextcloud_memories', 'name': 'Cloud'},
      ]
      ..albums = [
        {'id': 1, 'name': 'Trips', 'source': 'gallery', 'asset_count': 4},
        for (final (id, name) in [
          (30, 'Memories'),
          (31, 'Mountains'),
          (32, 'Summer in Greece'),
        ])
          {
            'id': id,
            'name': name,
            'source': 'immich',
            'connection_name': 'Home',
            'connection_id': 3,
            'sync_enabled': true,
            'asset_count': 9,
          },
      ]
      ..scheduleAlbums = {
        '00000001': [30],
        '00000002': [1],
      }
      ..frameUrls = [_serverUrl]
      ..makers = {'openai', 'google'}
      ..frames = [
        for (final (i, f) in _frames.indexed)
          {
            'id': i + 1,
            'name': f.name,
            'host': f.host,
            'frame_id': f.host,
            'width': f.width,
            'height': f.height,
            'orientation': f.width < f.height ? 'portrait' : 'landscape',
            'board_name': f.board,
            'display_type': 'spectra6',
            'battery_level': f.battery,
            'battery_reported_at': now,
            'firmware_version': 'v2.28.0',
            'seen_at': now,
            'bt_wake_ready': !f.awake,
            'picture_at': now,
            'photo_at': now,
            'source': 'immich',
            'image_connection_id': 3,
            'show_date': true,
            'show_weather': true,
            'weather_lat': 25.03,
            'weather_lon': 121.56,
            'schedule_bindings': [
              {
                'schedule_id': '00000001',
                'source': 'immich',
                'image_connection_id': 3,
                'rotation_order': 'random',
              },
              {
                'schedule_id': '00000002',
                'source': 'gallery',
                'rotation_order': 'newest_first',
              },
            ],
          },
      ];
    await serve(_serverHost, (request) async {
      final path = request.url.pathSegments;
      final sent = request.url.path.contains('/gallery/thumbnail/')
          ? files[int.parse(path.last)]
          : path.length == 4 &&
                path[1] == 'devices' &&
                {'photo', 'picture'}.contains(path[3])
          ? _frames[int.parse(path[2]) - 1].photo
          : null;
      if (sent == null) {
        return http.Response.fromStream(await server.client.send(request));
      }
      return http.Response.bytes(
        await photo(sent),
        200,
        headers: {'content-type': 'image/jpeg'},
      );
    });
    await prefs.setString('server_address', 'http://$_serverHost:9607');
    await prefs.setString('server_username', 'admin');
    await const FlutterSecureStorage().write(
      key: 'server_token',
      value: server.issue(),
    );

    Future<void> shoot(String name) async {
      await tester.pumpAndSettle();
      // Images decode, and ripples fade, on the real clock
      await Future<void>.delayed(const Duration(milliseconds: 1500));
      await tester.pumpAndSettle();
      final said = await http.get(Uri.parse('$_studio/shoot?name=$name'));
      expect(said.statusCode, 200, reason: said.body);
    }

    Future<void> until(Finder finder) async {
      for (var i = 0; i < 200 && finder.evaluate().isEmpty; i++) {
        await tester.pump(const Duration(milliseconds: 100));
      }
      expect(finder, findsWidgets);
      await tester.pumpAndSettle();
    }

    Future<void> tap(Finder finder, [Finder? then]) async {
      await tester.tap(finder);
      await tester.pumpAndSettle();
      if (then != null) await until(then);
    }

    Finder tab(String label) => find.descendant(
      of: find.byType(NavigationBar).hitTestable(),
      matching: find.text(label),
    );

    await tester.pumpWidget(
      PhotoFrameApp(router: buildRouter(createDiscovery: discovery)),
    );
    await until(find.text('Living room'));
    await shoot('frames');

    await tap(tab('Photos'), find.text('Immich'));
    await shoot('photos');

    // Not what comes of it: these photos aren't made with AI
    await tap(tab('Create'), find.text('Prompt'));
    await tester.enterText(
      find.byType(TextField).hitTestable().first,
      'A lighthouse at dusk, painted in oil',
    );
    FocusManager.instance.primaryFocus?.unfocus();
    await shoot('create');

    await tap(tab('Frames'));
    await tap(find.text('Study'), find.text('On frame'));
    await shoot('frame');

    // Asked for here: the app may still have its thumbnail from the last run
    final edited = await photo('76');
    unawaited(
      Navigator.of(tester.element(find.text('On frame'))).push<void>(
        MaterialPageRoute(
          builder: (_) =>
              PreviewScreen(imageBytes: edited, filename: 'bicycle.jpg'),
        ),
      ),
    );
    await until(find.text('Show now'));
    await shoot('edit');
  });
}
