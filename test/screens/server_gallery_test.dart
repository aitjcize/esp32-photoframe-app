import 'dart:async';
import 'dart:typed_data';

import 'package:esp32_photoframe_app/models/device.dart';
import 'package:esp32_photoframe_app/providers/device_provider.dart';
import 'package:esp32_photoframe_app/providers/server_provider.dart';
import 'package:esp32_photoframe_app/screens/gallery_screen.dart';
import 'package:esp32_photoframe_app/screens/photo_view.dart';
import 'package:esp32_photoframe_app/screens/picture_style_screen.dart';
import 'package:esp32_photoframe_app/screens/page_setup_screen.dart';
import 'package:esp32_photoframe_app/screens/server_gallery.dart';
import 'package:esp32_photoframe_app/screens/server_screen.dart';
import 'package:esp32_photoframe_app/services/server_sources.dart';
import 'package:esp32_photoframe_app/widgets/frame_picture.dart';
import 'package:esp32_photoframe_app/widgets/page_preview.dart';
import 'package:esp32_photoframe_app/widgets/widget_settings.dart';
import 'package:esp32_photoframe_app/widgets/prompt_field.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image_picker_platform_interface/image_picker_platform_interface.dart';
import 'package:universal_ble/universal_ble.dart';

import '../support/fake_ble.dart';
import '../support/fake_frame.dart';
import '../support/fake_image_picker.dart';
import '../support/fake_pages.dart';
import '../support/fake_server.dart';
import '../support/harness.dart';

void main() {
  late FakeFrame frame;
  late FakeServer server;
  late DeviceProvider frames;

  setUp(() {
    resetStorage();
    frame = FakeFrame(deviceName: 'Living room');
    server = FakeServer()
      ..frames = [
        {'id': 4, 'name': 'Living room', 'host': 'frame'},
      ]
      ..albums = [
        {'id': 1, 'name': 'Trips', 'source': 'gallery'},
        {
          'id': 2,
          'name': 'Family',
          'source': 'immich',
          'connection_name': 'Home',
          'connection_id': 3,
          'sync_enabled': true,
          'asset_count': 1,
        },
        {'id': 3, 'name': 'Unsynced', 'source': 'immich', 'asset_count': 9},
      ]
      ..photos = [
        {'id': 11, 'source': 'gallery', 'album': 1, 'caption': 'Kyoto'},
        {'id': 12, 'source': 'immich', 'album': 2, 'connection_id': 3},
        {'id': 13, 'source': 'gallery', 'album': 9},
      ];
  });

  Future<ServerProvider> open(
    WidgetTester tester, {
    Device device = frameDevice,
    bool connect = true,
  }) async {
    final provider = ServerProvider(
      client: server.client,
      now: () => server.now,
    );
    if (connect) await provider.connect('nas.local', 'admin', 'pw');
    frames = await connectedProvider(frame, device: device);
    await pumpScreen(tester, frames, const GalleryScreen(), server: provider);
    await tester.pumpAndSettle();
    return provider;
  }

  Future<void> tap(WidgetTester tester, Finder finder) async {
    await tester.ensureVisible(finder);
    await tester.pumpAndSettle();
    await tester.tap(finder);
    await tester.pumpAndSettle();
  }

  Future<ServerProvider> openServer(WidgetTester tester) async {
    final provider = await open(tester);
    imageLoads.loads.clear();
    await tap(tester, find.text('Server'));
    return provider;
  }

  Finder photo(int id) => find.byKey(ValueKey(id));

  testWidgets('is not offered without a server', (tester) async {
    await open(tester, connect: false);
    expect(find.text('On frame'), findsNothing);
  });

  testWidgets('is not offered on the hotspot of a frame', (tester) async {
    await open(
      tester,
      device: const Device(name: 'H', host: kHotspotHost),
    );
    expect(find.text('On frame'), findsNothing);
  });

  testWidgets('leaves the frame\'s own gallery first and as it is', (
    tester,
  ) async {
    await openServer(tester);
    expect(find.byType(ServerGallery), findsOneWidget);
    expect(find.text('Add photo'), findsNothing);
    await tap(tester, find.text('On frame'));
    expect(find.byType(ServerGallery), findsNothing);
    expect(find.text('Default'), findsOneWidget);
    expect(find.text('Add photo'), findsOneWidget);
  });

  group('is shown first', () {
    const url = 'http://nas.local:9607/image';
    List<Map<String, Object?>> schedules(List<String?> urls) => [
      for (final (i, at) in urls.indexed)
        {
          'id': '0000000$i',
          'cron': ['0 8 *'],
          'source': at == null ? 'storage' : 'url',
          'url': ?at,
        },
    ];
    Future<bool> opened(WidgetTester tester) async {
      await open(tester);
      return find.byType(ServerGallery).evaluate().isNotEmpty;
    }

    setUp(() => frame.config['auto_rotate'] = true);

    testWidgets('for a frame that gets its pictures there', (tester) async {
      frame.config['rotate_schedules'] = schedules([null, url]);
      expect(await opened(tester), isTrue);
      // The choice stays theirs
      await tap(tester, find.text('On frame'));
      expect(find.byType(ServerGallery), findsNothing);
    });

    testWidgets('and one with older firmware', (tester) async {
      frame.config
        ..remove('rotate_schedules')
        ..['rotation_mode'] = 'url'
        ..['image_url'] = url;
      expect(await opened(tester), isTrue);
    });

    for (final (name, urls, rotates) in [
      ('its storage', [null], true),
      ('another address', ['http://elsewhere/image'], true),
      ('nothing', <String?>[], true),
      ('the server, but not by itself', [url], false),
    ]) {
      testWidgets('not for one that shows $name', (tester) async {
        // As when last opened
        resetStorage({'device_${frameDevice.onlineKey}_on_server': true});
        frame.config['rotate_schedules'] = schedules(urls);
        frame.config['auto_rotate'] = rotates;
        expect(await opened(tester), isFalse);
        expect(await frames.loadRotatesFromServer(), isFalse);
      });
    }

    testWidgets('not once the page is used', (tester) async {
      frame.config['rotate_schedules'] = schedules([url]);
      final answer = Completer<void>();
      server.gates['GET /api/settings'] = answer.future;
      expect(await opened(tester), isFalse);
      await tester.tapAt(tester.getCenter(find.byType(Scaffold).first));
      answer.complete();
      await tester.pumpAndSettle();
      expect(find.byType(ServerGallery), findsNothing);
      expect(await frames.loadRotatesFromServer(), isTrue);
    });

    testWidgets('not once a side is chosen without a touch', (tester) async {
      resetStorage({'device_${frameDevice.onlineKey}_on_server': true});
      frame.config['rotate_schedules'] = schedules([url]);
      final answer = Completer<void>();
      server.gates['GET /api/settings'] = answer.future;
      expect(await opened(tester), isTrue);
      tester
          .widget<SegmentedButton<bool>>(find.byType(SegmentedButton<bool>))
          .onSelectionChanged!({false});
      answer.complete();
      await tester.pumpAndSettle();
      expect(find.byType(ServerGallery), findsNothing);
    });

    testWidgets('at once the next time', (tester) async {
      frame.config['rotate_schedules'] = schedules([url]);
      await opened(tester);
      expect(await frames.loadRotatesFromServer(), isTrue);
    });
  });

  testWidgets('opens a photo in more detail', (tester) async {
    await openServer(tester);
    await tap(tester, photo(11));
    expect(
      imageLoads.loads.map((l) => l.$1),
      contains('http://nas.local:9607/api/gallery/thumbnail/11?size=large'),
    );
    // Only that one
    expect(
      imageLoads.loads.where((l) => l.$1.contains('size=')).map((l) => l.$1),
      everyElement(contains('/11?')),
    );
  });

  testWidgets('shows the photos, signed in, and each album', (tester) async {
    await openServer(tester);
    expect(photo(11), findsOneWidget);
    expect(photo(13), findsOneWidget);
    final (url, headers) = imageLoads.loads.first;
    expect(url, 'http://nas.local:9607/api/gallery/thumbnail/11');
    expect(headers!['authorization'], 'Bearer ${server.tokens.last}');
    await tap(tester, find.text('Trips'));
    expect(photo(11), findsOneWidget);
    expect(photo(13), findsNothing);
  });

  group('of the source the frame shows', () {
    const url = 'http://nas.local:9607/image';
    Map<String, Object?> schedule(String id, String cron, [String at = url]) =>
        {
          'id': id,
          'cron': [cron],
          'source': 'url',
          'url': at,
        };

    setUp(() {
      server
        ..frames = [
          {
            'id': 4,
            'name': 'Living room',
            'host': 'frame',
            'source': 'gallery',
            'schedule_bindings': [
              {
                'schedule_id': '00000001',
                'source': 'immich',
                'image_connection_id': 3,
                'rotation_order': 'newest_first',
              },
            ],
          },
        ]
        ..connections = [
          {'id': 3, 'source': 'immich', 'name': 'Home'},
          {'id': 5, 'source': 'synology_photos', 'name': 'NAS'},
          {'id': 9, 'source': 'google_calendar', 'name': 'Work'},
        ]
        ..frameConfig = {
          'rotate_schedules': [schedule('00000001', '0 8 *')],
        };
    });

    testWidgets('only, with its own albums', (tester) async {
      await openServer(tester);
      expect(find.text('Immich · Home'), findsOneWidget);
      expect(find.text('Shown by this frame'), findsOneWidget);
      expect(photo(12), findsOneWidget);
      expect(photo(11), findsNothing);
      expect(find.text('Family'), findsOneWidget);
      expect(find.text('Trips'), findsNothing);
      expect(find.text('Unsynced'), findsNothing);
      // Photos come from Immich itself, and it shows this already
      expect(find.text('Add photos'), findsNothing);
      expect(find.text('New album'), findsNothing);
      expect(find.text('Use for frame'), findsNothing);
    });

    testWidgets('until it is given another one', (tester) async {
      await openServer(tester);
      await tap(tester, find.text('Immich · Home'));
      expect(find.text('Synology Photos · NAS'), findsOneWidget);
      await tap(tester, find.widgetWithText(ListTile, 'Gallery'));
      // Looking changes nothing
      expect(server.calls.where((c) => c.startsWith('PUT')), isEmpty);
      expect(photo(11), findsOneWidget);
      expect(photo(12), findsNothing);
      expect(find.text('This frame shows Immich · Home'), findsOneWidget);

      await tap(tester, find.text('Use for frame'));
      expect(server.calls, contains('PUT /api/devices/4/schedules/00000001'));
      expect(
        server.bodies,
        contains(
          equals({
            'source': 'gallery',
            'image_connection_id': null,
            'rotation_order': 'newest_first',
          }),
        ),
      );
      expect(find.text('Shown by this frame'), findsOneWidget);
      expect(find.textContaining('from its next picture on'), findsOneWidget);
      expect(find.text('Use for frame'), findsNothing);
    });

    testWidgets('one schedule at a time', (tester) async {
      server.frameConfig = {
        'rotate_schedules': [
          schedule('00000001', '0 8 *'),
          schedule('00000002', '0 20 *'),
          schedule('00000003', '0 21 *', 'http://elsewhere/image'),
        ],
      };
      await openServer(tester);
      // Whichever is next, each says what it shows
      expect(find.text('At 8:00 AM · Immich · Home'), findsOneWidget);
      expect(find.text('At 9:00 PM · Web address'), findsOneWidget);
      final where = tester.getTopLeft(find.text('On frame'));
      await tester.ensureVisible(find.text('At 8:00 PM · Gallery'));
      await tester.pumpAndSettle();
      await tap(tester, find.text('At 8:00 PM · Gallery'));
      expect(tester.getTopLeft(find.text('On frame')), where);
      expect(find.text('Shown by this schedule'), findsOneWidget);
      expect(photo(11), findsOneWidget);
      await tap(tester, find.widgetWithIcon(InkWell, Icons.expand_more));
      await tap(tester, find.text('Synology Photos · NAS'));
      expect(find.text('This schedule shows Gallery'), findsOneWidget);
      await tap(tester, find.text('Use for schedule'));
      expect(server.calls.where((c) => c.startsWith('PUT')), [
        'PUT /api/devices/4/schedules/00000002',
        'PUT /api/devices/4/schedules/00000002/albums',
      ]);
      expect(
        server.bodies,
        contains(
          equals({
            'source': 'synology_photos',
            'image_connection_id': 5,
            'rotation_order': 'random',
          }),
        ),
      );
      expect(find.text('At 8:00 PM · Synology Photos · NAS'), findsOneWidget);
      expect(find.text('Shown by this schedule'), findsOneWidget);

      // One that has its pictures elsewhere shows none of the server's
      await tap(tester, find.text('At 9:00 PM · Web address'));
      expect(find.textContaining('from another web address'), findsOneWidget);
      expect(photo(11), findsNothing);
      await tap(tester, find.text('At 8:00 AM · Immich · Home'));
      expect(photo(12), findsOneWidget);
    });

    testWidgets('and follows it again once it was given a source here', (
      tester,
    ) async {
      final active = ValueNotifier(true);
      final provider = ServerProvider(
        client: server.client,
        now: () => server.now,
      );
      await provider.connect('nas.local', 'admin', 'pw');
      frame.config['rotate_schedules'] = [schedule('00000001', '0 8 *')];
      frames = await connectedProvider(frame);
      await pumpScreen(
        tester,
        frames,
        ValueListenableBuilder(
          valueListenable: active,
          builder: (_, active, _) => GalleryScreen(active: active),
        ),
        server: provider,
      );
      await tap(tester, find.text('Server'));
      await tap(tester, find.widgetWithIcon(InkWell, Icons.expand_more));
      await tap(tester, find.widgetWithText(ListTile, 'Gallery'));
      await tap(tester, find.text('Use for frame'));
      expect(find.text('Shown by this frame'), findsOneWidget);

      active.value = false;
      await tester.pumpAndSettle();
      await frames.updateConfig({
        'rotate_schedules': [
          {
            'id': '00000001',
            'cron': ['0 8 *'],
            'source': 'storage',
          },
        ],
      });
      active.value = true;
      await tester.pumpAndSettle();
      expect(find.textContaining("the frame's own storage"), findsOneWidget);
      expect(photo(11), findsNothing);
    });

    testWidgets('and a frame without schedules shows none', (tester) async {
      server.frameConfig = {'rotate_schedules': <Object?>[]};
      await openServer(tester);
      expect(find.textContaining("frame's own storage"), findsNothing);
      expect(find.textContaining('does not know yet'), findsOneWidget);
    });

    testWidgets('and leads to how its pictures look', (tester) async {
      await openServer(tester);
      await tap(tester, find.text('Picture style'));
      expect(find.byType(PictureStyleScreen), findsOneWidget);
    });

    testWidgets('and says why it stays when the server refuses', (
      tester,
    ) async {
      server.failing.add('PUT /api/devices/4/schedules/00000001');
      await openServer(tester);
      await tap(tester, find.text('Immich · Home'));
      await tap(tester, find.widgetWithText(ListTile, 'Gallery'));
      await tap(tester, find.text('Use for frame'));
      expect(find.text('Not changed: it broke'), findsOneWidget);
      expect(find.text('This frame shows Immich · Home'), findsOneWidget);
    });

    testWidgets('and keeps its collages with photos from elsewhere', (
      tester,
    ) async {
      final frame = server.frames.firstWhere((f) => f['id'] == 4);
      frame['page_id'] = null;
      (frame['schedule_bindings'] as List).cast<Map>().firstWhere(
        (b) => b['schedule_id'] == '00000001',
      )['collage'] = true;
      await openServer(tester);
      await tap(tester, find.text('Immich · Home'));
      await tap(tester, find.widgetWithText(ListTile, 'Gallery'));
      await tap(tester, find.text('Use for frame'));
      final call = server.calls.lastIndexOf(
        'PUT /api/devices/4/schedules/00000001',
      );
      expect(server.bodies[call], containsPair('collage', true));
    });

    testWidgets('until it goes back to the usual photos of the frame', (
      tester,
    ) async {
      await openServer(tester);
      await tap(tester, find.text('Immich · Home'));
      await tap(tester, find.text("The frame's usual photos"));
      final call = server.calls.lastIndexOf(
        'PUT /api/devices/4/schedules/00000001',
      );
      expect((server.bodies[call]! as Map)['source'], '');
    });

    testWidgets('even one without photos to browse', (tester) async {
      await openServer(tester);
      await tap(tester, find.text('Immich · Home'));
      // This server is too old for pages
      expect(find.text('Page'), findsNothing);
      await tap(tester, find.text('Fractal'));
      expect(find.textContaining('nothing to browse'), findsOneWidget);
      await tap(tester, find.text('Use for frame'));
      expect(find.text('Shown by this frame'), findsOneWidget);
    });

    group('and a page', () {
      setUp(() {
        server
          ..pages = [
            fakePage(
              3,
              'Morning',
              items: [
                ('p', 'cards', 'core/photo'),
                ('d', 'cards', 'core/date'),
              ],
            ),
          ]
          ..frames.single['page_id'] = null;
      });

      group('with what photos had no place for', () {
        const call = 'PUT /api/devices/4/schedules/00000001';
        final add = find.text('Add date, weather or events');
        Map last(String call) =>
            server.bodies[server.calls.lastIndexOf(call)]! as Map;
        bool changed() => server.calls.any(
          (c) => c.startsWith('PUT') || c.startsWith('POST /api/pages'),
        );
        void overlay() => server.pages!.add(
          fakePage(
            8,
            'Photo with info overlay',
            layout: 'photo_overlay',
            items: [
              ('p', 'photo', 'core/photo'),
              ('d', 'start', 'core/date'),
              ('w', 'end', 'core/weather'),
            ],
          ),
        );

        testWidgets('is a tap away from the photos', (tester) async {
          overlay();
          await openServer(tester);
          expect(find.text('Picture style'), findsNothing);
          await tap(tester, add);
          // To look at first
          expect(changed(), isFalse);
          expect(find.byType(PagePreview), findsOneWidget);
          expect(
            find.textContaining('This frame shows Immich'),
            findsOneWidget,
          );
          expect(add, findsNothing);
          await tap(tester, find.text('Use for frame'));
          expect(last(call), containsPair('page_id', 8));
          final photos =
              ((last(call)['page_spots'] as Map)['p'] as Map)['settings']
                  as Map;
          expect(photos['photos'], containsPair('source', 'immich'));
          expect(find.text('Shown by this frame'), findsOneWidget);
        });

        testWidgets('has the photos of today where it was before', (
          tester,
        ) async {
          overlay();
          server.frames.single['page_setups'] = [
            {
              'schedule_id': '00000001',
              'page_id': 8,
              'spots': {
                'p': {
                  'settings': {
                    'photos': {'source': 'gallery'},
                  },
                },
                'd': {'widget': 'none'},
              },
            },
          ];
          await openServer(tester);
          await tap(tester, add);
          await tap(tester, find.text('Use for frame'));
          final spots = last(call)['page_spots'] as Map;
          expect(
            ((spots['p'] as Map)['settings'] as Map)['photos'],
            containsPair('source', 'immich'),
          );
          expect(spots['d'], {'widget': 'none'});
        });

        testWidgets('brings its page back if that was deleted', (tester) async {
          await openServer(tester);
          await tap(tester, add);
          expect(last('POST /api/pages')['name'], 'Photo with info overlay');
          expect(last('POST /api/pages')['layout'], 'photo_overlay');
          expect(server.calls.where((c) => c.startsWith('PUT')), isEmpty);
          expect(find.byType(PagePreview), findsOneWidget);
        });

        testWidgets('says what went wrong', (tester) async {
          overlay();
          await openServer(tester);
          server.failingOnce.add('GET /api/pages');
          await tap(tester, add);
          expect(find.text('Not added: it broke'), findsOneWidget);
          expect(add, findsOneWidget);
        });

        testWidgets('starts as the pictures looked until now', (tester) async {
          overlay();
          server.frames.single.addAll({
            'show_weather': true,
            'weather_lat': 25.05,
            'weather_lon': 121.53,
          });
          await openServer(tester);
          // Still there to be changed
          expect(find.text('Picture style'), findsOneWidget);
          await tap(tester, add);
          await tap(tester, find.text('Use for frame'));
          final spots = last(call)['page_spots'] as Map;
          expect(spots['d'], {'widget': 'none'});
          expect(
            ((spots['w'] as Map)['settings'] as Map)['place'],
            containsPair('lat', 25.05),
          );
        });

        testWidgets('has the albums marked meanwhile', (tester) async {
          overlay();
          await openServer(tester);
          final gate = Completer<void>();
          server.gates['GET /api/pages'] = gate.future;
          await tester.tap(add);
          await tester.pump();
          await tester.tap(find.widgetWithText(FilterChip, 'Family'));
          await tester.pump();
          server.gates.clear();
          gate.complete();
          await tester.pumpAndSettle();
          await tap(tester, find.text('Use for frame'));
          final spots = last(call)['page_spots'] as Map;
          expect(
            ((spots['p'] as Map)['settings'] as Map)['photos'],
            containsPair('album_ids', [2]),
          );
        });

        testWidgets('is not for photos the frame does not show', (
          tester,
        ) async {
          await openServer(tester);
          await tap(tester, find.text('Immich · Home'));
          await tap(tester, find.widgetWithText(ListTile, 'Gallery'));
          expect(add, findsNothing);
          expect(find.text('Collage'), findsNothing);
        });

        testWidgets('is next to the collages', (tester) async {
          await openServer(tester);
          final chip = find.widgetWithText(FilterChip, 'Collage');
          bool on() => tester.widget<FilterChip>(chip).selected;
          expect(on(), isFalse);
          await tap(tester, chip);
          expect(on(), isTrue);
          expect(last(call), containsPair('collage', true));
          expect(last(call), containsPair('source', 'immich'));
          server.failingOnce.add(call);
          await tap(tester, chip);
          expect(find.textContaining('Not changed:'), findsOneWidget);
          expect(on(), isTrue);
        });
      });

      testWidgets('which is set up before it is used', (tester) async {
        await openServer(tester);
        await tap(tester, find.text('Immich · Home'));
        await tap(tester, find.text('Page'));
        // As it would be there, without anything said to the server
        expect(find.byType(PagePreview), findsOneWidget);
        expect(find.textContaining('This frame shows Immich'), findsOneWidget);
        expect(server.calls.where((c) => c.startsWith('PUT')), isEmpty);
        await tap(tester, find.text('Use for frame'));
        final call = server.calls.lastIndexOf(
          'PUT /api/devices/4/schedules/00000001',
        );
        final body = server.bodies[call]! as Map;
        expect(body['source'], 'page');
        expect(body['page_id'], 3);
        // With the photos shown until now
        expect(
          (((body['page_spots'] as Map)['p'] as Map)['settings']
              as Map)['photos'],
          containsPair('source', 'immich'),
        );
        expect(find.text('Morning'), findsOneWidget);
        expect(find.byType(PagePreview), findsOneWidget);
      });

      group('set up in place', () {
        const call = 'PUT /api/devices/4/schedules/00000001';
        Finder row(String text) => find.widgetWithText(ListTile, text);
        Finder chip(String page) => find.widgetWithText(ChoiceChip, page);
        bool looked(WidgetTester tester, String page) =>
            tester.widget<ChoiceChip>(chip(page)).selected;
        Finder toggle(String widget) =>
            find.descendant(of: row(widget), matching: find.byType(Switch));
        bool on(WidgetTester tester, String widget) =>
            tester.widget<Switch>(toggle(widget)).value;
        List<Map> sent() => [
          for (final (i, c) in server.calls.indexed)
            if (c == call) server.bodies[i]! as Map,
        ];
        // A change that is refused has all of it read again
        Future<void> reload(WidgetTester tester) async {
          server.failingOnce.add(call);
          await tap(tester, find.text('Use for frame'));
        }

        const gallery = {
          'settings': {
            'photos': {'source': 'gallery'},
          },
        };
        void shows(int page, Map<int, Map<String, Object?>> setups) {
          server.frames.single
            ..['schedule_bindings'] = [
              {'schedule_id': '00000001', 'source': 'page', 'page_id': page},
            ]
            ..['page_setups'] = [
              for (final MapEntry(:key, :value) in setups.entries)
                {'schedule_id': '00000001', 'page_id': key, 'spots': value},
            ];
        }

        setUp(() {
          server.pages!.addAll([
            fakePage(
              5,
              'Evening',
              items: [
                ('p', 'cards', 'core/photo'),
                ('w', 'cards', 'core/weather'),
              ],
            ),
          ]);
          shows(3, {
            3: {'p': gallery},
          });
        });

        testWidgets('a widget is turned off and on at once', (tester) async {
          await openServer(tester);
          expect(find.byType(PagePreview), findsOneWidget);
          expect(find.text('Change'), findsNothing);
          // Shown before the server has it, and the last one wins
          final gate = Completer<void>();
          server.gates[call] = gate.future;
          await tester.ensureVisible(toggle('Photo'));
          await tester.pumpAndSettle();
          await tester.tap(toggle('Date'));
          await tester.pumpAndSettle();
          expect(on(tester, 'Date'), isFalse);
          await tester.tap(toggle('Photo'));
          await tester.pumpAndSettle();
          expect(on(tester, 'Photo'), isFalse);
          gate.complete();
          server.gates.clear();
          await tester.pumpAndSettle();
          expect(sent().last['page_id'], 3);
          expect(sent().last['page_spots'], {
            'p': {'widget': 'none'},
            'd': {'widget': 'none'},
          });
          // With the photos it had
          await tap(tester, toggle('Photo'));
          expect((sent().last['page_spots'] as Map)['p'], gallery);
          expect(find.byType(PageSetupScreen), findsNothing);
        });

        testWidgets('a change that failed is taken back', (tester) async {
          await openServer(tester);
          server.failingOnce.add(call);
          await tap(tester, toggle('Date'));
          expect(find.textContaining('Not changed:'), findsOneWidget);
          expect(on(tester, 'Date'), isTrue);
        });

        testWidgets('a widget is opened alone', (tester) async {
          shows(3, {
            3: {
              'd': {'widget': 'none'},
            },
          });
          await openServer(tester);
          expect(find.text('Photos: to be chosen'), findsOneWidget);
          await tap(tester, row('Photo'));
          expect(find.widgetWithText(AppBar, 'Photo'), findsOneWidget);
          // Back is where it was opened
          await tester.pageBack();
          await tester.pumpAndSettle();
          expect(find.byType(PageSetupScreen), findsNothing);
          await tap(tester, row('Photo'));
          await tap(tester, row('Photos'));
          await tap(tester, find.text('Done'));
          await tap(tester, find.text('Done'));
          expect(find.byType(PageSetupScreen), findsNothing);
          final spots = sent().single['page_spots'] as Map;
          expect(spots['d'], {'widget': 'none'});
          expect(spots['p'], contains('settings'));
        });

        testWidgets('what a widget needs is asked for before', (tester) async {
          shows(5, {
            5: {
              'p': gallery,
              'w': {'widget': 'none'},
            },
          });
          await openServer(tester);
          await tap(tester, toggle('Weather'));
          expect(find.widgetWithText(AppBar, 'Weather'), findsOneWidget);
          expect(find.text('Needed for this widget'), findsOneWidget);
          expect(
            tester
                .widget<TextButton>(find.widgetWithText(TextButton, 'Done'))
                .enabled,
            isFalse,
          );
          await tester.pageBack();
          await tester.pumpAndSettle();
          expect(on(tester, 'Weather'), isFalse);
          expect(sent(), isEmpty);
        });

        testWidgets('goes on to what else is missing', (tester) async {
          shows(5, {5: const {}});
          await openServer(tester);
          await tap(tester, row('Photo'));
          await tap(tester, row('Photos'));
          await tap(tester, find.text('Done'));
          await tap(tester, find.text('Next'));
          expect(find.widgetWithText(AppBar, 'Weather'), findsOneWidget);
          await tap(tester, find.text('Show on this frame'));
          await tap(tester, find.text('Done'));
          expect(find.byType(PageSetupScreen), findsNothing);
          expect(sent().single['page_spots'], {
            'p': isA<Map<String, Object?>>(),
            'w': {'widget': 'none'},
          });
        });

        testWidgets('without the style of other photos', (tester) async {
          await openServer(tester);
          expect(find.text('Shown by this frame'), findsOneWidget);
          expect(find.text('Picture style'), findsNothing);
        });

        testWidgets('the preview is as large however far it is scrolled', (
          tester,
        ) async {
          await openServer(tester);
          tester.view.physicalSize =
              const Size(402, 874) * tester.view.devicePixelRatio;
          await tester.pumpAndSettle();
          final preview = find.byType(PagePreview);
          // With the frame's own picture above
          await tester.drag(preview, const Offset(0, 400));
          await tester.pumpAndSettle();
          final before = tester.getRect(preview);
          expect(before.top, greaterThan(400));
          expect(before.height, greaterThan(150));
          // Also by dragging the picture itself
          await tester.drag(preview, const Offset(0, -400));
          await tester.pumpAndSettle();
          final after = tester.getRect(preview);
          expect(after.size, before.size);
          expect(after.top, lessThan(before.top));
          // It stays above what can be changed on it
          await tester.drag(row('Date'), const Offset(0, -150));
          await tester.pumpAndSettle();
          expect(tester.getRect(preview).top, after.top);
          // And its widgets can be tapped
          await tap(tester, find.bySemanticsLabel('Edit Photo'));
          expect(find.byType(WidgetSettingsFields), findsOneWidget);
        });

        testWidgets('a photo is shown in its place on the page', (
          tester,
        ) async {
          await openServer(tester);
          await tap(tester, row('Photo'));
          // Those it can have, of its source only
          expect(photo(11), findsOneWidget);
          expect(photo(13), findsOneWidget);
          expect(photo(12), findsNothing);
          await tap(tester, photo(11));
          expect(find.text('Kyoto'), findsOneWidget);
          // Framed as any photo, with the rest of the page
          expect(
            find.descendant(
              of: find.byType(FramePicture),
              matching: find.byType(PagePreview),
            ),
            findsOneWidget,
          );
          final asked = server.bodies.last as Map;
          expect((asked['image_id'], asked['item']), (11, 'p'));
          expect((asked['page'] as Map)['items'], hasLength(greaterThan(1)));
          await tap(tester, find.text('Show on frame'));
          expect(server.calls.last, 'POST /api/devices/4/push');
          expect(server.bodies.last, {
            'image_id': 11,
            'page_id': 3,
            'schedule_id': '00000001',
            'item': 'p',
          });
          expect(find.text('The frame shows the new picture'), findsOneWidget);
          // Nothing else was changed, and one can be picked again
          expect(sent(), isEmpty);
          expect(find.byType(PageSetupScreen), findsOneWidget);
        });

        testWidgets('a photo of another source goes on the page too', (
          tester,
        ) async {
          const preview = 'POST /api/devices/4/push/preview';
          List<Object?> asked() => [
            for (final (i, c) in server.calls.indexed)
              if (c == preview) server.bodies[i],
          ];
          final framed = find.descendant(
            of: find.byWidgetPredicate((w) => w is PhotoView),
            matching: find.byType(FramePicture),
          );
          await openServer(tester);
          await tap(tester, find.text('Page').first);
          await tap(tester, find.widgetWithText(ListTile, 'Gallery').last);
          await tap(tester, photo(11));
          // The one drawn before, and then as it is now
          expect(asked(), [
            {'image_id': 11, 'schedule_id': '00000001', 'fresh': false},
            {'image_id': 11, 'schedule_id': '00000001', 'fresh': true},
          ]);
          expect(find.text('On its page “Morning”'), findsOneWidget);
          expect(tester.widget<FramePicture>(framed).image, isA<MemoryImage>());
          await tap(tester, find.text('Show on frame'));
          expect(server.bodies.last, {
            'image_id': 11,
            'schedule_id': '00000001',
          });

          // By itself if there is no place for it, or on an older server
          await tester.pump(const Duration(seconds: 5));
          server.pushPreview = (_) => {'page': ''};
          await tap(tester, photo(11));
          expect(find.textContaining('page'), findsNothing);
          expect(
            tester.widget<FramePicture>(framed).image,
            isNot(isA<MemoryImage>()),
          );
          await tap(tester, find.byType(CloseButton));
          server.failingOnce.add(preview);
          await tap(tester, photo(11));
          expect(find.textContaining('page'), findsNothing);
          expect(find.text('Show on frame'), findsOneWidget);
        });

        testWidgets('a photo is by itself on a schedule of another server', (
          tester,
        ) async {
          final elsewhere = {
            ...schedule('00000001', '0 8 *'),
            'source': 'storage',
            'url': '',
          };
          frame.config['rotate_schedules'] = [elsewhere];
          server.frameConfig = {
            'rotate_schedules': [elsewhere],
          };
          // The server knows best
          server.pushPreview = (asked) => {'page': ''};
          await openServer(tester);
          await tap(tester, find.text('Browse your server'));
          await tap(tester, photo(11));
          expect(find.textContaining('page'), findsNothing);
          await tap(tester, find.text('Show on frame'));
          expect(server.calls, contains('POST /api/devices/4/push/preview'));
          expect(server.bodies.last, {
            'image_id': 11,
            'schedule_id': '00000001',
          });
        });

        testWidgets('a photo goes on the page of a frame not heard from yet', (
          tester,
        ) async {
          frame.config.remove('rotate_schedules');
          server
            ..frameConfig = {}
            ..frames.single['source'] = 'page'
            ..frames.single['schedule_bindings'] = <Object?>[];
          await openServer(tester);
          final browse = find.text('Browse your server');
          if (browse.evaluate().isNotEmpty) await tap(tester, browse);
          await tap(tester, photo(11));
          expect(find.text('On its page “Morning”'), findsOneWidget);
          final asked = server.bodies.last! as Map;
          await tap(tester, find.text('Show on frame'));
          expect(server.bodies.last, {...asked}..remove('fresh'));
        });

        testWidgets('a photo is shown with what was changed first', (
          tester,
        ) async {
          shows(3, {
            3: {
              'p': {
                'settings': {
                  'photos': {
                    'source': 'gallery',
                    'album_ids': [1],
                  },
                },
              },
            },
          });
          await openServer(tester);
          await tap(tester, row('Photo'));
          expect(photo(13), findsNothing); // In another album
          await tap(tester, row('Photos'));
          await tap(tester, find.text('All photos'));
          await tap(tester, find.text('Done'));
          expect(photo(13), findsOneWidget);
          await tap(tester, photo(13));
          // The frame keeps what it has, so the photo isn't sent either
          server.failingOnce.add(call);
          await tap(tester, find.text('Show on frame'));
          expect(find.textContaining('Not changed:'), findsOneWidget);
          expect(server.calls, isNot(contains('POST /api/devices/4/push')));

          // Still to be saved: asked for before it is given up, and sent when
          // tried again
          await tester.pageBack();
          await tester.pumpAndSettle();
          expect(find.text('Discard your changes?'), findsOneWidget);
          await tap(tester, find.text('Cancel'));
          await tester.pump(const Duration(seconds: 5)); // The message is gone
          await tap(tester, photo(13));
          await tap(tester, find.text('Show on frame'));
          expect(
            server.calls.indexOf('POST /api/devices/4/push'),
            greaterThan(server.calls.lastIndexOf(call)),
          );
          // Saved already: nothing to discard
          await tester.pageBack();
          await tester.pumpAndSettle();
          expect(find.byType(PageSetupScreen), findsNothing);
        });

        testWidgets('a photo shown where there was none turns that on', (
          tester,
        ) async {
          shows(3, {
            3: {
              'p': {'widget': 'none'},
            },
          });
          await openServer(tester);
          await tap(tester, row('Photo'));
          await tap(tester, photo(11));
          await tap(tester, find.text('Show on frame'));
          expect((sent().single['page_spots'] as Map)['p'], gallery);
          expect(
            server.calls.indexOf('POST /api/devices/4/push'),
            greaterThan(server.calls.indexOf(call)),
          );
          // Saved: another one is only shown
          await tester.pump(const Duration(seconds: 5));
          await tap(tester, photo(13));
          await tap(tester, find.text('Show on frame'));
          expect(sent(), hasLength(1));
        });

        testWidgets('a photo waits for its own change only', (tester) async {
          await openServer(tester);
          final gate = Completer<void>();
          server.gates[call] = gate.future;
          server.failingOnce.add(call);
          await tap(tester, toggle('Date')); // Fails once it gets there
          await tap(tester, toggle('Date'));
          await tap(tester, row('Photo'));
          await tap(tester, photo(11));
          await tap(tester, find.text('Show on frame'));
          expect(server.calls, isNot(contains('POST /api/devices/4/push')));
          server.gates.clear();
          gate.complete();
          await tester.pumpAndSettle();
          expect(server.calls, contains('POST /api/devices/4/push'));
        });

        testWidgets('a page not shown yet has no photos to show now', (
          tester,
        ) async {
          await openServer(tester);
          await tap(tester, chip('Evening'));
          await tap(tester, row('Photo'));
          expect(find.byType(PageSetupScreen), findsOneWidget);
          expect(photo(11), findsNothing);
        });

        testWidgets('a page without settings opens as it is shown', (
          tester,
        ) async {
          shows(5, const {});
          await openServer(tester);
          expect(on(tester, 'Weather'), isTrue);
          await tap(tester, row('Weather'));
          expect(find.text('Needed for this widget'), findsOneWidget);
        });

        testWidgets('another page is looked at, and then used', (tester) async {
          const weather = {'widget': 'none'};
          shows(3, {
            3: {'p': gallery},
            5: {'p': gallery, 'w': weather},
          });
          await openServer(tester);
          expect(looked(tester, 'Morning'), isTrue);
          expect(find.text('Shown by this frame'), findsOneWidget);
          expect(find.text('Use for frame'), findsNothing);

          await tap(tester, chip('Evening'));
          expect(looked(tester, 'Morning'), isFalse);
          expect(looked(tester, 'Evening'), isTrue);
          expect(on(tester, 'Weather'), isFalse); // As it had it
          expect(find.text('This frame shows Morning'), findsOneWidget);
          // And back
          await tap(tester, chip('Morning'));
          expect(find.text('Use for frame'), findsNothing);
          expect(on(tester, 'Date'), isTrue);
          expect(sent(), isEmpty);

          await tap(tester, chip('Evening'));
          await tap(tester, find.text('Use for frame'));
          expect(find.byType(PageSetupScreen), findsNothing);
          expect(sent().single['page_id'], 5);
          expect(sent().single['page_spots'], {'p': gallery, 'w': weather});
          expect(looked(tester, 'Evening'), isTrue);
          expect(find.text('Shown by this frame'), findsOneWidget);
          expect(find.text('Use for frame'), findsNothing);
          // The one shown is first
          expect(
            tester.getTopLeft(chip('Evening')).dx,
            lessThan(tester.getTopLeft(chip('Morning')).dx),
          );
        });

        testWidgets('another page starts with what is on this one', (
          tester,
        ) async {
          const weather = {
            'settings': {
              'place': {'lat': 25.05, 'lon': 121.53, 'name': 'Taipei'},
            },
          };
          server.pages = [
            ...?server.pages,
            fakePage(
              6,
              'Noon',
              items: [
                ('p2', 'cards', 'core/photo'),
                ('w2', 'cards', 'core/weather'),
              ],
            ),
          ];
          // The place of another page comes first in what is known of it
          shows(5, {
            1: {
              'x': {
                'settings': {
                  'place': {'lat': 51.5, 'lon': 0, 'name': 'London'},
                },
              },
            },
            5: {'p': gallery, 'w': weather},
          });
          await openServer(tester);
          await tap(tester, chip('Noon'));
          // Also when it is turned on only then
          await tap(tester, toggle('Weather'));
          await tap(tester, toggle('Weather'));
          await tap(tester, find.text('Use for frame'));
          expect(sent().single['page_spots'], {'p2': gallery, 'w2': weather});
        });

        testWidgets('a page looked at is changed before it is used', (
          tester,
        ) async {
          const photos = {
            'settings': {
              'photos': {'source': 'immich', 'connection_id': 3},
            },
          };
          shows(3, {
            3: {'p': photos},
          });
          await openServer(tester);
          await tap(tester, chip('Evening'));
          await tap(tester, toggle('Photo'));
          expect(on(tester, 'Photo'), isFalse);
          await tap(tester, toggle('Photo'));
          expect(sent(), isEmpty);
          // A change that needs a setting asks for it
          await tap(tester, toggle('Weather'));
          expect(find.text('Needed for this widget'), findsOneWidget);
          await tester.pageBack();
          await tester.pumpAndSettle();
          await tap(tester, find.text('Use for frame'));
          expect(sent().single['page_id'], 5);
          // With the photos of the page before
          expect(sent().single['page_spots'], {
            'p': photos,
            'w': {'widget': 'none'},
          });
        });

        testWidgets('what a page still lacks is asked for when used', (
          tester,
        ) async {
          shows(3, {3: const {}, 5: const {}});
          await openServer(tester);
          await tap(tester, chip('Evening'));
          await tap(tester, find.text('Use for frame'));
          expect(find.widgetWithText(AppBar, 'Photo'), findsOneWidget);
          expect(sent(), isEmpty);
          await tester.pageBack();
          await tester.pumpAndSettle();
          // Still looked at, and not used
          expect(looked(tester, 'Evening'), isTrue);
          expect(find.text('Use for frame'), findsOneWidget);
          expect(sent(), isEmpty);
        });

        testWidgets('one that could not be used is still looked at', (
          tester,
        ) async {
          shows(3, {
            3: {'p': gallery},
            5: {
              'p': gallery,
              'w': {'widget': 'none'},
            },
          });
          await openServer(tester);
          await tap(tester, chip('Evening'));
          server.failingOnce.add(call);
          await tap(tester, find.text('Use for frame'));
          expect(find.textContaining('Not changed:'), findsOneWidget);
          expect(looked(tester, 'Evening'), isTrue);
          expect(find.text('This frame shows Morning'), findsOneWidget);
          await tap(tester, find.text('Use for frame'));
          expect(find.text('Shown by this frame'), findsOneWidget);
        });

        testWidgets('a page deleted since leaves the others to choose', (
          tester,
        ) async {
          shows(9, {});
          await openServer(tester);
          expect(looked(tester, 'Morning'), isTrue);
          expect(find.text('This frame has no page yet'), findsOneWidget);
          expect(find.text('Use for frame'), findsOneWidget);
        });

        testWidgets('the page itself is edited', (tester) async {
          await openServer(tester);
          await tap(tester, row('Edit page'));
          await tester.enterText(find.byType(TextField).first, 'Breakfast');
          await tap(tester, find.text('Save'));
          expect(chip('Breakfast'), findsOneWidget);
        });

        testWidgets('one looked at goes when the frame shows other photos', (
          tester,
        ) async {
          await openServer(tester);
          await tap(tester, chip('Evening'));
          server.frames.single['schedule_bindings'] = [
            {'schedule_id': '00000001', 'source': 'gallery'},
          ];
          await reload(tester);
          expect(find.text('Gallery'), findsOneWidget);
          expect(find.text('Shown by this frame'), findsOneWidget);
          expect(find.text('Use for frame'), findsNothing);
        });

        testWidgets('one looked at goes when there are no pages left', (
          tester,
        ) async {
          await openServer(tester);
          await tap(tester, chip('Evening'));
          server.pages!.clear();
          await reload(tester);
          expect(
            find.text('No pages yet. Make one under Pages first.'),
            findsOneWidget,
          );
          expect(find.text('Use for frame'), findsNothing);
        });

        testWidgets('one looked at too, and it stays open', (tester) async {
          await openServer(tester);
          await tap(tester, chip('Evening'));
          await tap(tester, row('Edit page'));
          await tester.enterText(find.byType(TextField).first, 'Night');
          await tap(tester, find.text('Save'));
          expect(looked(tester, 'Night'), isTrue);
          expect(find.text('Use for frame'), findsOneWidget);
        });
      });
    });

    testWidgets('and not the page of another schedule', (tester) async {
      server.frameConfig = {
        'rotate_schedules': [
          schedule('00000001', '0 8 *'),
          schedule('00000002', '0 20 *'),
        ],
      };
      server.frames.single['schedule_bindings'] = [
        {'schedule_id': '00000001', 'source': 'gallery'},
        {'schedule_id': '00000002', 'source': 'page', 'page_id': 3},
      ];
      await openServer(tester);
      await tap(tester, find.text('At 8:00 AM · Gallery'));
      await tap(tester, find.widgetWithIcon(InkWell, Icons.expand_more));
      expect(find.text('Fractal'), findsOneWidget);
      expect(find.text('Page'), findsNothing);
      await tap(tester, find.widgetWithText(ListTile, 'Gallery'));
      await tester.ensureVisible(find.text('At 8:00 PM · Page'));
      await tester.pumpAndSettle();
      await tap(tester, find.text('At 8:00 PM · Page'));
      expect(find.text('Page'), findsOneWidget);
      expect(
        find.text('To set up pages here, update your PhotoFrame server.'),
        findsOneWidget,
      );
    });

    testWidgets('and web addresses are asked for', (tester) async {
      server.frames.single['image_urls'] = ['http://cam/a.jpg'];
      final field = find.widgetWithText(TextField, 'Addresses');
      List<Object?> sent() => [
        for (final (i, c) in server.calls.indexed)
          if (c == 'PUT /api/devices/4/schedules/00000001')
            (server.bodies[i]! as Map)['image_urls'],
      ];
      await openServer(tester);
      await tap(tester, find.text('Immich · Home'));
      await tap(tester, find.text('Web addresses'));
      await tap(tester, find.text('Use for frame'));
      // Those of the frame, to begin with
      expect(find.text('http://cam/a.jpg'), findsOneWidget);
      await tester.enterText(field, 'cam/b.jpg');
      await tester.pumpAndSettle();
      await tap(tester, find.text('Save'));
      expect(field, findsOneWidget);
      expect(sent(), isEmpty);
      await tester.enterText(field, 'http://cam/b.jpg\n\nhttps://cam/c.jpg ');
      await tester.pumpAndSettle();
      await tap(tester, find.text('Save'));
      expect(sent().single, ['http://cam/b.jpg', 'https://cam/c.jpg']);

      // Shown from then on, to be changed
      expect(find.text('http://cam/b.jpg\nhttps://cam/c.jpg'), findsOneWidget);
      await tap(tester, find.text('Change'));
      await tester.enterText(field, 'http://cam/d.jpg');
      await tester.pumpAndSettle();
      await tap(tester, find.text('Save'));
      expect(sent().last, ['http://cam/d.jpg']);
      expect(server.frames.single['image_urls'], ['http://cam/a.jpg']);
    });

    testWidgets('unless the server keeps them elsewhere', (tester) async {
      server.frames.single['schedule_bindings'] = [
        {'schedule_id': '00000001', 'source': 'url_proxy'},
      ];
      await openServer(tester);
      expect(find.textContaining('update your PhotoFrame'), findsOneWidget);
    });

    testWidgets('and AI generation asks what to make', (tester) async {
      server.makers = {'openai', 'google'};
      final field = find.widgetWithText(TextField, 'Prompt');
      Object? set() =>
          server.bodies[server.calls.lastIndexOf(
            'PUT /api/devices/4/schedules/00000001',
          )];
      List<String> writes() => [
        for (final c in server.calls)
          if (c.startsWith('PUT')) c,
      ];
      await openServer(tester);
      await tap(tester, find.widgetWithIcon(InkWell, Icons.expand_more));
      await tap(tester, find.text('AI generation'));
      await tap(tester, find.text('Use for frame'));
      // Without a description it isn't bound
      await tap(tester, find.text('Save'));
      expect(field, findsOneWidget);
      await tap(tester, find.text('Cancel'));
      expect(writes(), isEmpty);

      await tap(tester, find.text('Use for frame'));
      await tester.enterText(field, 'a fox');
      await tester.pumpAndSettle();
      await tap(tester, find.text('Save'));
      expect(writes(), ['PUT /api/devices/4/schedules/00000001']);
      expect(set(), containsPair('ai_provider', 'openai'));
      expect(set(), containsPair('ai_prompt', 'a fox'));

      // Shown from then on, to be changed
      expect(find.text('a fox'), findsOneWidget);
      await tap(tester, find.text('Change'));
      await tap(tester, find.text('Gemini'));
      await tap(tester, find.text('Save'));
      expect(set(), containsPair('ai_provider', 'google'));
      expect(set(), containsPair('ai_model', 'gemini-nano-banana-3'));
      expect(set(), containsPair('ai_prompt', 'a fox'));

      await tap(tester, find.text('Change'));
      await tap(tester, find.text('Woodblock print'));
      await tap(tester, find.text('Save'));
      expect(
        set(),
        containsPair('ai_prompt', examplePrompts['Woodblock print']),
      );
    });

    testWidgets('and AI generation says when the server has no key', (
      tester,
    ) async {
      server.frames.single['schedule_bindings'] = [
        {'schedule_id': '00000001', 'source': 'ai_generation'},
      ];
      await openServer(tester);
      await tap(tester, find.text('Describe the pictures'));
      expect(find.textContaining('needs an OpenAI or Google'), findsOneWidget);
    });

    group('has its albums marked', () {
      const albums = 'PUT /api/devices/4/schedules/00000001/albums';
      Finder chip(String name) => find.widgetWithText(FilterChip, name);
      bool marked(WidgetTester tester, String name) =>
          tester.widget<FilterChip>(chip(name)).selected;
      List<Object?> sent(String call) => [
        for (var i = 0; i < server.calls.length; i++)
          if (server.calls[i] == call) server.bodies[i],
      ];

      setUp(() {
        server
          ..albums = [
            for (final (id, name, account, year) in [
              (2, 'Family', 3, '2025'),
              (4, 'Pets', 3, '2026'),
              (6, 'Office', 7, '2024'),
            ])
              {
                'id': id,
                'name': name,
                'source': 'immich',
                'connection_id': account,
                'sync_enabled': true,
                'asset_count': 1,
                'newest_photo_at': '$year-01-01T00:00:00Z',
              },
          ]
          ..connections = [
            ...server.connections,
            {'id': 7, 'source': 'immich', 'name': 'Work'},
          ]
          ..photos = [
            for (final (id, album, day) in [
              (24, 8, '04'),
              (22, 4, '03'),
              (23, 2, '02'),
              (21, 2, '01'),
            ])
              {
                'id': id,
                'source': 'immich',
                'album': album,
                'connection_id': 3,
                // Synced the other way round
                'created_at': '2026-02-0${5 - int.parse(day)}T08:00:00Z',
                'photo_taken_at': '2026-01-${day}T08:00:00Z',
              },
          ]
          ..scheduleAlbums = {
            '00000001': [2, 6],
          };
      });

      testWidgets('and only their photos; a tap changes them', (tester) async {
        await openServer(tester);
        expect(find.text('This frame shows the marked albums'), findsOneWidget);
        expect(marked(tester, 'Family'), isTrue);
        expect(marked(tester, 'Pets'), isFalse);
        expect(marked(tester, 'All photos'), isFalse);
        expect(photo(21), findsOneWidget);
        expect(photo(22), findsNothing);
        expect(photo(24), findsNothing);
        // Those marked first, then the one with the latest photo
        List<double> places(List<String> names) => [
          for (final name in names) tester.getTopLeft(chip(name)).dx,
        ];
        void inOrder(List<String> names) =>
            expect(places(names), [...places(names)]..sort());
        inOrder(['All photos', 'Family', 'Pets']);

        await tap(tester, chip('Pets'));
        inOrder(['All photos', 'Pets', 'Family']);
        // With the one of another account, kept for when it returns to that
        expect(sent(albums), [
          {
            'source': 'immich',
            'album_ids': [6, 2, 4],
          },
        ]);
        // Newest first across them
        final left = [
          for (final id in [22, 23, 21]) tester.getTopLeft(photo(id)).dx,
        ];
        expect(left, [...left]..sort());
        expect(photo(24), findsNothing);

        await tap(tester, chip('Family'));
        await tap(tester, chip('Pets'));
        expect((sent(albums).last as Map)['album_ids'], [6]);
        expect(marked(tester, 'All photos'), isTrue);
        expect(photo(24), findsOneWidget);
        expect(find.text('Shown by this frame'), findsOneWidget);
      });

      testWidgets('one marked at the end of a long row stays in sight', (
        tester,
      ) async {
        server.albums = [
          ...server.albums,
          for (var i = 0; i < 12; i++)
            {...server.albums.first, 'id': 30 + i, 'name': 'Album $i'},
        ];
        await openServer(tester);
        await tester.scrollUntilVisible(
          chip('Album 9'),
          200,
          scrollable: find
              .byWidgetPredicate(
                (w) =>
                    w is Scrollable && w.axisDirection == AxisDirection.right,
              )
              .last,
        );
        await tap(tester, chip('Album 9'));
        expect(chip('Album 9').hitTestable(), findsOneWidget);
        expect(chip('All photos').hitTestable(), findsOneWidget);
      });

      testWidgets('as they were if the server refuses', (tester) async {
        server.failing.add(albums);
        await openServer(tester);
        await tap(tester, chip('Pets'));
        expect(find.text('Not changed: it broke'), findsOneWidget);
        expect(marked(tester, 'Pets'), isFalse);
        expect(photo(22), findsNothing);
        expect(photo(21), findsOneWidget);
      });

      testWidgets('as they were even if the server is gone by then', (
        tester,
      ) async {
        await openServer(tester);
        server.up = false;
        await tap(tester, chip('Pets'));
        expect(marked(tester, 'Pets'), isFalse);
        expect(marked(tester, 'Family'), isTrue);
        server.up = true;
        await tap(tester, chip('Pets'));
        expect((sent(albums).last as Map)['album_ids'], [6, 2, 4]);
      });

      testWidgets('and a failure is told after leaving, too', (tester) async {
        server.failing.add(albums);
        await openServer(tester);
        await tester.tap(chip('Pets'));
        await tap(tester, find.text('On frame'));
        expect(find.text('Not changed: it broke'), findsOneWidget);
      });

      testWidgets('and one that failed is not taken for done after another', (
        tester,
      ) async {
        server.scheduleAlbums = {};
        server.frameConfig = {
          'rotate_schedules': [
            schedule('00000001', '0 8 *'),
            schedule('00000002', '0 20 *'),
          ],
        };
        server.frames.single['schedule_bindings'] = [
          for (final id in ['00000001', '00000002'])
            {'schedule_id': id, 'source': 'immich', 'image_connection_id': 3},
        ];
        await openServer(tester);
        await tap(tester, find.text('At 8:00 AM · Immich · Home'));
        server.failingOnce.add(albums);
        final gate = Completer<void>();
        server.albumsGate = gate.future;
        await tap(tester, chip('Pets'));
        await tap(tester, find.text('At 8:00 PM · Immich · Home'));
        await tap(tester, chip('Family'));
        gate.complete();
        await tester.pumpAndSettle();
        expect(server.scheduleAlbums.keys, ['00000002']);
        expect(marked(tester, 'Family'), isTrue);
        await tap(tester, find.text('At 8:00 AM · Immich · Home'));
        expect(marked(tester, 'Pets'), isFalse);
        expect(marked(tester, 'All photos'), isTrue);
      });

      testWidgets('of its usual source, if one schedule goes by that', (
        tester,
      ) async {
        server
          ..frames.single.addAll({
            'source': 'immich',
            'image_connection_id': 3,
            'schedule_bindings': <Object?>[],
          })
          ..scheduleAlbums = {
            '': [4],
          };
        await openServer(tester);
        expect(marked(tester, 'Pets'), isTrue);
        await tap(tester, chip('Family'));
        expect(server.calls.where((c) => c.startsWith('PUT')), [
          'PUT /api/devices/4/albums',
        ]);
        expect(sent('PUT /api/devices/4/albums').single, {
          'source': 'immich',
          'album_ids': [4, 2],
        });
      });

      testWidgets('of one schedule, not of all that go by the usual ones', (
        tester,
      ) async {
        server
          ..frames.single.addAll({
            'source': 'immich',
            'image_connection_id': 3,
            'schedule_bindings': <Object?>[],
          })
          ..scheduleAlbums = {
            '': [4],
          }
          ..frameConfig = {
            'rotate_schedules': [
              schedule('00000001', '0 8 *'),
              schedule('00000002', '0 20 *'),
            ],
          };
        await openServer(tester);
        await tap(tester, find.textContaining('At 8:00 PM'));
        await tap(tester, chip('Family'));
        const own = 'PUT /api/devices/4/schedules/00000002';
        // It gets a source of its own for that, the same
        expect(server.calls.where((c) => c.startsWith('PUT')), [
          own,
          '$own/albums',
        ]);
        expect(sent(own).single, containsPair('image_connection_id', 3));
        expect((sent('$own/albums').single as Map)['album_ids'], [4, 2]);
        await tap(tester, chip('Pets'));
        expect(server.calls.where((c) => c == own), hasLength(1));
        await tap(tester, find.textContaining('At 8:00 AM'));
        expect(marked(tester, 'Pets'), isTrue);
        expect(marked(tester, 'Family'), isFalse);
      });

      testWidgets('and gets those marked with another source', (tester) async {
        server
          ..frames.single['schedule_bindings'] = [
            {'schedule_id': '00000001', 'source': 'gallery'},
          ]
          ..scheduleAlbums = {
            '00000001': [6],
          };
        await openServer(tester);
        await tap(tester, find.widgetWithIcon(InkWell, Icons.expand_more));
        await tap(tester, find.text('Immich · Home'));
        await tap(tester, chip('Pets'));
        // Looking changes nothing
        expect(server.calls.where((c) => c.startsWith('PUT')), isEmpty);
        expect(photo(22), findsOneWidget);
        expect(photo(21), findsNothing);
        await tap(tester, find.text('Use for frame'));
        expect(server.calls.where((c) => c.startsWith('PUT')), [
          'PUT /api/devices/4/schedules/00000001',
          albums,
        ]);
        expect((sent(albums).single as Map)['album_ids'], [6, 4]);
        expect(marked(tester, 'Pets'), isTrue);
      });

      Future<void> choose(WidgetTester tester, String source) async {
        await tap(tester, find.widgetWithIcon(InkWell, Icons.expand_more));
        await tap(tester, find.widgetWithText(ListTile, source));
      }

      testWidgets('and the last ones are marked when it returns to a source', (
        tester,
      ) async {
        await openServer(tester);
        await choose(tester, 'Gallery');
        expect(marked(tester, 'All photos'), isTrue);
        await tap(tester, find.text('Use for frame'));
        await choose(tester, 'Immich · Home');
        expect(marked(tester, 'Family'), isTrue);
        expect(marked(tester, 'All photos'), isFalse);
        // Nor are other photos shown than it would get
        expect(photo(21), findsOneWidget);
        expect(photo(22), findsNothing);
        await tap(tester, find.text('Use for frame'));
        expect(server.scheduleAlbums['00000001'], unorderedEquals([2, 6]));
        expect(marked(tester, 'Family'), isTrue);
      });

      testWidgets('and all photos can be chosen in their place', (
        tester,
      ) async {
        await openServer(tester);
        await choose(tester, 'Gallery');
        await tap(tester, find.text('Use for frame'));
        await choose(tester, 'Immich · Home');
        await tap(tester, chip('All photos'));
        expect(photo(22), findsOneWidget);
        await tap(tester, find.text('Use for frame'));
        // The one of another account stays
        expect((sent(albums).last as Map)['album_ids'], [6]);
        expect(marked(tester, 'All photos'), isTrue);
      });

      group('and by its usual source, every account of it', () {
        setUp(() {
          server
            ..frames.single.addAll({
              'source': 'immich',
              'image_connection_id': null,
              'schedule_bindings': <Object?>[],
            })
            ..scheduleAlbums = {
              '': [2, 6],
            };
        });

        testWidgets('one account starts with its usual albums', (tester) async {
          await openServer(tester);
          await choose(tester, 'Immich · Home');
          expect(marked(tester, 'Family'), isTrue);
          await tap(tester, find.text('Use for frame'));
          expect((sent(albums).single as Map)['album_ids'], contains(2));
          expect(marked(tester, 'Family'), isTrue);
        });

        testWidgets('or with all photos if that is chosen', (tester) async {
          await openServer(tester);
          await choose(tester, 'Immich · Home');
          await tap(tester, chip('All photos'));
          await tap(tester, find.text('Use for frame'));
          expect(server.scheduleAlbums['00000001'], isNot(contains(2)));
          expect(marked(tester, 'All photos'), isTrue);
        });

        testWidgets('and one with albums of its own keeps the others', (
          tester,
        ) async {
          server
            ..frames.single['image_connection_id'] = 3
            ..frameConfig = {
              'rotate_schedules': [
                schedule('00000001', '0 8 *'),
                schedule('00000002', '0 20 *'),
              ],
            };
          await openServer(tester);
          await tap(tester, find.textContaining('At 8:00 AM'));
          await tap(tester, chip('Pets'));
          await choose(tester, 'Immich · Work');
          expect(marked(tester, 'All photos'), isFalse);
        });
      });
    });

    testWidgets('and none is taken for it when it shows other pictures', (
      tester,
    ) async {
      server.frameConfig = {
        'rotate_schedules': [
          {...schedule('00000001', '0 8 *'), 'source': 'storage', 'url': ''},
        ],
      };
      await openServer(tester);
      expect(find.textContaining("frame's own storage"), findsOneWidget);
      expect(find.text('Gallery'), findsNothing);
      expect(find.text('All photos'), findsNothing);
      expect(find.text('Add photos'), findsNothing);
      expect(photo(11), findsNothing);
      await tap(tester, find.text('Browse your server'));
      expect(find.textContaining("frame's own storage"), findsOneWidget);
      expect(find.textContaining('Use for'), findsNothing);
      expect(photo(11), findsOneWidget);
    });

    testWidgets('and one of its storage can be turned to the server', (
      tester,
    ) async {
      final storage = {
        ...schedule('00000001', '0 8 *'),
        'source': 'storage',
        'url': '',
      };
      frame.config['rotate_schedules'] = [storage];
      server
        ..frames.single['schedule_bindings'] = <Object?>[]
        ..frameConfig = {
          'rotate_schedules': [storage],
        }
        ..frameUrls = [url];
      // The test font is wide
      tester.platformDispatcher.textScaleFactorTestValue = 0.6;
      addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
      await openServer(tester);
      await tap(tester, find.text('Use my server instead'));
      expect(find.text('Source'), findsOneWidget);
      expect(server.calls.where((c) => c.startsWith('PUT')), isEmpty);
      await tap(tester, find.text('Save'));
      final sent = (frame.patches.last['rotate_schedules'] as List).single;
      expect(sent, containsPair('source', 'url'));
      expect(sent, containsPair('url', url));
      expect(server.calls, contains('PUT /api/devices/4/schedules/00000001'));
      expect(find.text('Shown by this frame'), findsOneWidget);
      expect(photo(11), findsOneWidget);
    });

    testWidgets('and knows of a schedule added in the settings meanwhile', (
      tester,
    ) async {
      final active = ValueNotifier(true);
      final provider = ServerProvider(
        client: server.client,
        now: () => server.now,
      );
      await provider.connect('nas.local', 'admin', 'pw');
      frame.config['rotate_schedules'] = [schedule('00000001', '0 8 *')];
      frames = await connectedProvider(frame);
      await pumpScreen(
        tester,
        frames,
        ValueListenableBuilder(
          valueListenable: active,
          builder: (_, active, _) => GalleryScreen(active: active),
        ),
        server: provider,
      );
      await tap(tester, find.text('Server'));
      expect(find.text('Shown by this frame'), findsOneWidget);

      active.value = false;
      await tester.pumpAndSettle();
      await frames.updateConfig({
        'rotate_schedules': [schedule('00000002', '0 20 *')],
      });
      active.value = true;
      await tester.pumpAndSettle();
      expect(find.text('This frame shows Immich · Home'), findsNothing);
      await tap(tester, find.widgetWithIcon(InkWell, Icons.expand_more));
      await tap(tester, find.text('Immich · Home'));
      await tap(tester, find.text('Use for frame'));
      // The server reads the schedule first, which it doesn't know yet
      expect(server.calls.where((c) => !c.startsWith('GET')).skip(1), [
        'POST /api/devices/4/refresh',
        'PUT /api/devices/4/schedules/00000002',
        'PUT /api/devices/4/schedules/00000002/albums',
      ]);
    });

    testWidgets('and firmware without schedules is told by its URL', (
      tester,
    ) async {
      server.frameConfig = {'rotation_mode': 'url', 'image_url': url};
      await openServer(tester);
      expect(find.text('Shown by this frame'), findsOneWidget);
      await tap(tester, find.widgetWithIcon(InkWell, Icons.expand_more));
      await tap(tester, find.text('Immich · Home'));
      expect(find.text('This frame shows Gallery'), findsOneWidget);
      expect(find.text('Use for frame'), findsNothing);
    });
  });

  test('older firmware has its token in the URL', () {
    const at = 'http://nas.local:9607/image';
    for (final url in [at, '$at?token=abc.d-e', '$at/immich?token=abc']) {
      expect(isServerImageUrl(url, at, {}), isTrue, reason: url);
    }
    for (final url in [
      '$at?x=1',
      '$at/a/b',
      '${at}s',
      'http://x/image?token=a',
    ]) {
      expect(isServerImageUrl(url, at, {}), isFalse, reason: url);
    }
  });

  testWidgets('a photo that did not load is not kept', (tester) async {
    await openServer(tester);
    expect(find.byIcon(Icons.image_not_supported_outlined), findsWidgets);
    expect(
      imageLoads.removed,
      contains('http://nas.local:9607/api/gallery/thumbnail/11'),
    );
  });

  testWidgets('loads more on the way down, each photo once', (tester) async {
    server.photos = [
      for (var i = 0; i < 150; i++) {'id': 2000 + i, 'source': 'gallery'},
    ];
    await openServer(tester);
    // Shifts the next page by one
    server.photos = [
      {'id': 5000, 'source': 'gallery'},
      ...server.photos,
    ];
    await tester.scrollUntilVisible(
      photo(2149),
      600,
      scrollable: find
          .descendant(
            of: find.byType(CustomScrollView),
            matching: find.byType(Scrollable),
          )
          .first,
    );
    expect(tester.takeException(), isNull);
    expect(photo(2149), findsOneWidget);
  });

  testWidgets('shows a photo on the frame through the server', (tester) async {
    await openServer(tester);
    await tap(tester, photo(11));
    expect(find.text('Kyoto'), findsOneWidget);
    await tap(tester, find.text('Show on frame'));
    expect(server.calls.last, 'POST /api/devices/4/push');
    expect(server.bodies.last, {'image_id': 11});
    expect(find.text('The frame shows the new picture'), findsOneWidget);
  });

  testWidgets('a photo is laid out as the frame would show it', (tester) async {
    FramePicture shown() => tester.widget(
      find.descendant(
        of: find.byWidgetPredicate((w) => w is PhotoView),
        matching: find.byType(FramePicture),
      ),
    );
    frame.config['display_orientation'] = 'portrait';
    await openServer(tester);
    await tap(tester, photo(11));
    expect(shown().shape, closeTo(480 / 800, 0.01));
    expect(shown().around, isNull);
    expect(shown().keepFaces, isTrue);
    await tap(tester, find.byType(CloseButton));

    await frames.updateProcessing({
      ...frames.processingSettings!,
      'scaleMode': 'fit',
      'backgroundColor': 'black',
    });
    await tap(tester, photo(11));
    expect(shown().around, Colors.black);
  });

  testWidgets('wakes a sleeping frame before showing a photo on it', (
    tester,
  ) async {
    final ble = FakeBle()..onPress = (_) => frame.unreachable = false;
    UniversalBle.setInstance(ble);
    frame.systemInfo.addAll(fakeRadioInfo);
    await openServer(tester);
    frame.unreachable = true;
    server.calls.clear();
    await tap(tester, photo(11));
    await tester.tap(find.text('Show on frame'));
    for (var i = 0; i < 10; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
    await tester.pumpAndSettle();
    expect(ble.calls, contains('withResponse 1'));
    expect(server.calls, ['GET /api/devices', 'POST /api/devices/4/push']);
    expect(find.text('The frame shows the new picture'), findsOneWidget);
  });

  testWidgets('shows nothing on a frame left meanwhile', (tester) async {
    final gate = Completer<void>();
    await open(tester);
    await tap(tester, find.text('Server'));
    server.calls.clear();
    await tap(tester, photo(11));
    frame.gate = gate.future;
    await tester.tap(find.text('Show on frame'));
    await tester.pump();
    await tap(tester, find.byIcon(Icons.arrow_back));
    // As the list of frames does on return
    frames.disconnect();
    // The next frame's
    ScaffoldMessenger.of(tester.element(find.text(routeMarker('/devices'))))
      ..removeCurrentSnackBar()
      ..showSnackBar(const SnackBar(content: Text('another frame')));
    await tester.pump(const Duration(seconds: 1));
    gate.complete();
    await tester.pump();
    await tester.pump(const Duration(seconds: 1));
    expect(find.text('another frame'), findsOneWidget);
    await tester.pumpAndSettle();
    expect(server.calls, isEmpty);
    expect(find.text('The frame shows the new picture'), findsNothing);
  });

  testWidgets('goes back to all photos when the album is gone', (tester) async {
    await openServer(tester);
    await tap(tester, find.text('Trips'));
    expect(photo(13), findsNothing);
    server.albums = [];
    server.photos = [
      {'id': 13, 'source': 'gallery'},
    ];
    // Once for the frame's picture, scrolled away, and once to refresh
    for (var i = 0; i < 2; i++) {
      await tester.fling(photo(11), const Offset(0, 400), 1000);
      await tester.pumpAndSettle();
    }
    expect(find.text('All photos'), findsOneWidget);
    expect(find.text('Trips'), findsNothing);
    expect(photo(13), findsOneWidget);
  });

  testWidgets('goes on past a page it has already', (tester) async {
    server.photos = [
      for (var i = 0; i < 80; i++) {'id': 2000 + i, 'source': 'gallery'},
    ];
    await openServer(tester);
    server.photos = [
      for (var i = 0; i < 60; i++) {'id': 5000 + i, 'source': 'gallery'},
      ...server.photos,
    ];
    await tester.scrollUntilVisible(
      photo(2079),
      600,
      scrollable: find
          .descendant(
            of: find.byType(CustomScrollView),
            matching: find.byType(Scrollable),
          )
          .first,
    );
    expect(photo(2079), findsOneWidget);
  });

  testWidgets('drops the albums and photos of the last server', (tester) async {
    final provider = await openServer(tester);
    final gate = Completer<void>();
    server.photosGate = gate.future;
    await tester.tap(find.text('Trips'));
    await tester.pump();
    server.tokens.clear();
    await expectLater(provider.frames(), throwsA(anything));
    await tester.pumpAndSettle();
    gate.complete();
    await tester.pumpAndSettle();
    expect(find.text('Your login to the server has ended.'), findsOneWidget);
    server.albums = [];
    await provider.connect('nas.local', 'admin', 'pw');
    await tester.pumpAndSettle();
    expect(find.text('Trips'), findsNothing);
    expect(photo(11), findsOneWidget);
  });

  testWidgets('offers to add a frame the server does not know', (tester) async {
    server.frames = [];
    await openServer(tester);
    await tap(tester, photo(11));
    await tap(tester, find.text('Show on frame'));
    expect(find.textContaining('not on your PhotoFrame server'), findsOne);
    await tap(tester, find.text('Add it'));
    expect(find.byType(ServerScreen), findsOneWidget);
  });

  testWidgets('uploads to the album shown, and says what failed', (
    tester,
  ) async {
    XFile file(String name) =>
        XFile.fromData(Uint8List.fromList([1, 2]), name: name, path: name);
    ImagePickerPlatform.instance = FakeImagePicker(null)
      ..several = [file('a.jpg'), file('b.heic')];
    server.uploadsLeft = 1;
    await openServer(tester);
    await tap(tester, find.text('Trips'));
    await tap(tester, find.text('Add photos'));
    await tap(tester, find.text('Choose photos'));
    final sent = server.bodies.whereType<String>().first;
    expect(sent, contains('name="album_id"\r\n\r\n1\r\n'));
    expect(sent, contains('filename="a.jpg"'));
    expect(
      find.text('Uploaded 1 of 2: uploaded file is not a supported image'),
      findsOneWidget,
    );
    expect(find.text('Add photos'), findsOneWidget);
  });

  testWidgets('moves and deletes its own photos only', (tester) async {
    server.connections = [
      {'id': 3, 'source': 'immich', 'name': 'Home'},
    ];
    await openServer(tester);
    await tap(tester, find.text('Gallery').last);
    await tap(tester, find.text('Immich · Home'));
    await tap(tester, photo(12));
    expect(find.byTooltip('Delete from the server'), findsNothing);
    await tap(tester, find.byType(CloseButton));

    await tap(tester, find.text('Immich · Home'));
    await tap(tester, find.widgetWithText(ListTile, 'Gallery'));
    await tap(tester, photo(11));
    await tap(tester, find.byTooltip('Move to an album'));
    await tap(tester, find.widgetWithText(ListTile, 'Trips'));
    expect(server.calls, contains('PUT /api/gallery/photos/11/album'));
    expect(server.bodies, contains(equals({'album_id': 1})));

    await tap(tester, photo(11));
    await tap(tester, find.byTooltip('Delete from the server'));
    await tap(tester, find.widgetWithText(FilledButton, 'Delete'));
    expect(server.calls, contains('DELETE /api/gallery/photos/11'));
    expect(photo(11), findsNothing);
  });

  group('selecting its own photos', () {
    Future<void> select(WidgetTester tester) async {
      server
        ..connections = []
        ..photos = [
          for (var id = 11; id < 15; id++) {'id': id, 'source': 'gallery'},
        ];
      await openServer(tester);
      await tester.longPress(photo(11));
      await tester.pumpAndSettle();
      expect(find.text('1 selected'), findsOneWidget);
      expect(find.text('Add photos'), findsNothing);
      await tap(tester, photo(12));
      expect(find.text('2 selected'), findsOneWidget);
    }

    Object? sent(String call) => server.bodies[server.calls.indexOf(call)];

    testWidgets('moves them together', (tester) async {
      await select(tester);
      await tap(tester, find.byTooltip('Move selected'));
      await tap(tester, find.widgetWithText(ListTile, 'Trips'));
      expect(sent('PUT /api/gallery/photos/album'), {
        'ids': [11, 12],
        'album_id': 1,
      });
      expect(find.textContaining('selected'), findsNothing);
    });

    testWidgets('deletes them together after asking', (tester) async {
      await select(tester);
      await tap(tester, find.byTooltip('Select all'));
      await tap(tester, find.byTooltip('Delete selected'));
      expect(find.text('Delete 4 photos?'), findsOneWidget);
      await tap(tester, find.widgetWithText(FilledButton, 'Delete'));
      expect(sent('POST /api/gallery/photos/delete'), {
        'ids': [11, 12, 13, 14],
      });
      expect(photo(11), findsNothing);
      expect(find.textContaining('selected'), findsNothing);
    });

    testWidgets('waits for the server before anything else', (tester) async {
      final gate = Completer<void>();
      server.deleteGate = gate.future;
      await select(tester);
      await tap(tester, find.byTooltip('Delete selected'));
      await tester.tap(find.widgetWithText(FilledButton, 'Delete'));
      await tester.pump();
      await tester.pump(const Duration(seconds: 1));
      final delete = find.widgetWithIcon(IconButton, Icons.delete_outline);
      expect(tester.widget<IconButton>(delete).onPressed, isNull);
      await tester.tap(photo(13));
      await tester.pump(const Duration(milliseconds: 300));
      expect(find.text('2 selected'), findsOneWidget);
      gate.complete();
      await tester.pumpAndSettle();
      expect(find.textContaining('selected'), findsNothing);
    });

    testWidgets('one by one on an older server', (tester) async {
      server.photoBatches = false;
      await select(tester);
      await tap(tester, find.byTooltip('Delete selected'));
      await tap(tester, find.widgetWithText(FilledButton, 'Delete'));
      expect(
        server.calls,
        containsAllInOrder([
          'DELETE /api/gallery/photos/11',
          'DELETE /api/gallery/photos/12',
        ]),
      );
      expect(photo(12), findsNothing);
      expect(photo(13), findsOneWidget);
    });

    testWidgets('keeps them selected when the server refuses', (tester) async {
      server.failing.add('POST /api/gallery/photos/delete');
      await select(tester);
      await tap(tester, find.byTooltip('Delete selected'));
      await tap(tester, find.widgetWithText(FilledButton, 'Delete'));
      expect(
        find.text('Could not delete the photos: it broke'),
        findsOneWidget,
      );
      expect(find.text('2 selected'), findsOneWidget);
    });

    testWidgets('keeps only those an older server has left', (tester) async {
      server
        ..photoBatches = false
        ..failing.add('DELETE /api/gallery/photos/12');
      await select(tester);
      await tap(tester, find.byTooltip('Delete selected'));
      await tap(tester, find.widgetWithText(FilledButton, 'Delete'));
      expect(photo(11), findsNothing);
      expect(find.text('1 selected'), findsOneWidget);
    });

    testWidgets('ends when the album looked at is gone', (tester) async {
      await openServer(tester);
      await tap(tester, find.text('Trips'));
      await tester.longPress(photo(11));
      await tester.pumpAndSettle();
      expect(find.text('1 selected'), findsOneWidget);
      server.albums = [];
      // Once for the frame's picture, scrolled away, and once to refresh
      for (var i = 0; i < 2; i++) {
        await tester.fling(photo(11), const Offset(0, 400), 1000);
        await tester.pumpAndSettle();
      }
      expect(find.text('Trips'), findsNothing);
      expect(photo(11), findsOneWidget);
      expect(find.textContaining('selected'), findsNothing);
    });

    testWidgets('ends with the back button', (tester) async {
      await select(tester);
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(find.textContaining('selected'), findsNothing);
      expect(photo(11), findsOneWidget);
    });
  });

  testWidgets("an account's photos can't be selected", (tester) async {
    server.connections = [
      {'id': 3, 'source': 'immich', 'name': 'Home'},
    ];
    await openServer(tester);
    await tap(tester, find.text('Gallery').last);
    await tap(tester, find.text('Immich · Home'));
    await tester.longPress(photo(12));
    await tester.pumpAndSettle();
    expect(find.textContaining('selected'), findsNothing);
  });

  testWidgets('makes an album, for the frame only once marked', (tester) async {
    server.albums = [];
    await openServer(tester);
    await tap(tester, find.text('New album'));
    await tester.enterText(find.byType(TextField), ' Pets ');
    await tap(tester, find.text('Create'));
    expect(server.bodies, contains(equals({'name': 'Pets'})));
    expect(find.widgetWithText(FilterChip, 'Pets'), findsOneWidget);
    expect(photo(11), findsOneWidget);
    await tap(tester, find.text('Pets'));
    expect(find.text('No photos here yet'), findsOneWidget);
  });

  testWidgets('a server that is down says so, and can be tried again', (
    tester,
  ) async {
    await open(tester);
    server.up = false;
    await tap(tester, find.text('Server'));
    expect(find.textContaining("Can't reach your"), findsOneWidget);
    server.up = true;
    await tap(tester, find.text('Try again'));
    expect(photo(11), findsOneWidget);
  });

  testWidgets('an ended login can be renewed from there', (tester) async {
    await open(tester);
    server.tokens.clear();
    await tap(tester, find.text('Server'));
    await tap(tester, find.widgetWithText(FilledButton, 'Sign in'));
    expect(find.byType(ServerScreen), findsOneWidget);
  });
}
