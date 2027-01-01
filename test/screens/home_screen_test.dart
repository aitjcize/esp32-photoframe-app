import 'dart:async';
import 'dart:convert';

import 'package:esp32_photoframe_app/main.dart';
import 'package:esp32_photoframe_app/models/device.dart';
import 'package:esp32_photoframe_app/providers/device_provider.dart';
import 'package:esp32_photoframe_app/providers/server_provider.dart';
import 'package:esp32_photoframe_app/screens/create_screen.dart';
import 'package:esp32_photoframe_app/screens/devices_screen.dart';
import 'package:esp32_photoframe_app/screens/frame_screen.dart';
import 'package:esp32_photoframe_app/screens/preview_screen.dart';
import 'package:esp32_photoframe_app/screens/server_screen.dart';
import 'package:esp32_photoframe_app/services/frame_panel.dart';
import 'package:esp32_photoframe_app/services/picture_services.dart';
import 'package:esp32_photoframe_app/services/saved_devices.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:provider/provider.dart';

import '../support/fake_discovery.dart';
import '../support/fake_frame.dart';
import '../support/fake_pages.dart';
import '../support/fake_server.dart';
import '../support/harness.dart';

/// The app's first page: its tabs, and what leads from one to another.
void main() {
  late FakeFrame frame;
  late FakeServer server;
  late DeviceProvider provider;
  late ServerProvider signedIn;
  late List<FakeDiscovery> searches;
  late List<http.Request> asked;

  setUp(() {
    resetStorage();
    frame = FakeFrame(deviceName: 'Study');
    searches = [];
    asked = [];
    server = FakeServer()
      ..frames = [
        {'id': 4, 'name': 'Study', 'host': 'frame'},
      ]
      ..connections = [
        {'id': 3, 'source': 'immich', 'name': 'Home'},
        {'id': 9, 'source': 'google_calendar', 'name': 'Work'},
      ]
      ..albums = [
        {'id': 1, 'name': 'Trips', 'source': 'gallery'},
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
        {'id': 11, 'source': 'gallery', 'album': 1},
        {'id': 12, 'source': 'immich', 'album': 2, 'connection_id': 3},
      ];
  });

  Future<void> run(
    WidgetTester tester,
    Future<void> Function() body, {
    bool connect = true,
    List<Device> frames = const [frameDevice],
  }) => http.runWithClient(
    () async {
      await SavedDevices.save(frames);
      // For its size and image cache
      await pumpScreen(tester, providerFor(frame), const SizedBox());
      await tester.pumpWidget(const SizedBox());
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
            routerConfig: buildRouter(
              createDiscovery: () {
                searches.add(FakeDiscovery(online: {'frame'}));
                return searches.last;
              },
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      await body();
    },
    () => MockClient((request) async {
      asked.add(request);
      return http.Response(
        jsonEncode({
          'data': [
            {'b64_json': base64Encode(tinyPng)},
          ],
        }),
        200,
      );
    }),
  );

  Future<void> tap(WidgetTester tester, Finder finder) async {
    await tester.ensureVisible(finder);
    await tester.pumpAndSettle();
    await tester.tap(finder);
    await tester.pumpAndSettle();
  }

  Finder tab(String name) => find.descendant(
    of: find.byType(NavigationBar),
    matching: find.text(name),
  );
  Finder photo(int id) => find.byKey(ValueKey(id));

  testWidgets('the settings have the server and the version', (tester) async {
    PackageInfo.setMockInitialValues(
      appName: 'ESP Frame',
      packageName: 'x',
      version: '1.2.3',
      buildNumber: '45',
      buildSignature: '',
    );
    await run(tester, () async {
      await tap(tester, tab('Settings'));
      expect(find.text('Connected'), findsOneWidget);
      await tester.scrollUntilVisible(find.text('Server version'), 200);
      expect(find.text('1.2.3 (45)'), findsOneWidget);
      expect(find.text('9.8.7'), findsOneWidget);
      await tester.scrollUntilVisible(find.text('nas.local'), -200);
      await tap(tester, find.text('nas.local'));
      expect(find.byType(ServerScreen), findsOneWidget);
    });
  });

  testWidgets('the settings lead to a server without one', (tester) async {
    await run(tester, connect: false, () async {
      expect(tab('Photos'), findsNothing);
      await tap(tester, tab('Settings'));
      await tap(tester, find.text('Connect your server'));
      expect(find.byType(ServerScreen), findsOneWidget);
    });
  });

  Future<void> create(WidgetTester tester, String prompt) async {
    await tap(tester, tab('Create'));
    await tester.enterText(find.byType(TextField), prompt);
    await tap(tester, find.widgetWithText(FilledButton, 'Create'));
  }

  testWidgets('without a server there are no photos of it', (tester) async {
    await run(tester, connect: false, () async {
      expect(tab('Frames'), findsOneWidget);
      expect(tab('Photos'), findsNothing);
      expect(tab('Create'), findsOneWidget);
    });
  });

  Finder box(String source) => find.byKey(ValueKey(source));
  Finder chip(String name) => find.widgetWithText(ChoiceChip, name);

  testWidgets('each source with photos is a box, and a chip once open', (
    tester,
  ) async {
    server.connections = [
      ...server.connections,
      {'id': 4, 'source': 'immich', 'name': 'Work'},
    ];
    bool open(String name) => tester.widget<ChoiceChip>(chip(name)).selected;
    await run(tester, () async {
      await tap(tester, tab('Photos'));
      expect(find.text('All photos'), findsNothing);
      expect(find.text('All of Immich'), findsNothing);
      expect(photo(11), findsNothing);
      for (final (key, says) in [
        ('gallery', '1 photo'),
        ('conn:3', '1 photo'),
        ('conn:4', 'No photos yet'),
      ]) {
        expect(
          find.descendant(of: box(key), matching: find.text(says)),
          findsOneWidget,
          reason: key,
        );
      }
      expect(open('Gallery'), isFalse);
      // Albums only once there is a source to have them
      expect(find.text('Trips'), findsNothing);
      expect(find.text('Fractal'), findsNothing);
      await tap(tester, box('conn:3'));
      expect(box('conn:3'), findsNothing);
      expect(open('Immich · Home'), isTrue);
      expect(chip('Immich · Home').hitTestable(), findsOneWidget);
      await tap(tester, find.byTooltip('All sources'));
      expect(tester.getRect(chip('Immich · Work')).right, greaterThan(420));
      await tap(tester, box('conn:4'));
      expect(tester.getRect(chip('Immich · Work')).right, lessThan(420));
      await tap(tester, chip('Immich · Home'));
      expect(photo(11), findsNothing);
      expect(photo(12), findsOneWidget);
      expect(find.text('Family'), findsOneWidget);
      expect(find.text('Trips'), findsNothing);
      expect(find.text('Add photos'), findsNothing);
      await tap(tester, chip('Gallery'));
      expect(open('Gallery'), isTrue);
      expect(open('Immich · Home'), isFalse);
      expect(find.text('Trips'), findsOneWidget);
      expect(find.text('Add photos'), findsOneWidget);

      await tap(tester, find.byTooltip('All sources'));
      expect(box('conn:3'), findsOneWidget);
      expect(open('Gallery'), isFalse);
      expect(find.byTooltip('All sources'), findsNothing);

      // Added from another tab meanwhile
      await tap(tester, tab('Create'));
      server.photos = [
        {'id': 14, 'source': 'gallery'},
        ...server.photos,
      ];
      await tap(tester, tab('Photos'));
      expect(find.text('2 photos'), findsOneWidget);
    });
  });

  testWidgets('the boxes have room for large text', (tester) async {
    tester.platformDispatcher.textScaleFactorTestValue = 2;
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    await run(tester, () async {
      await tap(tester, tab('Photos'));
      expect(box('gallery'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  });

  testWidgets('a photo of the server goes to the frame chosen', (tester) async {
    await run(tester, () async {
      server.frames = [
        ...server.frames,
        {'id': 5, 'name': 'Hall', 'host': 'hall'},
      ];
      await tap(tester, tab('Photos'));
      await tap(tester, box('conn:3'));
      await tap(tester, photo(12));
      await tap(tester, find.text('Show on frame'));
      await tap(tester, find.widgetWithText(ListTile, 'Hall'));
      expect(server.calls.last, 'POST /api/devices/5/push');
      expect(server.bodies.last, {'image_id': 12});
      expect(find.text('Hall shows the new picture'), findsOneWidget);
    });
  });

  testWidgets('pages have a tab once there is a server', (tester) async {
    await run(tester, connect: false, () async {
      expect(tab('Pages'), findsNothing);
      await signedIn.connect('nas.local', 'admin', 'pw');
      await tester.pumpAndSettle();
      server.pages = [
        fakePage(1, 'Morning', items: [('d', 'cards', 'core/date')]),
      ];
      await tap(tester, tab('Pages'));
      expect(find.text('Morning'), findsOneWidget);
      // Made on the server's web page meanwhile
      await tap(tester, tab('Create'));
      server.pages = [...server.pages!, fakePage(2, 'Evening')];
      await tap(tester, tab('Pages'));
      await tester.scrollUntilVisible(find.text('Evening'), 200);
      await signedIn.disconnect();
      await tester.pumpAndSettle();
      expect(tab('Pages'), findsNothing);
      expect(find.widgetWithText(AppBar, 'Frames'), findsOneWidget);
    });
  });

  testWidgets('back leads to the frames, and disconnecting does too', (
    tester,
  ) async {
    await run(tester, () async {
      await tap(tester, tab('Photos'));
      await tap(tester, box('gallery'));
      // First it ends selecting, then goes to the sources
      await tester.longPress(photo(11));
      await tester.pumpAndSettle();
      expect(find.text('1 selected'), findsOneWidget);
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(find.text('1 selected'), findsNothing);
      expect(photo(11), findsOneWidget);
      // The button for the sources goes there at once
      await tester.longPress(photo(11));
      await tester.pumpAndSettle();
      await tap(tester, find.byTooltip('All sources'));
      expect(box('gallery'), findsOneWidget);
      await tap(tester, box('gallery'));
      expect(find.text('1 selected'), findsNothing);
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(box('gallery'), findsOneWidget);
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(find.widgetWithText(AppBar, 'Frames'), findsOneWidget);
      await tap(tester, tab('Photos'));
      await signedIn.disconnect();
      await tester.pumpAndSettle();
      expect(find.widgetWithText(AppBar, 'Frames'), findsOneWidget);
      expect(tab('Photos'), findsNothing);
    });
  });

  testWidgets('frames are not kept awake behind another tab', (tester) async {
    await run(tester, () async {
      await tap(tester, tab('Create'));
      expect(searches.single.disposed, isTrue);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await tester.pumpAndSettle();
      expect(searches.single.searches, 0);
      await tap(tester, tab('Frames'));
      expect(searches, hasLength(2));
      expect(searches.last.onlineChecks.last, [frameDevice]);
      expect(find.text('Online'), findsOneWidget);
      await tester.pumpWidget(const SizedBox());
      expect(tester.takeException(), isNull);
    });
  });

  group('pictures', () {
    testWidgets('are made with the key on the server', (tester) async {
      server
        ..makers = {'google'}
        ..onMake = () => http.Response.bytes(tinyPng, 200);
      await run(tester, () async {
        await tap(tester, tab('Create'));
        expect(find.textContaining('key on your PhotoFrame'), findsOneWidget);
        expect(find.byTooltip('API keys'), findsNothing);
        await tap(tester, find.text('Portrait'));
        await create(tester, ' a fox ');
        expect(server.bodies.last, {
          'provider': 'google',
          'model': 'gemini-nano-banana-3',
          'prompt': 'a fox',
          'orientation': 'portrait',
        });
        expect(asked, isEmpty);

        await tap(tester, find.text('Add to your server'));
        final sent = server.bodies.last as String;
        expect(sent, contains('.png"'));
        // In an album for them, made for the first
        expect(server.albums.map((a) => a['name']), contains('AI'));
        final album = server.albums.singleWhere((a) => a['name'] == 'AI');
        expect(sent, contains('name="album_id"\r\n\r\n${album['id']}\r\n'));
        // Once is enough
        expect(find.text('Added to your server'), findsOneWidget);
        expect(
          tester.widget<OutlinedButton>(find.byType(OutlinedButton)).onPressed,
          isNull,
        );
      });
    });

    testWidgets('are added to the album there is', (tester) async {
      server
        ..makers = {'openai'}
        ..albums = [
          {'id': 8, 'name': 'AI', 'source': 'immich'},
          {'id': 9, 'name': 'ai', 'source': 'gallery'},
        ]
        ..onMake = () => http.Response.bytes(tinyPng, 200);
      await run(tester, () async {
        await create(tester, 'a fox');
        await tap(tester, find.text('Add to your server'));
        expect(server.calls, isNot(contains('POST /api/gallery/albums')));
        expect(server.bodies.last, contains('name="album_id"\r\n\r\n9\r\n'));
      });
    });

    testWidgets('are added to a server without albums', (tester) async {
      server
        ..makers = {'openai'}
        ..galleryAlbums = false
        ..onMake = () => http.Response.bytes(tinyPng, 200);
      await run(tester, () async {
        await create(tester, 'a fox');
        await tap(tester, find.text('Add to your server'));
        expect(find.text('Added to your server'), findsOneWidget);
        expect(server.bodies.last, isNot(contains('album_id')));
      });
    });

    testWidgets('stay when the login ends, for another frame', (tester) async {
      server
        ..makers = {'openai'}
        ..onMake = () => http.Response.bytes(tinyPng, 200);
      await run(tester, () async {
        await create(tester, 'a fox');
        await signedIn.disconnect();
        await tester.pumpAndSettle();
        expect(find.text('Show on Study'), findsOneWidget);
        expect(find.text('Add to your server'), findsNothing);
        await tap(tester, find.widgetWithText(FilledButton, 'Create'));
        expect(find.textContaining('add an API key first'), findsOneWidget);
        expect(find.byTooltip('API keys'), findsOneWidget);
        // It was paid for
        expect(find.text('Show on Study'), findsOneWidget);
      });
    });

    testWidgets('start with the orientation used last', (tester) async {
      server
        ..makers = {'openai'}
        ..onMake = () => http.Response.bytes(tinyPng, 200);
      await run(tester, () async {
        await tap(tester, tab('Create'));
        await tap(tester, find.text('Portrait'));
        await create(tester, 'a fox');
      });
      await tester.pumpWidget(const SizedBox());
      await run(tester, () async {
        await tap(tester, tab('Create'));
        expect(find.text('a fox'), findsOneWidget);
        await tap(tester, find.widgetWithText(FilledButton, 'Create'));
        expect(server.bodies.last, containsPair('orientation', 'portrait'));
      });
    });

    testWidgets('can be added to another server too', (tester) async {
      server
        ..makers = {'openai'}
        ..onMake = () => http.Response.bytes(tinyPng, 200);
      await run(tester, () async {
        await create(tester, 'a fox');
        await tap(tester, find.text('Add to your server'));
        expect(find.text('Added to your server'), findsOneWidget);
        await signedIn.connect('nas.local:9999', 'admin', 'pw');
        await tester.pumpAndSettle();
        expect(find.text('Add to your server'), findsOneWidget);
      });
    });

    testWidgets('are not asked of a server for what another one can', (
      tester,
    ) async {
      server.makers = {'openai'};
      await run(tester, () async {
        await tap(tester, tab('Create'));
        expect(find.textContaining('key on your PhotoFrame'), findsOneWidget);
        server.failing.add('GET /api/settings');
        await signedIn.connect('nas.local:9999', 'admin', 'pw');
        await tester.pumpAndSettle();
        expect(find.text('Add an API key'), findsOneWidget);
      });
    });

    testWidgets('need a newer server than some have', (tester) async {
      server.makers = {'openai'};
      await run(tester, () async {
        await create(tester, 'a fox');
        expect(find.textContaining('server needs an update'), findsOneWidget);
      });
    });

    testWidgets('are made with a key on the phone', (tester) async {
      await run(tester, connect: false, () async {
        await tap(tester, tab('Create'));
        await tap(tester, find.text('Add an API key'));
        await tester.enterText(
          find.widgetWithText(TextField, 'OpenAI API key'),
          ' sk-mine ',
        );
        await tap(tester, find.text('Save'));
        expect(await PictureKeys.load(), {'openai': 'sk-mine'});
        await create(tester, 'a fox');
        expect(asked.single.headers['authorization'], 'Bearer sk-mine');
        expect(find.text('Add to your server'), findsNothing);

        // Emptying the field forgets it
        await tap(tester, find.byTooltip('API keys'));
        await tester.enterText(
          find.widgetWithText(TextField, 'OpenAI API key'),
          '',
        );
        await tap(tester, find.text('Save'));
        expect(await PictureKeys.load(), isEmpty);
        // The picture was paid for, and stays
        expect(find.text('Show on Study'), findsOneWidget);
        expect(find.byTooltip('API keys'), findsOneWidget);
      });
    });

    testWidgets('go to the frame chosen, to be cropped there', (tester) async {
      server
        ..makers = {'openai'}
        ..onMake = () => http.Response.bytes(tinyPng, 200);
      await run(
        tester,
        frames: const [
          Device(name: 'Hall', host: 'hall'),
          frameDevice,
        ],
        () async {
          // The editor needs the room in the test font
          tester.view.physicalSize = const Size(700, 1200);
          await create(tester, 'a fox');
          await tap(tester, find.text('Show on a frame'));
          final before = searches.length;
          await tester.tap(find.widgetWithText(ListTile, 'Study'));
          // The editor works on the picture for real, which never settles here
          for (var i = 0; i < 20; i++) {
            await tester.pump(const Duration(milliseconds: 100));
          }
          // The list was back at its search before the frame was opened
          expect(searches, hasLength(before + 1));
          expect(provider.device?.host, 'frame');
          final editor = tester.widget<PreviewScreen>(
            find.byType(PreviewScreen),
          );
          expect(editor.imageBytes, tinyPng);
          expect(editor.album, 'Default');
          Navigator.of(tester.element(find.byType(PreviewScreen))).pop();
          await tester.pumpAndSettle();
          expect(find.byType(FrameScreen), findsOneWidget);
          await tap(tester, find.byType(BackButton));
          expect(find.byType(DevicesScreen), findsOneWidget);
          // Still there for another frame
          await tap(tester, tab('Create'));
          expect(find.text('Show on a frame'), findsOneWidget);
        },
      );
    });

    group('for a frame', () {
      const hall = Device(name: 'Hall', host: 'hall');
      final toggle = find.text('Landscape');
      final field = find.byType(DropdownButtonFormField<Device?>);

      Future<void> choose(WidgetTester tester, String name) async {
        await tap(tester, field);
        await tap(tester, find.text(name).last);
      }

      setUp(
        () => server
          ..makers = {'openai'}
          ..onMake = () => http.Response.bytes(tinyPng, 200),
      );

      testWidgets('have its orientation, and go straight to it', (
        tester,
      ) async {
        await run(tester, frames: const [hall, frameDevice], () async {
          tester.view.physicalSize = const Size(700, 1600);
          await SavedDevices.rememberPanel(
            frameDevice,
            const FramePanel(width: 40, height: 24, portrait: true),
          );
          await tap(tester, tab('Create'));
          expect(find.text('Any frame'), findsOneWidget);
          expect(toggle, findsOneWidget);
          await choose(tester, 'Study');
          expect(toggle, findsNothing);
          await create(tester, 'a fox');
          expect(server.bodies.last, containsPair('orientation', 'portrait'));
          expect(server.bodies.last, containsPair('prompt', 'a fox'));
          await tester.ensureVisible(find.text('Show on Study'));
          await tester.tap(find.text('Show on Study'));
          for (var i = 0; i < 20; i++) {
            await tester.pump(const Duration(milliseconds: 100));
          }
          expect(provider.device?.host, 'frame');
        });
        // Still that one the next time
        await tester.pumpWidget(const SizedBox());
        await run(tester, frames: const [hall, frameDevice], () async {
          await tap(tester, tab('Create'));
          expect(
            find.descendant(of: field, matching: find.text('Study')),
            findsOneWidget,
          );
          await choose(tester, 'Any frame');
          expect(toggle, findsOneWidget);
          await create(tester, 'a fox');
          expect(find.text('Show on a frame'), findsOneWidget);
        });
      });

      testWidgets('without colors ask for none', (tester) async {
        await run(tester, () async {
          await SavedDevices.rememberPanel(
            frameDevice,
            const FramePanel(
              width: 40,
              height: 24,
              portrait: false,
              displayType: 'gc16',
            ),
          );
          await create(tester, 'a fox');
          expect(
            server.bodies.last,
            containsPair(
              'prompt',
              'a fox Black and white, grayscale, high tonal contrast.',
            ),
          );
          // Not among one's own words
          expect(find.text('a fox'), findsOneWidget);
          expect((await LastPictureRequest.load())?.prompt, 'a fox');
        });
      });

      Map<String, Object?> hung(String orientation, String type) => {
        'id': 4,
        'name': 'Study',
        'host': 'frame',
        'width': 40,
        'height': 24,
        'orientation': orientation,
        'display_type': type,
      };
      const list = 'GET /api/devices';
      bool ready(WidgetTester tester) => tester
          .widget<FilledButton>(find.widgetWithText(FilledButton, 'Create'))
          .enabled;

      testWidgets('never opened here are asked of the server first', (
        tester,
      ) async {
        final answer = Completer<void>();
        server
          ..frames = [hung('portrait', 'gc16')]
          ..gates[list] = answer.future;
        await run(tester, () async {
          await tap(tester, tab('Create'));
          await tester.enterText(find.byType(TextField), 'a fox');
          await tester.pumpAndSettle();
          // Not with a guess at how it hangs
          expect(ready(tester), isFalse);
          answer.complete();
          await tester.pumpAndSettle();
          expect(ready(tester), isTrue);
          await tap(tester, find.widgetWithText(FilledButton, 'Create'));
          expect(server.bodies.last, containsPair('orientation', 'portrait'));
          expect(
            server.bodies.last,
            containsPair('prompt', contains('grayscale')),
          );
        });
      });

      testWidgets('can be made if the server does not say', (tester) async {
        server
          ..frames = [hung('portrait', 'gc16')]
          ..failing.add(list);
        await run(tester, () async {
          await create(tester, 'a fox');
          expect(server.bodies.last, containsPair('prompt', 'a fox'));
        });
      });

      testWidgets('are not as a server left meanwhile has it', (tester) async {
        final answer = Completer<void>();
        server
          ..frames = [hung('portrait', 'gc16')]
          ..gates[list] = answer.future;
        await PictureKeys.save({'openai': 'sk'});
        await run(tester, () async {
          await tap(tester, tab('Create'));
          await signedIn.disconnect();
          await tester.pumpAndSettle();
          expect(ready(tester), isTrue);
          answer.complete();
          await tester.pumpAndSettle();
          await create(tester, 'a fox');
          expect(asked.single.body, isNot(contains('grayscale')));
        });
      });

      testWidgets('of an unknown kind ask how it hangs', (tester) async {
        await run(tester, () async {
          await tap(tester, tab('Create'));
          expect(toggle, findsOneWidget);
          expect(field, findsOneWidget);
        });
      });

      testWidgets('with a key on the phone are as large as its panel', (
        tester,
      ) async {
        await PictureKeys.save({'google': 'g'});
        await run(tester, connect: false, () async {
          await SavedDevices.rememberPanel(
            frameDevice,
            const FramePanel(width: 3000, height: 1600, portrait: false),
          );
          await create(tester, 'a fox');
          expect(asked.single.body, contains('"imageSize":"4K"'));
        });
      });
    });

    testWidgets('need a frame to go to', (tester) async {
      server
        ..makers = {'openai'}
        ..onMake = () => http.Response.bytes(tinyPng, 200);
      await run(tester, frames: const [], () async {
        await create(tester, 'a fox');
        await tap(tester, find.text('Show on a frame'));
        expect(find.textContaining('Set up a frame first'), findsOneWidget);
        expect(find.byType(CreateScreen), findsOneWidget);
      });
    });
  });
}
