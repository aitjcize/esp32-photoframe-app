import 'dart:async';

import 'package:esp32_photoframe_app/providers/device_provider.dart';
import 'package:esp32_photoframe_app/providers/server_provider.dart';
import 'package:esp32_photoframe_app/screens/page_setup_screen.dart';
import 'package:esp32_photoframe_app/screens/settings_screen.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';

import '../support/fake_frame.dart';
import '../support/fake_pages.dart';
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
    await openSettingsPage(tester, 'Auto rotate');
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

  /// Changes when a schedule rotates, and nothing about its photos.
  Future<void> changeDays(WidgetTester tester) async {
    if (find.text('Weekends').evaluate().isEmpty) {
      await tap(tester, find.text('Schedule 1'));
    }
    await tap(tester, find.text('Weekends').first);
  }

  testWidgets('photos that are unchanged are not saved to the server', (
    tester,
  ) async {
    await open(tester);
    final save = find.widgetWithText(TextButton, 'Save');
    expect(tester.widget<TextButton>(save).onPressed, isNull);
    await changeDays(tester);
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

  for (final reached in [true, false]) {
    testWidgets('settings go through the server, which '
        '${reached ? 'reaches' : 'keeps them for'} the frame', (tester) async {
      final signedIn = await open(tester);
      tester
              .element(find.text('Schedule 1'))
              .read<DeviceProvider>()
              .saveSettings =
          signedIn.saveSettings;
      server
        ..onRead = () {
          server.frameConfig = {...frame.config};
          return true;
        }
        ..pushResult = reached ? 'synced' : 'offline'
        ..onConfig = (body) {
          if (!reached) {
            frame.unreachable = true;
          } else {
            frame.config.addAll({...body['config'] as Map<String, dynamic>});
          }
        };
      await tap(tester, find.text('Schedule 1'));
      await pick(tester, 'Source', 'Server');
      await tap(tester, find.widgetWithText(FilterChip, 'Trips'));
      await tap(tester, find.text('Save'));
      expect((server.frameConfig!['rotate_schedules'] as List).first, {
        ...(server.frameConfig!['rotate_schedules'] as List).first as Map,
        'source': 'url',
        'url': _serverUrl,
      });
      expect(writes(), [
        'POST /api/devices/4/refresh',
        'PUT /api/devices/4/config',
        // It has read the frame by then if it got the change there
        if (reached) 'POST /api/devices/4/refresh',
        'PUT /api/devices/4/schedules/00000001',
        'PUT /api/devices/4/schedules/00000001/albums',
      ]);
      expect(
        find.textContaining('Your server has the change'),
        reached ? findsNothing : findsOneWidget,
      );
      if (reached) expect(frame.patches, isEmpty);
    });
  }

  testWidgets('AI generation asks what to make, and tells the server', (
    tester,
  ) async {
    server
      ..makers = {'google'}
      ..frames.single['layout'] = 'photo_overlay';
    await open(tester);
    await tap(tester, find.text('Schedule 1'));
    await pick(tester, 'Source', 'Server');
    await pick(tester, 'Source on your server', 'AI generation');
    await tap(tester, find.text('Save'));
    expect(frame.patches, isEmpty, reason: 'nothing to make yet');
    await tester.enterText(find.widgetWithText(TextField, 'Prompt'), 'a fox ');
    await tester.pumpAndSettle();
    await tap(tester, find.text('Save'));
    expect(sent()[0], containsPair('url', _serverUrl));
    expect(writes(), [
      'POST /api/devices/4/refresh',
      'PUT /api/devices/4/schedules/00000001',
    ]);
    expect(server.bodies.whereType<Map>().single, {
      'source': 'ai_generation',
      'image_connection_id': null,
      'rotation_order': 'random',
      'ai_provider': 'google',
      'ai_model': 'gemini-nano-banana-3',
      'ai_prompt': 'a fox',
    });
  });

  for (final own in <bool?>[null, false]) {
    testWidgets('two photos go together as set for a schedule, or else for '
        'the frame: $own', (tester) async {
      server.frames.single.addAll({'page_id': null, 'enable_collage': true});
      if (own != null) {
        (server.frames.single['schedule_bindings'] as List).single['collage'] =
            own;
      }
      await open(tester);
      await tap(tester, find.text('Schedule 2'));
      final collage = find.widgetWithText(SwitchListTile, 'Collage');
      final shown = own ?? true;
      expect(tester.widget<SwitchListTile>(collage).value, shown);
      await tap(tester, collage);
      await tap(tester, find.text('Save'));
      expect(
        server.bodies.whereType<Map>().firstWhere(
          (b) => b.containsKey('rotation_order'),
        ),
        containsPair('collage', !shown),
      );
    });
  }

  testWidgets('a server with one collage setting per frame has it there', (
    tester,
  ) async {
    await open(tester);
    await tap(tester, find.text('Schedule 2'));
    expect(find.text('Order'), findsWidgets);
    expect(find.text('Collage'), findsNothing);
  });

  testWidgets('AI generation needs a server with a key', (tester) async {
    await open(tester);
    await tap(tester, find.text('Schedule 1'));
    await pick(tester, 'Source', 'Server');
    await pick(tester, 'Source on your server', 'AI generation');
    await tester.enterText(find.widgetWithText(TextField, 'Prompt'), 'a fox');
    await tester.pumpAndSettle();
    await tap(tester, find.text('Save'));
    // Neither gets half of it
    expect(frame.patches, isEmpty);
    expect(writes(), isEmpty);
  });

  testWidgets('each schedule has its own AI description', (tester) async {
    server
      ..makers = {'google'}
      ..frames.single.addAll({
        'ai_provider': 'google',
        'ai_model': 'gemini-3-pro-image',
        'ai_prompt': 'a boat',
        'schedule_bindings': [
          {
            'schedule_id': '00000002',
            'source': 'ai_generation',
            'ai_provider': 'google',
            'ai_model': 'gemini-3-pro-image',
            'ai_prompt': 'a lighthouse',
          },
        ],
      });
    await open(tester);
    await tap(tester, find.text('Schedule 2'));
    expect(find.text('a lighthouse'), findsOneWidget);
    await tap(tester, find.text('Schedule 2'));
    await tap(tester, find.text('Schedule 1'));
    await pick(tester, 'Source', 'Server');
    await pick(tester, 'Source on your server', 'AI generation');
    // As the frame was set before schedules had their own
    expect(find.text('a boat'), findsOneWidget);
    await tap(tester, find.text('Save'));
    expect(writes().last, 'PUT /api/devices/4/schedules/00000001');
    expect(
      server.bodies.whereType<Map>().single,
      containsPair('ai_prompt', 'a boat'),
    );
  });

  testWidgets('each schedule has its own web addresses', (tester) async {
    server.frames.single.addAll({
      'image_urls': ['http://cam/a.jpg'],
      'schedule_bindings': [
        {
          'schedule_id': '00000002',
          'source': 'url_proxy',
          'image_urls': ['http://own/b.jpg'],
        },
      ],
    });
    await open(tester);
    await tap(tester, find.text('Schedule 2'));
    expect(find.text('http://own/b.jpg'), findsOneWidget);
    await tap(tester, find.text('Schedule 2'));
    await tap(tester, find.text('Schedule 1'));
    await pick(tester, 'Source', 'Server');
    await pick(tester, 'Source on your server', 'Web addresses');
    // What the frame is set to
    expect(find.text('http://cam/a.jpg'), findsOneWidget);
    final field = find.widgetWithText(TextField, 'Addresses');
    for (final bad in ['', 'cam/a.jpg']) {
      await tester.enterText(field, bad);
      await tester.pumpAndSettle();
      await tap(tester, find.text('Save'));
      expect(writes(), isEmpty);
    }
    await tester.enterText(field, 'http://cam/c.jpg\n http://cam/d.jpg\n');
    await tester.pumpAndSettle();
    await tap(tester, find.text('Save'));
    expect(writes().last, 'PUT /api/devices/4/schedules/00000001');
    expect(server.bodies.whereType<Map>().single, {
      'source': 'url_proxy',
      'image_connection_id': null,
      'rotation_order': 'random',
      'image_urls': ['http://cam/c.jpg', 'http://cam/d.jpg'],
    });
  });

  testWidgets('a schedule with a page keeps it, and can leave it', (
    tester,
  ) async {
    server
      ..pages = [
        fakePage(3, 'Morning', items: [('p', 'cards', 'core/photo')]),
      ]
      ..frames.single['page_id'] = null
      ..frames.single['schedule_bindings'] = [
        {'schedule_id': '00000002', 'source': 'page', 'page_id': 3},
      ];
    await open(tester);
    await tap(tester, find.text('Schedule 2'));
    expect(find.text('Morning'), findsOneWidget);
    await pick(tester, 'Source on your server', 'Gallery');
    expect(find.text('Morning'), findsNothing);
    await tap(tester, find.text('Save'));
    expect(
      server.bodies.whereType<Map>().map((b) => b['source']),
      contains('gallery'),
    );
  });

  testWidgets('a schedule can show a page, with its photos on it', (
    tester,
  ) async {
    server
      ..pages = [
        fakePage(3, 'Morning', items: [('p', 'cards', 'core/photo')]),
      ]
      ..frames.single['page_id'] = null;
    await open(tester);
    await tap(tester, find.text('Schedule 2'));
    await pick(tester, 'Source on your server', 'Page');
    // The only page there is, with what the schedule showed until now
    expect(find.byType(PageSetupScreen), findsOneWidget);
    await tester.pageBack();
    await tester.pumpAndSettle();
    // Not without a page
    await tap(tester, find.text('Save'));
    expect(writes().where((c) => c.startsWith('PUT')), isEmpty);
    await tap(tester, find.text('Not chosen'));
    await tap(tester, find.text('Done'));
    expect(find.text('Morning'), findsOneWidget);
    await tap(tester, find.text('Save'));
    final call = server.calls.indexOf('PUT /api/devices/4/schedules/00000002');
    expect(server.bodies[call], {
      'source': 'page',
      'image_connection_id': null,
      'rotation_order': 'newest_first',
      'page_id': 3,
      'page_spots': {
        'p': {
          'settings': {
            'photos': {
              'source': 'immich',
              'connection_id': 3,
              'album_ids': [2],
              'rotation_order': 'newest_first',
            },
          },
        },
      },
    });
  });

  testWidgets('a page is begun with the gallery where photos were the usual', (
    tester,
  ) async {
    server
      ..pages = [
        fakePage(3, 'Morning', items: [('p', 'cards', 'core/photo')]),
      ]
      ..frames.single['page_id'] = null
      ..frames.single['schedule_bindings'] = [
        {'schedule_id': '00000002', 'source': ''},
      ];
    await open(tester);
    await tap(tester, find.text('Schedule 2'));
    await pick(tester, 'Source on your server', 'Page');
    expect(find.widgetWithText(ListTile, 'Gallery'), findsOneWidget);
    await tap(tester, find.text('Done'));
    expect(find.byType(PageSetupScreen), findsNothing);
  });

  testWidgets('a server too old for pages does not offer them', (tester) async {
    await open(tester);
    await tap(tester, find.text('Schedule 2'));
    await tap(
      tester,
      find.byWidgetPredicate(
        (w) =>
            w is DropdownButtonFormField &&
            w.decoration.labelText == 'Source on your server',
      ),
    );
    expect(find.text('Gallery'), findsWidgets);
    expect(find.text('Page'), findsNothing);
  });

  testWidgets('an older server keeps web addresses for itself', (tester) async {
    await open(tester);
    await tap(tester, find.text('Schedule 1'));
    await pick(tester, 'Source', 'Server');
    await pick(tester, 'Source on your server', 'Web addresses');
    expect(find.textContaining('update your PhotoFrame'), findsOneWidget);
    await tap(tester, find.text('Save'));
    expect(
      server.bodies.whereType<Map>().single,
      isNot(contains('image_urls')),
    );
  });

  testWidgets('an older server has one AI description per frame', (
    tester,
  ) async {
    server
      ..schedulePrompts = false
      ..makers = {'google'}
      ..frames.single.addAll({
        'layout': 'photo_overlay',
        'source': 'ai_generation',
        'ai_provider': 'google',
        'ai_model': 'gemini-3-pro-image',
        'schedule_bindings': [
          {'schedule_id': '00000002', 'source': 'ai_generation'},
        ],
      });
    await open(tester);
    await tap(tester, find.text('Schedule 2'));
    await tester.enterText(find.widgetWithText(TextField, 'Prompt'), 'a fox');
    await tester.pumpAndSettle();
    await tap(tester, find.text('Save'));
    expect(writes().last, 'PUT /api/devices/4');
    final device = server.bodies.whereType<Map>().last;
    expect(device, containsPair('ai_prompt', 'a fox'));
    // It replaces all of a frame's settings
    expect(device, containsPair('layout', 'photo_overlay'));
    expect(device, containsPair('host', 'frame'));
  });

  testWidgets('a frame new to the server gets a token, and the address the '
      'server was given', (tester) async {
    (frame.config['rotate_schedules'] as List).removeLast();
    server
      ..frameUrls = []
      ..frameBase = 'https://frames.example/';
    await open(tester);
    await tap(tester, find.text('Schedule 1'));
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

  bool marked(WidgetTester tester, String album) => tester
      .widget<FilterChip>(find.widgetWithText(FilterChip, album))
      .selected;

  testWidgets('away from the server and back finds what was chosen', (
    tester,
  ) async {
    await open(tester);
    await tap(tester, find.text('Schedule 2'));
    await pick(tester, 'Source on your server', 'Gallery');
    await tap(tester, find.widgetWithText(FilterChip, 'Trips'));
    for (final other in ['Frame storage', 'URL']) {
      await pick(tester, 'Source', other);
      await pick(tester, 'Source', 'Server');
      expect(marked(tester, 'Trips'), isTrue);
    }
    // Each source has its own albums
    await pick(tester, 'Source on your server', 'Immich · Home');
    expect(marked(tester, 'Family'), isTrue);
    await pick(tester, 'Source on your server', 'Gallery');
    expect(marked(tester, 'Trips'), isTrue);
    await tap(tester, find.text('Save'));
    expect(server.bodies.whereType<Map>().last, {
      'source': 'gallery',
      'album_ids': [1],
    });
    expect(server.scheduleAlbums['00000002'], unorderedEquals([1, 2]));
  });

  testWidgets('the cron form does not lose what was chosen', (tester) async {
    await open(tester);
    await tap(tester, find.text('Schedule 2'));
    await pick(tester, 'Source on your server', 'Gallery');
    await pick(tester, 'Source', 'Frame storage');
    await tap(tester, find.textContaining('Advanced'));
    await tap(tester, find.textContaining('Use builder'));
    await pick(tester, 'Source', 'Server');
    expect(find.widgetWithText(FilterChip, 'Trips'), findsOneWidget);
  });

  testWidgets('a schedule on storage returns to what the server kept', (
    tester,
  ) async {
    (server.frames.single['schedule_bindings']! as List).add({
      'schedule_id': '00000001',
      'source': 'immich',
      'image_connection_id': 3,
      'rotation_order': 'oldest_first',
    });
    server.scheduleAlbums['00000001'] = [2, 1];
    await open(tester);
    await tap(tester, find.text('Schedule 1'));
    expect(find.text('Source on your server'), findsNothing);
    await pick(tester, 'Source', 'Server');
    expect(find.text('Oldest first'), findsOneWidget);
    expect(marked(tester, 'Family'), isTrue);
    await pick(tester, 'Source on your server', 'Gallery');
    expect(marked(tester, 'Trips'), isTrue);
  });

  testWidgets('another account starts from all its photos, as shown', (
    tester,
  ) async {
    await open(tester);
    await tap(tester, find.text('Schedule 2'));
    await pick(tester, 'Source on your server', 'Gallery');
    final all = tester.widget<FilterChip>(
      find.widgetWithText(FilterChip, 'All photos'),
    );
    expect(all.selected, isTrue);
    expect(find.widgetWithText(FilterChip, 'Family'), findsNothing);
    // A calendar has no photos
    expect(find.textContaining('Work'), findsNothing);
  });

  testWidgets('the status update URL comes with the server', (tester) async {
    const status = 'http://nas.local:9607/api/frame-status';
    (frame.config['rotate_schedules'] as List).removeLast();
    frame.config['status_url'] = '';
    await open(tester);
    await tap(tester, find.text('Schedule 1'));
    await pick(tester, 'Source', 'Server');
    await tap(tester, find.text('Save'));
    expect(sent().single['url'], _serverUrl);
    expect(frame.patches.last['status_url'], status);

    await tap(tester, find.text('Rotation schedule'));
    await tap(tester, find.text('Schedule 1'));
    await pick(tester, 'Source', 'Frame storage');
    await tap(tester, find.text('Save'));
    // The server still lists the frame
    expect(frame.patches.last, isNot(contains('status_url')));
    expect(frame.config['status_url'], status);
  });

  for (final filled in [false, true]) {
    testWidgets('a frame that used the server before gets the status update '
        'URL unless it had it: $filled', (tester) async {
      frame.config['status_url'] = '';
      server.frames.single['status_url_filled'] = filled;
      await open(tester);
      await tap(tester, find.text('Schedule 1'));
      await pick(tester, 'Source', 'Server');
      await tap(tester, find.text('Save'));
      expect(
        frame.patches.last['status_url'],
        filled ? isNull : 'http://nas.local:9607/api/frame-status',
      );
    });
  }

  for (final failing in [false, true]) {
    testWidgets('the server learns that the frame got its URL, also with no '
        'photos chosen anew${failing ? ', if it can' : ''}', (tester) async {
      frame.config['status_url'] = '';
      server.frames.single['status_url_filled'] = false;
      if (failing) server.failing.add('POST /api/devices/4/refresh');
      await open(tester);
      await changeDays(tester);
      await tap(tester, find.text('Save'));
      expect(frame.patches.last, contains('status_url'));
      expect(writes(), ['POST /api/devices/4/refresh']);
      expect(find.textContaining('does not know'), findsNothing);
    });
  }

  testWidgets('without the server the schedules are edited as before', (
    tester,
  ) async {
    server.failing.add('GET /api/connections');
    await open(tester);
    expect(find.textContaining("can't be chosen now: it broke"), findsOne);
    await tap(tester, find.text('Schedule 2'));
    expect(find.text('Image URL'), findsOneWidget);
    await changeDays(tester);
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
    await changeDays(tester);
    await tap(tester, find.text('Save'));
    expect(sent(), hasLength(2));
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
    await tap(tester, find.text('Schedule 1'));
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
    await tester.tap(find.text('Schedule 1'));
    await tester.pump();
    await tester.tap(find.text('Weekends'));
    await tester.pump();
    await tester.tap(find.text('Schedule 1'));
    await tester.pump();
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
