import 'dart:async';

import 'package:esp32_photoframe_app/providers/server_provider.dart';
import 'package:esp32_photoframe_app/screens/settings_screen.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import '../support/fake_frame.dart';
import '../support/fake_server.dart';
import '../support/harness.dart';

const _serverUrl = 'http://nas.local:9607/image';

void main() {
  late FakeFrame frame;
  late FakeServer server;

  setUp(() {
    resetStorage();
    frame = FakeFrame();
    frame.config['rotate_schedules'] = [
      {
        'id': '00000001',
        'cron': ['0 8 *'],
        'source': 'storage',
        'order': 'random',
      },
      {
        'id': '00000002',
        'cron': ['0 20 *'],
        'source': 'url',
        'url': _serverUrl,
        'access_token': 'known-token',
        'manage_config': true,
      },
    ];
    server = FakeServer()
      ..frames = [
        {
          'id': 4,
          'name': 'Study',
          'host': 'frame',
          'source': 'gallery',
          'schedule_bindings': [
            {
              'schedule_id': '00000002',
              'source': 'immich',
              'image_connection_id': 3,
              'rotation_order': 'newest_first',
            },
          ],
        },
      ]
      ..connections = [
        {'id': 3, 'source': 'immich', 'name': 'Home'},
        {'id': 5, 'source': 'google_calendar', 'name': 'Work'},
      ]
      ..albums = [
        {'id': 1, 'name': 'Trips', 'source': 'gallery'},
        {
          'id': 2,
          'name': 'Family',
          'source': 'immich',
          'connection_id': 3,
          'sync_enabled': true,
        },
      ]
      ..scheduleAlbums = {
        '00000002': [2],
      }
      ..frameUrls = [_serverUrl];
  });

  Future<ServerProvider> open(WidgetTester tester, {bool settle = true}) async {
    tester.platformDispatcher.textScaleFactorTestValue = 0.6;
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    final provider = ServerProvider(
      client: server.client,
      now: () => server.now,
    );
    await provider.connect('nas.local', 'admin', 'pw');
    final frames = await connectedProvider(frame);
    await frames.refreshAll();
    await pumpScreen(
      tester,
      frames,
      const SettingsScreen(),
      server: provider,
      size: const Size(420, 4000),
    );
    await tester.pumpAndSettle();
    if (settle) {
      await scrollToAndTap(tester, find.text('Rotation schedule'));
    } else {
      await tester.tap(find.text('Rotation schedule'));
      await tester.pump();
      await tester.pump(const Duration(seconds: 1));
    }
    server.calls.clear();
    server.bodies.clear();
    return provider;
  }

  Future<void> tap(WidgetTester tester, Finder finder) async {
    await tester.tap(finder);
    await tester.pumpAndSettle();
  }

  Future<void> pick(WidgetTester tester, String label, String item) async {
    await tap(
      tester,
      find.byWidgetPredicate(
        (w) => w is DropdownButtonFormField && w.decoration.labelText == label,
      ),
    );
    await tap(tester, find.text(item).last);
  }

  List<Map<String, dynamic>> sent() =>
      (frame.patches.last['rotate_schedules'] as List)
          .cast<Map<String, dynamic>>();

  /// The writes, in order
  List<String> writes() =>
      server.calls.where((c) => !c.startsWith('GET')).toList();

  testWidgets('a schedule says which photos of the server it shows', (
    tester,
  ) async {
    await open(tester);
    expect(find.textContaining('Server: Immich · Home'), findsOneWidget);
    await tap(tester, find.text('Schedule 2'));
    // Its URL and token are the app's business
    expect(find.text('Image URL'), findsNothing);
    final album = tester.widget<FilterChip>(
      find.widgetWithText(FilterChip, 'Family'),
    );
    expect(album.selected, isTrue);
    expect(find.text('Newest first'), findsOneWidget);
  });

  testWidgets('saving what is unchanged changes nothing on the server', (
    tester,
  ) async {
    await open(tester);
    await tap(tester, find.text('Save'));
    expect(writes(), isEmpty);
    expect(sent()[1], containsPair('url', _serverUrl));
    expect(sent()[1], containsPair('access_token', 'known-token'));
  });

  testWidgets('a storage schedule turned to the server: the frame first, '
      'then the server reads it and learns the photos', (tester) async {
    await open(tester);
    await tap(tester, find.text('Schedule 1'));
    await pick(tester, 'Source', 'Server');
    await tap(tester, find.widgetWithText(FilterChip, 'Trips'));
    await pick(tester, 'Order', 'Oldest first');
    await tap(tester, find.text('Save'));
    expect(sent()[0], containsPair('source', 'url'));
    expect(sent()[0], containsPair('url', _serverUrl));
    expect(sent()[0], containsPair('access_token', 'known-token'));
    expect(sent()[0], containsPair('manage_config', true));
    expect(writes(), [
      'POST /api/devices/4/refresh',
      'PUT /api/devices/4/schedules/00000001',
      'PUT /api/devices/4/schedules/00000001/albums',
    ]);
    expect(server.bodies.whereType<Map>(), [
      {
        'source': 'gallery',
        'image_connection_id': null,
        'rotation_order': 'oldest_first',
      },
      {
        'source': 'gallery',
        'album_ids': [1],
      },
    ]);
  });

  testWidgets('a frame new to the server gets a token, and the address the '
      'server was given', (tester) async {
    (frame.config['rotate_schedules'] as List).removeLast();
    server
      ..frameUrls = []
      ..frameBase = 'https://frames.example/';
    await open(tester);
    await pick(tester, 'Source', 'Server');
    await tap(tester, find.text('Save'));
    expect(writes().first, 'POST /api/auth/tokens');
    expect(server.bodies.whereType<Map>().first, {
      'name': 'Study',
      'device_id': 4,
    });
    expect(sent().single, containsPair('access_token', 'new-token'));
    expect(sent().single, containsPair('url', 'https://frames.example/image'));
  });

  testWidgets('the token leaves with the server', (tester) async {
    await open(tester);
    await tap(tester, find.text('Schedule 2'));
    await pick(tester, 'Source', 'URL');
    await tester.enterText(
      find.widgetWithText(TextFormField, 'Image URL'),
      'http://other/a.jpg',
    );
    await tester.pumpAndSettle();
    await tap(tester, find.text('Save'));
    expect(sent()[1], containsPair('url', 'http://other/a.jpg'));
    expect(sent()[1], containsPair('access_token', ''));
    expect(sent()[1], containsPair('manage_config', false));
  });

  testWidgets('another account starts from all its photos, as shown', (
    tester,
  ) async {
    await open(tester);
    await tap(tester, find.text('Schedule 2'));
    await pick(tester, 'Photos from', 'Gallery');
    final all = tester.widget<FilterChip>(
      find.widgetWithText(FilterChip, 'All photos'),
    );
    expect(all.selected, isTrue);
    expect(find.widgetWithText(FilterChip, 'Family'), findsNothing);
    // A calendar has no photos
    expect(find.textContaining('Work'), findsNothing);
  });

  testWidgets('without the server the schedules are edited as before', (
    tester,
  ) async {
    server.failing.add('GET /api/connections');
    await open(tester);
    expect(find.textContaining("can't be chosen now: it broke"), findsOne);
    await tap(tester, find.text('Schedule 2'));
    expect(find.text('Image URL'), findsOneWidget);
    await tap(tester, find.text('Save'));
    expect(sent()[1], containsPair('access_token', 'known-token'));
  });

  testWidgets('a selection that cannot be read is not taken for everything', (
    tester,
  ) async {
    server.failing.add('GET /api/devices/4/schedules/00000002/albums');
    await open(tester);
    await tap(tester, find.text('Schedule 2'));
    expect(find.widgetWithText(FilterChip, 'All photos'), findsNothing);
    await tap(tester, find.text('Save'));
    expect(writes(), isEmpty);
  });

  testWidgets('a frame the server does not have is pointed to it', (
    tester,
  ) async {
    server.frames = [];
    await open(tester);
    expect(find.textContaining('add this frame to it first'), findsOneWidget);
  });

  testWidgets('no token: nothing is saved, and it can be tried again', (
    tester,
  ) async {
    (frame.config['rotate_schedules'] as List).removeLast();
    server
      ..frameUrls = []
      ..failing.add('POST /api/auth/tokens');
    await open(tester);
    await pick(tester, 'Source', 'Server');
    final before = frame.patches.length;
    await tap(tester, find.text('Save'));
    expect(frame.patches, hasLength(before));
    expect(find.text('Not saved: it broke'), findsOneWidget);
    server.failing.clear();
    await tap(tester, find.text('Try again'));
    expect(sent().single, containsPair('access_token', 'new-token'));
    expect(writes().last, contains('/schedules/00000001/albums'));
  });

  testWidgets('a server that did not learn the photos can be told again', (
    tester,
  ) async {
    server.failing.add('POST /api/devices/4/refresh');
    await open(tester);
    await tap(tester, find.text('Schedule 1'));
    await pick(tester, 'Source', 'Server');
    await tap(tester, find.text('Save'));
    expect(find.textContaining('The frame has the schedules, but'), findsOne);
    final before = frame.patches.length;
    server.failing.clear();
    await tap(tester, find.text('Try again'));
    expect(frame.patches, hasLength(before));
    expect(writes().last, contains('/schedules/00000001/albums'));
  });

  testWidgets('the source waits for the server, the times do not', (
    tester,
  ) async {
    final gate = Completer<void>();
    server.settingsGate = gate.future;
    // The bar never settles
    await open(tester, settle: false);
    await tester.tap(find.text('Schedule 2'));
    await tester.pump();
    expect(find.text('Image URL'), findsNothing);
    expect(find.textContaining('Reading your PhotoFrame'), findsOneWidget);
    expect(find.text('At specific times'), findsOneWidget);
    final save = find.widgetWithText(TextButton, 'Save');
    expect(tester.widget<TextButton>(save).onPressed, isNull);
    gate.complete();
    await tester.pumpAndSettle();
    expect(find.widgetWithText(FilterChip, 'Family'), findsOneWidget);
    expect(tester.widget<TextButton>(save).onPressed, isNotNull);
  });

  testWidgets('a storage schedule does not take the server\'s token to a '
      'URL', (tester) async {
    (frame.config['rotate_schedules'] as List)[1]['source'] = 'storage';
    await open(tester);
    await tap(tester, find.text('Schedule 2'));
    await pick(tester, 'Source', 'URL');
    await tester.enterText(
      find.widgetWithText(TextFormField, 'Image URL'),
      'http://other/a.jpg',
    );
    await tester.pumpAndSettle();
    await tap(tester, find.text('Save'));
    expect(sent()[1], containsPair('url', 'http://other/a.jpg'));
    expect(sent()[1], containsPair('access_token', ''));
  });

  testWidgets('a frame that does not confirm is said so, and tried again', (
    tester,
  ) async {
    frame.failures['PATCH /api/config'] = 500;
    await open(tester);
    await tap(tester, find.text('Schedule 1'));
    await pick(tester, 'Source', 'Server');
    await tap(tester, find.text('Save'));
    expect(find.textContaining('did not confirm the schedules'), findsOne);
    expect(writes(), isEmpty);
    frame.failures.clear();
    await tap(tester, find.text('Try again'));
    expect(writes().last, contains('/schedules/00000001/albums'));
  });

  testWidgets('albums of another account are kept but do not count', (
    tester,
  ) async {
    server.albums = [
      ...server.albums,
      {
        'id': 9,
        'name': 'Elsewhere',
        'source': 'immich',
        'connection_id': 4,
        'sync_enabled': true,
      },
    ];
    server.connections = [
      ...server.connections,
      {'id': 4, 'source': 'immich', 'name': 'Cabin'},
    ];
    server.scheduleAlbums['00000002'] = [2, 9];
    await open(tester);
    await tap(tester, find.text('Schedule 2'));
    expect(find.widgetWithText(FilterChip, 'Elsewhere'), findsNothing);
    final all = find.widgetWithText(FilterChip, 'All photos');
    expect(tester.widget<FilterChip>(all).selected, isFalse);
    await tap(tester, all);
    expect(tester.widget<FilterChip>(all).selected, isTrue);
    await tap(tester, find.text('Save'));
    expect(server.bodies.whereType<Map>().last['album_ids'], [9]);
  });
}
