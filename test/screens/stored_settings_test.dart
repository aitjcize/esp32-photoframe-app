import 'dart:async';
import 'dart:typed_data';

import 'package:esp32_photoframe_app/main.dart';
import 'package:esp32_photoframe_app/models/device.dart';
import 'package:esp32_photoframe_app/providers/device_provider.dart';
import 'package:esp32_photoframe_app/providers/server_provider.dart';
import 'package:esp32_photoframe_app/screens/bluetooth_wake_dialog.dart';
import 'package:esp32_photoframe_app/screens/devices_screen.dart';
import 'package:esp32_photoframe_app/screens/gallery_screen.dart';
import 'package:esp32_photoframe_app/screens/server_gallery.dart';
import 'package:esp32_photoframe_app/screens/settings_screen.dart';
import 'package:esp32_photoframe_app/services/frame_pictures.dart';
import 'package:esp32_photoframe_app/services/saved_devices.dart';
import 'package:esp32_photoframe_app/widgets/frame_tile.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:provider/provider.dart';
import 'package:universal_ble/universal_ble.dart';

import '../support/fake_ble.dart';
import '../support/fake_discovery.dart';
import '../support/fake_frame.dart';
import '../support/fake_server.dart';
import '../support/harness.dart';

/// Opening a frame that doesn't answer, whose settings the server keeps.
void main() {
  const url = 'http://nas.local:9607/image';
  late FakeFrame frame;
  late FakeServer server;
  late DeviceProvider provider;
  late ServerProvider signedIn;

  setUp(() {
    resetStorage();
    frame = FakeFrame()..unreachable = true;
    server = FakeServer()
      ..frames = [
        {
          'id': 4,
          'name': 'Study',
          'host': 'frame',
          'frame_id': 'aa:bb:cc',
          'board_name': 'seeedstudio_reterminal_e1002',
        },
      ]
      ..frameUrls = [url]
      ..frameConfig = {
        'device_name': 'Study',
        'display_orientation': 'landscape',
        'timezone': 'UTC0',
        'wifi_ssid': 'HomeNet',
        'ntp_server': 'pool.ntp.org',
        'ip_mode': 'dhcp',
        'http_auth_enabled': false,
        'ha_url': '',
        'auto_rotate': true,
        'deep_sleep_enabled': true,
        'low_battery_threshold': 15,
        'rotate_schedules': [
          {
            'id': '00000001',
            'cron': ['0 8 *'],
            'source': 'url',
            'url': url,
            'access_token': 'token',
          },
        ],
      };
  });

  Future<void> run(
    WidgetTester tester, {
    bool connect = true,
    Device device = frameDevice,
    FakeDiscovery Function() discovery = FakeDiscovery.new,
  }) async {
    await SavedDevices.save([device]);
    await pumpScreen(tester, providerFor(frame), const SizedBox());
    await tester.pumpWidget(const SizedBox());
    tester.view.physicalSize = const Size(420, 2600);
    provider = providerFor(frame);
    signedIn = ServerProvider(client: server.client, now: () => server.now);
    if (connect) await signedIn.connect('nas.local', 'admin', 'pw');
    await tester.pumpWidget(
      MultiProvider(
        providers: [
          ChangeNotifierProvider<DeviceProvider>(create: (_) => provider),
          ChangeNotifierProvider<ServerProvider>(create: (_) => signedIn),
        ],
        child: MaterialApp.router(
          routerConfig: buildRouter(createDiscovery: discovery),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  /// Spinners never settle.
  Future<void> wait(WidgetTester tester, [int seconds = 1]) async {
    for (var i = 0; i < seconds * 5; i++) {
      await tester.pump(const Duration(milliseconds: 200));
    }
  }

  Future<void> open(WidgetTester tester) async {
    await tester.tap(find.text('Study'));
    await wait(tester, 3);
  }

  Future<void> openSettings(WidgetTester tester) async {
    await open(tester);
    await tester.tap(find.text('Settings'));
    await wait(tester);
  }

  Future<void> toggle(WidgetTester tester, String name) async {
    await openSettingsPage(tester, settingsPageOf(name));
    await tester.tap(find.widgetWithText(SwitchListTile, name));
    await wait(tester);
  }

  List<Map> saved() => [
    for (var i = 0; i < server.calls.length; i++)
      if (server.calls[i] == 'PUT /api/devices/4/config')
        (server.bodies[i] as Map)['config'] as Map,
  ];

  testWidgets('comes with the battery level the server was told', (
    tester,
  ) async {
    server.frames.single.addAll({
      'battery_level': 35,
      'battery_reported_at': DateTime.now()
          .subtract(const Duration(hours: 2))
          .toUtc()
          .toIso8601String(),
    });
    await run(tester);
    await open(tester);
    expect(find.byType(FrameTile), findsNothing);
    expect(find.text('35%'), findsOne);
  });

  testWidgets('comes without the level of a battery taken out since', (
    tester,
  ) async {
    server.frames.single.addAll({
      'battery_level': 35,
      'battery_reported_at': DateTime.now()
          .subtract(const Duration(hours: 2))
          .toUtc()
          .toIso8601String(),
    });
    // It said so, then fell asleep
    await run(
      tester,
      discovery: () =>
          FakeDiscovery(online: {'frame'})
            ..batteries['frame'] = const BatteryInfo(
              voltage: 0,
              level: 0,
              charging: false,
              usbConnected: true,
              batteryConnected: false,
            ),
    );
    await open(tester);
    expect(find.byType(FrameTile), findsNothing);
    expect(find.textContaining('%'), findsNothing);
  });

  testWidgets('has them to change, and shows what only the frame can', (
    tester,
  ) async {
    await run(tester);
    await openSettings(tester);
    expect(find.byType(SettingsScreen), findsOneWidget);
    expect(find.textContaining('asleep or offline'), findsOneWidget);
    bool enabled(String title) => tester
        .widget<ListTile>(
          find.ancestor(of: find.text(title), matching: find.byType(ListTile)),
        )
        .enabled;
    expect(enabled('Storage'), isFalse);
    for (final (page, here, asleep, gone) in [
      (
        'Auto rotate',
        ['Rotation schedule', 'Time zone'],
        <String>[],
        ['Sleep schedule'],
      ),
      ('Picture', ['Orientation', 'Upside down'], <String>[], <String>[]),
      (
        'Network',
        ['Home Assistant URL'],
        [
          'WiFi network',
          'IP address',
          'DNS server',
          'NTP server',
          'Password protection',
          'Tailscale',
        ],
        <String>[],
      ),
      (
        'Power',
        ['Deep sleep'],
        <String>[],
        ['Put the frame to sleep', 'Bluetooth wake', 'Bluetooth module'],
      ),
      ('AI generation', ['OpenAI API key'], <String>[], <String>[]),
      (
        'Firmware',
        <String>[],
        ['Release channel', 'Look for updates'],
        ['Check'],
      ),
      (
        'About this frame',
        ['Frame name'],
        [
          'Troubleshooting',
          'Export settings',
          'Import settings',
          'Factory reset',
        ],
        <String>[],
      ),
    ]) {
      await openSettingsPage(tester, page);
      expect(find.textContaining('asleep or offline'), findsOneWidget);
      for (final title in here) {
        expect(enabled(title), isTrue, reason: title);
      }
      for (final title in asleep) {
        expect(enabled(title), isFalse, reason: title);
      }
      expect(
        find.textContaining('Those with a moon'),
        asleep.isEmpty && page != 'Power' ? findsNothing : findsOneWidget,
      );
      for (final title in gone) {
        expect(find.text(title), findsNothing, reason: title);
      }
    }

    await toggle(tester, 'Deep sleep');
    final sent = saved().single;
    // The server replaces its copy with what it gets
    expect(sent['deep_sleep_enabled'], false);
    expect(sent['low_battery_threshold'], 15);
    expect(sent['rotate_schedules'], hasLength(1));
    expect(
      sent.keys,
      isNot(
        anyElement(
          isIn(['wifi_ssid', 'ntp_server', 'ip_mode', 'http_auth_enabled']),
        ),
      ),
    );
    expect(
      find.text(
        'Saved on your server. The frame gets it when it next fetches a '
        'picture.',
      ),
      findsOneWidget,
    );

    await tester.pageBack();
    await tester.pumpAndSettle();
    await tester.pageBack();
    await tester.pumpAndSettle();
    expect(find.byType(DevicesScreen), findsOneWidget);
    expect(provider.stored, isNull);
    expect(provider.device, isNull);
  });

  testWidgets('switches the release channel on the server', (tester) async {
    server.channel = {
      'channel': 'stable',
      'pending': '',
      'device_id': 'aa:bb:cc',
      'state': 'offline',
    };
    await run(tester);
    await openSettings(tester);
    await openSettingsPage(tester, 'Firmware');
    await wait(tester);
    Future<void> pick(String channel) async {
      await tester.tap(find.text('Release channel'));
      await tester.pumpAndSettle();
      await tester.tap(
        find.descendant(
          of: find.byType(SimpleDialog),
          matching: find.text(channel),
        ),
      );
      await wait(tester);
    }

    List<Object?> sent(String method) => [
      for (var i = 0; i < server.calls.length; i++)
        if (server.calls[i].startsWith('$method /api/devices/4/ota/channel'))
          server.bodies[i],
    ];

    expect(find.text('Stable'), findsOneWidget);
    await pick('Stable');
    expect(sent('PUT'), isEmpty);
    await pick('Dev');
    expect(sent('PUT'), [
      {'host': 'frame', 'device_id': 'aa:bb:cc', 'channel': 'dev'},
    ]);
    expect(
      find.text(
        'Stable. Changes to Dev when the frame next fetches a picture.',
      ),
      findsOneWidget,
    );
    // Back to what it has drops the change
    await pick('Stable');
    expect(sent('DELETE'), [
      {'host': 'frame', 'device_id': 'aa:bb:cc', 'channel': 'dev'},
    ]);
    expect(find.text('Stable'), findsOneWidget);
    expect(saved(), isEmpty);
  });

  testWidgets('drops a channel change the frame will not fetch', (
    tester,
  ) async {
    server
      ..frameConfig!['auto_rotate'] = false
      ..channel = {
        'channel': 'stable',
        'pending': 'dev',
        'device_id': 'aa:bb:cc',
        'state': 'offline',
      };
    await run(tester);
    await openSettings(tester);
    await openSettingsPage(tester, 'Firmware');
    await wait(tester);
    await tester.tap(find.textContaining('Tap to cancel'));
    await wait(tester);
    expect(server.channel!['pending'], isEmpty);
    expect(find.text('Stable'), findsOneWidget);
    // Nor can it be given another
    await tester.tap(find.text('Release channel'));
    await wait(tester);
    expect(find.byType(SimpleDialog), findsNothing);
  });

  testWidgets('a board the server does not know cannot be turned', (
    tester,
  ) async {
    server.frames.single.remove('board_name');
    server.frameConfig!['display_rotation_deg'] = 180;
    await run(tester);
    await openSettings(tester);
    await openSettingsPage(tester, 'Picture');
    final upsideDown = tester.widget<SwitchListTile>(
      find.widgetWithText(SwitchListTile, 'Upside down'),
    );
    expect(upsideDown.value, isFalse);
    expect(upsideDown.onChanged, isNull);
  });

  testWidgets('opens the frame itself again once it answers', (tester) async {
    await run(tester);
    await open(tester);
    await tester.tap(find.byType(BackButton));
    await tester.pumpAndSettle();
    frame.unreachable = false;
    await open(tester);
    expect(find.byType(GalleryScreen), findsOneWidget);
    expect(provider.stored, isNull);
    expect(provider.config?.wifiSsid, 'HomeNet');
  });

  testWidgets('says when the frame has a change already', (tester) async {
    server.pushResult = 'synced';
    await run(tester);
    await openSettings(tester);
    await toggle(tester, 'Auto rotate');
    expect(find.text('Saved on the frame.'), findsOneWidget);
  });

  testWidgets('sends changes made meanwhile together, after the first', (
    tester,
  ) async {
    await run(tester);
    await openSettings(tester);
    final gate = Completer<void>();
    server.pushGate = gate.future;
    await toggle(tester, 'Deep sleep');
    await toggle(tester, 'Auto rotate');
    await toggle(tester, 'Deep sleep');
    expect(find.text('Saving…'), findsOneWidget);
    expect(provider.config?.deepSleepEnabled, true);
    expect(saved(), hasLength(1));
    gate.complete();
    await wait(tester);
    expect(saved(), hasLength(2));
    expect(saved().last['deep_sleep_enabled'], true);
    expect(saved().last['auto_rotate'], false);
    expect(find.textContaining('Saved on your server'), findsOneWidget);
  });

  testWidgets('keeps what else changed on the server meanwhile', (
    tester,
  ) async {
    await run(tester);
    await openSettings(tester);
    server.frameConfig!['timezone'] = 'JST-9';
    await toggle(tester, 'Deep sleep');
    expect(saved().single['timezone'], 'JST-9');
    expect(provider.config?.timezone, 'JST-9');
  });

  testWidgets('a change that fails is undone, and offered again', (
    tester,
  ) async {
    server.failing.add('PUT /api/devices/4/config');
    await run(tester);
    await openSettings(tester);
    await toggle(tester, 'Deep sleep');
    expect(provider.config?.deepSleepEnabled, true);
    expect(find.text('Not saved: it broke'), findsOneWidget);
    server.failing.clear();
    await tester.tap(find.text('Try again'));
    await wait(tester);
    expect(provider.config?.deepSleepEnabled, false);
    expect(server.frameConfig!['deep_sleep_enabled'], false);
  });

  testWidgets('warns of a frame that gets nothing from the server', (
    tester,
  ) async {
    server.frameUrls = [];
    await run(tester);
    await openSettings(tester);
    expect(find.textContaining('fetches no pictures from'), findsOneWidget);
  });

  testWidgets('saves another source for a schedule without the frame', (
    tester,
  ) async {
    server
      ..connections = [
        {'id': 3, 'source': 'immich', 'name': 'Home'},
      ]
      ..frames.single['schedule_bindings'] = [
        {'schedule_id': '00000001', 'source': 'gallery'},
      ];
    await run(tester);
    // The schedule editor needs the room in the test font
    tester.platformDispatcher.textScaleFactorTestValue = 0.6;
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    await openSettings(tester);
    await openSettingsPage(tester, 'Auto rotate');
    await tester.tap(find.text('Rotation schedule'));
    await wait(tester);
    await tester.tap(find.text('Schedule 1'));
    await wait(tester);
    await tester.tap(find.text('Gallery').last);
    await wait(tester);
    await tester.tap(find.text('Immich · Home').last);
    await wait(tester);
    await tester.tap(find.text('Save'));
    await wait(tester, 2);
    expect(saved(), hasLength(1));
    expect(server.calls, isNot(contains('POST /api/devices/4/refresh')));
    final binding = server.calls.indexOf(
      'PUT /api/devices/4/schedules/00000001',
    );
    expect(
      binding,
      greaterThan(server.calls.indexOf('PUT /api/devices/4/config')),
    );
    expect((server.bodies[binding] as Map)['source'], 'immich');
  });

  testWidgets('a schedule of old firmware is stored as that knows it', (
    tester,
  ) async {
    server.frameConfig!
      ..remove('rotate_schedules')
      ..['rotate_interval'] = 3600;
    await run(tester);
    tester.platformDispatcher.textScaleFactorTestValue = 0.6;
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    await openSettings(tester);
    await openSettingsPage(tester, 'Auto rotate');
    expect(find.text('Sleep schedule'), findsWidgets);
    await tester.tap(find.text('Rotation schedule'));
    await wait(tester);
    await tester.tap(
      find.widgetWithText(DropdownButtonFormField<int>, 'Every'),
    );
    await wait(tester);
    await tester.tap(find.text('2').last);
    await wait(tester);
    await tester.tap(find.text('Save'));
    await wait(tester, 2);
    expect(saved().single['rotate_interval'], 7200);
    expect(saved().single, isNot(contains('rotate_cron')));
    expect(provider.config?.supportsCron, isFalse);
  });

  testWidgets('a frame the server knows only by name has its photos too', (
    tester,
  ) async {
    server.frames.single
      ..remove('frame_id')
      ..['host'] = ''
      ..['schedule_bindings'] = [
        {'schedule_id': '00000001', 'source': 'gallery'},
      ];
    await run(tester);
    tester.platformDispatcher.textScaleFactorTestValue = 0.6;
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    await openSettings(tester);
    expect(provider.stored, isNotNull);
    await openSettingsPage(tester, 'Auto rotate');
    await tester.tap(find.text('Rotation schedule'));
    await wait(tester);
    await tester.tap(find.text('Schedule 1'));
    await wait(tester);
    expect(find.text('Gallery'), findsWidgets);
    expect(find.textContaining('add this frame to it'), findsNothing);
  });

  testWidgets('a change that fails once they are closed is only said', (
    tester,
  ) async {
    await run(tester);
    await openSettings(tester);
    final gate = Completer<void>();
    server.pushGate = gate.future;
    await toggle(tester, 'Deep sleep');
    await tester.pageBack();
    await wait(tester);
    await tester.pageBack();
    await wait(tester);
    gate.completeError(http.ClientException('gone'));
    await wait(tester);
    expect(find.textContaining('did not confirm the change'), findsOneWidget);
    expect(find.text('Try again'), findsNothing);
  });

  testWidgets('schedules offered again go the way the frame is open', (
    tester,
  ) async {
    server
      ..connections = [
        {'id': 3, 'source': 'immich', 'name': 'Home'},
      ]
      ..frames.single['schedule_bindings'] = [
        {'schedule_id': '00000001', 'source': 'gallery'},
      ]
      ..failing.add('PUT /api/devices/4/config');
    await run(tester);
    tester.platformDispatcher.textScaleFactorTestValue = 0.6;
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    await openSettings(tester);
    await openSettingsPage(tester, 'Auto rotate');
    await tester.tap(find.text('Rotation schedule'));
    await wait(tester);
    await tester.tap(find.text('Schedule 1'));
    await wait(tester);
    await tester.tap(find.text('Gallery').last);
    await wait(tester);
    await tester.tap(find.text('Immich · Home').last);
    await wait(tester);
    await tester.tap(find.text('Save'));
    await wait(tester, 2);
    final again = tester
        .widget<SnackBarAction>(
          find.widgetWithText(SnackBarAction, 'Try again'),
        )
        .onPressed;
    // Meanwhile the frame woke up, and was opened itself
    await tester.pageBack();
    await wait(tester);
    await tester.pageBack();
    await wait(tester);
    frame.unreachable = false;
    await open(tester);
    expect(provider.stored, isNull);
    server.calls.clear();
    again();
    await wait(tester, 2);
    expect(frame.patches.last, contains('rotate_schedules'));
    // The server learns of them from the frame before it is told the photos
    final read = server.calls.indexOf('POST /api/devices/4/refresh');
    expect(read, isNonNegative);
    expect(
      server.calls.indexOf('PUT /api/devices/4/schedules/00000001'),
      greaterThan(read),
    );
  });

  testWidgets('switches Bluetooth wake, and leaves the module to the frame', (
    tester,
  ) async {
    server.frameConfig!.addAll({'bt_wake_enabled': true, 'bt_wake_gpio': 6});
    await run(tester);
    await openSettings(tester);
    await toggle(tester, 'Bluetooth wake');
    expect(saved().single['bt_wake_enabled'], false);
    expect(saved().single, isNot(contains('bt_wake_gpio')));
    final module = find.widgetWithText(ListTile, 'Bluetooth module');
    expect(tester.widget<ListTile>(module).enabled, isFalse);
  });

  testWidgets('says what the server does not know of the frame', (
    tester,
  ) async {
    // As after a save on its web page, which sends only what it has
    server.frameConfig!.removeWhere(
      (key, _) => [
        'wifi_ssid',
        'ntp_server',
        'ip_mode',
        'http_auth_enabled',
      ].contains(key),
    );
    await run(tester);
    await openSettings(tester);
    await openSettingsPage(tester, 'Network');
    // WiFi, address, DNS, time server and password
    expect(find.text('Shown while the frame is awake'), findsNWidgets(5));
    expect(find.text('Not set'), findsOneWidget); // Home Assistant's
  });

  testWidgets('shows which certificates the frame trusts', (tester) async {
    const secure = 'https://nas.local/image';
    server
      ..frameUrls = [secure]
      ..frameConfig!['ca_cert_servers'] = ['https://nas.local'];
    (server.frameConfig!['rotate_schedules'] as List).single['url'] = secure;
    await run(tester);
    await openSettings(tester);
    await openSettingsPage(tester, 'Auto rotate');
    final row = find.widgetWithText(ListTile, 'nas.local');
    expect(tester.widget<ListTile>(row).enabled, isFalse);
    expect(find.textContaining('Those with a moon'), findsOneWidget);
  });

  testWidgets('has no Tailscale for a frame on its own hotspot', (
    tester,
  ) async {
    server.frameConfig!['wifi_mode'] = 'hotspot';
    await run(tester);
    await openSettings(tester);
    await openSettingsPage(tester, 'Network');
    expect(find.text('WiFi: Hotspot'), findsOneWidget);
    expect(find.text('Tailscale'), findsNothing);
  });

  testWidgets('renames the frame on the server too', (tester) async {
    await run(tester);
    await openSettings(tester);
    await openSettingsPage(tester, 'About this frame');
    await tester.tap(find.text('Frame name'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField), 'Den');
    await tester.tap(find.text('Save'));
    await wait(tester);
    expect(saved().single['device_name'], 'Den');
    final put = server.calls.indexOf('PUT /api/devices/4');
    expect((server.bodies[put] as Map)['name'], 'Den');
  });

  group('its usual screen', () {
    setUp(() {
      server
        ..connections = [
          {'id': 3, 'source': 'immich', 'name': 'Home'},
        ]
        ..albums = [
          {
            'id': 2,
            'name': 'Family',
            'source': 'immich',
            'connection_id': 3,
            'sync_enabled': true,
            'asset_count': 1,
          },
        ]
        ..photos = [
          {'id': 11, 'source': 'gallery'},
          {'id': 12, 'source': 'immich', 'album': 2, 'connection_id': 3},
        ]
        ..frames.single['source'] = 'gallery';
    });

    testWidgets('has the photos of the server, and says why not its own', (
      tester,
    ) async {
      await FramePictures.save(frameDevice, tinyPng, at: DateTime(2026));
      await run(tester);
      await open(tester);
      expect(find.widgetWithText(AppBar, 'Study'), findsOneWidget);
      expect(find.byType(ServerGallery), findsOneWidget);
      expect(find.byKey(const ValueKey(11)), findsOneWidget);
      expect(find.text('Asleep or offline'), findsOneWidget);
      expect(find.text('Next picture'), findsNothing);
      expect(provider.picture, tinyPng);

      await tester.tap(find.text('On frame'));
      await wait(tester);
      expect(find.text('This frame is offline'), findsOneWidget);
      expect(find.text('Add photo'), findsNothing);
      expect(find.text('New album'), findsNothing);
      expect(tester.takeException(), isNull);
    });

    testWidgets('gives it another source', (tester) async {
      // The server knows it by its number alone
      server.frames.single
        ..remove('frame_id')
        ..['host'] = '';
      await run(tester);
      await open(tester);
      expect(find.text('Shown by this frame'), findsOneWidget);
      await tester.tap(find.widgetWithIcon(InkWell, Icons.expand_more));
      await wait(tester);
      await tester.tap(find.text('Immich · Home'));
      await wait(tester);
      await tester.tap(find.text('Use for frame'));
      await wait(tester);
      final binding = server.calls.indexOf(
        'PUT /api/devices/4/schedules/00000001',
      );
      expect((server.bodies[binding] as Map)['source'], 'immich');
      // Which would need the frame awake
      expect(server.calls, isNot(contains('POST /api/devices/4/refresh')));
    });

    testWidgets('has the server show a photo, and shows it too', (
      tester,
    ) async {
      final sent = Uint8List.fromList([...tinyPng, 1]);
      server.pictures = {4: sent};
      await run(tester);
      await open(tester);
      await tester.tap(find.byKey(const ValueKey(11)));
      await wait(tester, 2);
      await tester.tap(find.text('Show on frame'));
      await wait(tester, 2);
      expect(server.calls, contains('POST /api/devices/4/push'));
      expect(find.text('Study shows the new picture'), findsOneWidget);
      expect(provider.picture, sent);
    });

    testWidgets('says when the frame could not be reached for a photo', (
      tester,
    ) async {
      server.failing.add('POST /api/devices/4/push');
      await run(tester);
      await open(tester);
      await tester.tap(find.byKey(const ValueKey(11)));
      await wait(tester, 2);
      await tester.tap(find.text('Show on frame'));
      await wait(tester, 2);
      expect(find.text('Failed: it broke'), findsOneWidget);
    });
  });

  testWidgets('without a server the frame is just offline', (tester) async {
    await run(tester, connect: false);
    await open(tester);
    expect(
      find.textContaining('asleep or not on your network'),
      findsOneWidget,
    );
    expect(find.byType(SettingsScreen), findsNothing);
  });

  testWidgets('nor with one that has not read its settings', (tester) async {
    server.frameConfig = null;
    await run(tester);
    await open(tester);
    expect(
      find.textContaining('asleep or not on your network'),
      findsOneWidget,
    );
  });

  testWidgets('says so when the server is out of reach', (tester) async {
    await run(tester);
    server.up = false;
    await open(tester);
    expect(
      find.textContaining("Can't reach your PhotoFrame server at"),
      findsNWidgets(2), // the dialog's, and the notice below it
    );
    expect(find.textContaining('asleep or not on your'), findsOneWidget);
  });

  testWidgets('a frame with a radio need not be woken for them', (
    tester,
  ) async {
    final ble = FakeBle();
    UniversalBle.setInstance(ble);
    // Once, awake: the app learns of its radio
    frame
      ..unreachable = false
      ..systemInfo.addAll(fakeRadioInfo);
    server.frames.single['frame_id'] = fakeRadioInfo['device_id'];
    await run(tester);
    await open(tester);
    await tester.tap(find.byType(BackButton));
    await tester.pumpAndSettle();
    frame.unreachable = true;
    await open(tester);
    expect(find.byType(BluetoothWakeDialog), findsOneWidget);
    await wait(tester, 60);
    await tester.tap(find.text('Open without waking'));
    await wait(tester, 2);
    expect(find.byType(GalleryScreen), findsOneWidget);
    expect(provider.stored, isNotNull);

    // Nor does it claim there are none when the server can't be asked
    await tester.tap(find.byType(BackButton));
    await tester.pumpAndSettle();
    server.up = false;
    await open(tester);
    await wait(tester, 60);
    await tester.tap(find.text('Open without waking'));
    await wait(tester, 2);
    expect(find.textContaining('has no settings'), findsNothing);
    expect(
      find.descendant(
        of: find.byType(SnackBar),
        matching: find.textContaining("Can't reach your"),
      ),
      findsOneWidget,
    );
    server.up = true;
    await signedIn.frames();
    await open(tester);
    await wait(tester, 60);
    await tester.tap(find.text('Open without waking'));
    await wait(tester, 2);

    // Not when there is a picture to put on the frame
    await tester.tap(find.byType(BackButton));
    await tester.pumpAndSettle();
    unawaited(
      tester
          .state<DevicesScreenState>(find.byType(DevicesScreen))
          .open(frameDevice, picture: tinyPng),
    );
    await wait(tester, 60);
    expect(find.byType(BluetoothWakeDialog), findsOneWidget);
    expect(find.text('Open without waking'), findsNothing);
  });
}
