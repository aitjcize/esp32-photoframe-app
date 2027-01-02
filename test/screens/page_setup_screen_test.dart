import 'dart:async';

import 'package:esp32_photoframe_app/models/page.dart';
import 'package:esp32_photoframe_app/models/server.dart';
import 'package:esp32_photoframe_app/providers/server_provider.dart';
import 'package:esp32_photoframe_app/screens/page_setup_screen.dart';
import 'package:esp32_photoframe_app/services/server_sources.dart';
import 'package:esp32_photoframe_app/widgets/page_preview.dart';
import 'package:esp32_photoframe_app/widgets/page_shown.dart';
import 'package:esp32_photoframe_app/widgets/widget_settings.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import '../support/fake_frame.dart';
import '../support/fake_pages.dart';
import '../support/fake_server.dart';
import '../support/harness.dart';

/// What a frame has on a page.
void main() {
  late FakeServer server;
  PageChoice? chosen;

  setUp(() {
    resetStorage();
    chosen = null;
    server = FakeServer()
      ..frames = [
        {
          'id': 4,
          'name': 'Study',
          'host': 'study.local',
          'width': 480,
          'height': 800,
          'orientation': 'portrait',
          'page_id': null,
        },
      ]
      ..connections = [
        {'id': 3, 'source': 'immich', 'name': 'Home'},
        {'id': 8, 'source': 'google_calendar', 'name': 'ada'},
      ]
      ..calendars = {
        8: [
          {'id': 'fam', 'summary': 'Family', 'primary': false},
        ],
      }
      ..albums = [
        {
          'id': 2,
          'name': 'Trips',
          'source': 'immich',
          'connection_id': 3,
          'sync_enabled': true,
          'asset_count': 3,
        },
      ]
      ..places = [
        {
          'name': 'Taipei',
          'region': 'Taipei City',
          'country': 'Taiwan',
          'lat': 25.05,
          'lon': 121.53,
        },
      ]
      ..entities = [
        {'id': 'sensor.attic', 'name': 'Attic'},
        {'id': 'sensor.cellar', 'name': 'Cellar'},
      ]
      ..pages = [
        fakePage(
          1,
          'Morning',
          items: [
            ('p', 'cards', 'core/photo'),
            ('w', 'cards', 'core/weather'),
            ('c', 'cards', 'core/calendar'),
          ],
        ),
        fakePage(2, 'House', items: [('v', 'cards', 'core/ha-values')]),
      ];
  });

  Future<void> open(
    WidgetTester tester, {
    int? page,
    Map<int, Spots> setups = const {},
    Map<String, dynamic>? photos,
    Size size = const Size(420, 1400),
  }) async {
    final signedIn = ServerProvider(
      client: server.client,
      now: () => server.now,
    );
    await signedIn.connect('nas.local', 'admin', 'pw');
    await pumpScreen(
      tester,
      providerFor(FakeFrame()),
      Builder(
        builder: (context) => TextButton(
          onPressed: () async => chosen = await Navigator.push<PageChoice>(
            context,
            MaterialPageRoute(
              builder: (_) => PageSetupScreen(
                frame: ServerFrame.fromJson(server.frames.first.cast()),
                page: page,
                setups: setups,
                photos: photos,
              ),
            ),
          ),
          child: const Text('open'),
        ),
      ),
      server: signedIn,
      size: size,
    );
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
  }

  Future<void> tap(WidgetTester tester, Finder finder) async {
    await tester.ensureVisible(finder.last);
    await tester.pumpAndSettle();
    await tester.tap(finder.last);
    await tester.pumpAndSettle();
  }

  Finder row(String text) => find.widgetWithText(ListTile, text);
  Finder toggle(String widget) =>
      find.descendant(of: row(widget), matching: find.byType(Switch));

  testWidgets('starts with what is known, and is set up from there', (
    tester,
  ) async {
    await open(tester, photos: {'source': 'immich', 'connection_id': 3});
    await tap(tester, find.text('Morning'));
    expect(find.text('Immich'), findsOneWidget);
    expect(find.text('Not shown'), findsNWidgets(2));
    final asked = server.bodies.last! as Map;
    expect(asked['orientation'], 'portrait');

    // The weather needs a place
    await tap(tester, toggle('Weather'));
    expect(find.text('Needed for this widget'), findsOneWidget);
    expect(
      tester
          .widget<TextButton>(find.widgetWithText(TextButton, 'Done'))
          .enabled,
      isFalse,
    );
    await tap(tester, row('Place'));
    await tester.enterText(find.byType(TextField).first, 'Taipei');
    await tester.pump(const Duration(seconds: 1));
    await tester.pumpAndSettle();
    await tap(tester, row('Taipei'));
    expect(find.text('Taipei'), findsOneWidget);
    await tester.pageBack();
    await tester.pumpAndSettle();

    // A tap on one that is off turns it on too; that can be undone there
    await tap(tester, row('Calendar'));
    expect(find.widgetWithText(AppBar, 'Calendar'), findsOneWidget);
    expect(find.byType(WidgetSettingsFields), findsOneWidget);
    await tap(tester, find.text('Show on this frame'));
    expect(find.widgetWithText(AppBar, 'Calendar'), findsOneWidget);
    expect(find.byType(WidgetSettingsFields), findsNothing);
    await tap(tester, find.text('Show on this frame'));
    await tap(tester, row('Calendar'));
    await tap(tester, row('Family'));
    await tester.pageBack();
    await tester.pumpAndSettle();

    await tap(tester, find.text('Done'));
    expect(chosen!.page, 1);
    expect(spotsJson(chosen!.spots), {
      'p': {
        'settings': {
          'photos': {'source': 'immich', 'connection_id': 3},
        },
      },
      'w': {
        'settings': {
          // Not the default unit: the page may get another
          'place': {'lat': 25.05, 'lon': 121.53, 'name': 'Taipei'},
        },
      },
      'c': {
        'settings': {
          'calendar': {'id': 'fam', 'connection_id': 8},
        },
      },
    });
  });

  testWidgets('starts another page with what is on this one', (tester) async {
    server.pages = [
      ...?server.pages,
      fakePage(3, 'Plain', items: [('d', 'cards', 'core/date')]),
      fakePage(
        4,
        'Evening',
        items: [
          ('p2', 'cards', 'core/photo'),
          ('w2', 'cards', 'core/weather'),
          ('c2', 'cards', 'core/calendar'),
        ],
      ),
    ];
    final on = spotsFrom({
      'p': {
        'settings': {
          'photos': {
            'source': 'immich',
            'connection_id': 3,
            'album_ids': [2],
          },
        },
      },
      'w': {
        'settings': {
          'place': {'lat': 25.05, 'lon': 121.53, 'name': 'Taipei'},
        },
      },
      'c': {
        'settings': {
          'calendar': {'id': 'fam', 'connection_id': 8},
        },
      },
    });
    Future<void> to(String page) async {
      await tap(tester, row('Page'));
      await tap(tester, find.text(page));
    }

    // It had another place once
    (server.frames.first as Map)['page_setups'] = [
      {
        'page_id': 9,
        'spots': {
          'x': {
            'settings': {
              'place': {'lat': 51.5, 'lon': 0, 'name': 'London'},
            },
          },
        },
      },
    ];
    await open(tester, page: 1, setups: {1: on});
    // Also after a look at one that has none of them
    await to('Plain');
    await to('Evening');
    await tap(tester, find.text('Done'));
    expect(chosen!.page, 4);
    expect(spotsJson(chosen!.spots), {
      for (final MapEntry(:key, :value) in spotsJson(on).entries)
        '${key}2': value,
    });
  });

  testWidgets('picks photos as for a schedule', (tester) async {
    await open(
      tester,
      page: 1,
      setups: {
        1: const {
          'w': (widget: noWidget, settings: {}),
          'c': (widget: noWidget, settings: {}),
        },
      },
    );
    await tap(tester, row('Photo'));
    await tap(tester, row('Photos'));
    await tap(tester, find.text('Gallery'));
    expect(find.text('Page'), findsNothing);
    await tap(tester, find.text('Immich · Home'));
    await tap(tester, find.text('Trips'));
    await tap(tester, find.text('Done'));
    await tap(tester, find.text('Done'));
    expect(chosen!.spots['p']!.settings, {
      'photos': {
        'source': 'immich',
        'connection_id': 3,
        'album_ids': [2],
        'rotation_order': 'random',
      },
    });
  });

  testWidgets('a photo tells when it was taken on the frames that want it', (
    tester,
  ) async {
    const immich = {'source': 'immich', 'connection_id': 3};
    await open(
      tester,
      page: 1,
      setups: {
        1: const {
          'p': (widget: null, settings: {'photos': immich}),
          'w': (widget: noWidget, settings: {}),
          'c': (widget: noWidget, settings: {}),
        },
      },
    );
    await tap(tester, row('Photo'));
    expect(row('Date format'), findsNothing);
    await tap(tester, find.text('When the photo was taken'));
    expect(row('Date format'), findsOneWidget);
    await tester.pageBack();
    await tester.pumpAndSettle();
    await tap(tester, find.text('Done'));
    expect(chosen!.spots['p']!.settings, {'photos': immich, 'taken': true});
  });

  testWidgets('picks what Home Assistant has', (tester) async {
    await open(tester);
    await tap(tester, find.text('House'));
    expect(
      find.text('With examples where something is still to be chosen'),
      findsOneWidget,
    );
    await tap(tester, row('Values'));
    await tester.enterText(find.widgetWithText(TextField, 'Title'), 'Inside');
    await tap(tester, row('Sensors'));
    await tester.enterText(find.byType(TextField).last, 'cell');
    await tester.pumpAndSettle();
    expect(find.text('Attic'), findsNothing);
    await tap(tester, row('Cellar'));
    await tap(tester, find.text('Done'));
    expect(find.text('Cellar'), findsOneWidget);
    await tap(tester, find.text('Done'));
    expect(chosen!.spots['v']!.settings, {
      'title': 'Inside',
      'entities': ['sensor.cellar'],
    });
  });

  testWidgets('has nothing of a Home Assistant there is not', (tester) async {
    server.homeAssistant = false;
    (server.pages!.last['items']! as List).add(
      (server.pages!.first['items']! as List)[1],
    );
    await open(tester);
    await tap(tester, find.text('House'));
    expect(row('Weather'), findsOneWidget);
    expect(row('Values'), findsNothing);
  });

  testWidgets('says when Home Assistant is not connected', (tester) async {
    server.entities = null;
    await open(tester);
    await tap(tester, find.text('House'));
    await tap(tester, row('Values'));
    await tap(tester, row('Sensors'));
    expect(find.text('Connect Home Assistant'), findsOneWidget);
    // Once it is, there is something to choose from
    server.entities = [
      {'id': 'sensor.cellar', 'name': 'Cellar'},
    ];
    await tap(tester, find.text('Connect Home Assistant'));
    expect(find.text('Access token'), findsOneWidget);
    await tester.pageBack();
    await tester.pumpAndSettle();
    expect(find.text('Connect Home Assistant'), findsNothing);
    expect(find.text('Cellar'), findsOneWidget);
  });

  testWidgets('has settings back when a widget is turned on again', (
    tester,
  ) async {
    await open(
      tester,
      page: 1,
      setups: {
        1: const {
          'w': (
            widget: null,
            settings: {
              'place': {'lat': 1.0, 'lon': 2.0},
            },
          ),
          'c': (widget: 'core/date', settings: {}),
        },
      },
    );
    await tap(tester, toggle('Weather'));
    expect(row('Weather'), findsOneWidget);
    await tap(tester, toggle('Weather'));
    // Put there through the API: off and on it is the page's own again
    await tap(tester, toggle('Date'));
    expect(row('Date'), findsNothing);
    expect(row('Calendar'), findsOneWidget);
    await tap(tester, toggle('Photo'));
    await tap(tester, find.text('Done'));
    expect(chosen!.spots['w']!.settings, {
      'place': {'lat': 1.0, 'lon': 2.0},
    });
    expect(chosen!.spots['c']!.widget, noWidget);
    expect(chosen!.spots['p']!.widget, noWidget);
  });

  testWidgets('a tap on the page before does nothing', (tester) async {
    await open(tester, page: 1);
    final gate = Completer<void>();
    server.gates['POST /api/layout-preview'] = gate.future;
    await tester.tap(row('Page'));
    await tester.pumpAndSettle();
    await tester.tap(row('House'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    await tester.tapAt(tester.getCenter(find.byType(PagePreview)));
    await tester.pump();
    gate.complete();
    await tester.pumpAndSettle();
    await tester.pageBack();
    await tester.pumpAndSettle();
    expect(find.text('open'), findsOneWidget);
  });

  testWidgets('has nothing to open for a widget without settings', (
    tester,
  ) async {
    server.widgets = {
      ...fakeWidgets,
      'widgets': [
        for (final w in fakeWidgets['widgets']!)
          {...w, if (w['id'] == 'core/weather') 'settings': const []},
      ],
    };
    await open(tester, page: 1);
    await tap(tester, toggle('Weather'));
    await tap(tester, row('Weather'));
    expect(row('Edit page'), findsOneWidget);
    expect(tester.widget<Switch>(toggle('Weather')).value, isTrue);
    await tap(tester, row('Weather'));
    expect(row('Edit page'), findsOneWidget);
    expect(find.bySemanticsLabel('Edit Weather'), findsNothing);
    expect(find.bySemanticsLabel('Edit Photo'), findsOneWidget);
  });

  testWidgets('says when the page was deleted meanwhile', (tester) async {
    await open(tester, page: 1);
    await tap(tester, row('Edit page'));
    final gate = Completer<void>();
    server.gates['GET /api/pages'] = gate.future;
    await tester.tap(find.text('Save'));
    await tester.pump(const Duration(milliseconds: 500));
    server.pages!.removeWhere((p) => p['id'] == 1);
    gate.complete();
    await tester.pumpAndSettle();
    // To be chosen again
    expect(row('House'), findsOneWidget);
    expect(row('Morning'), findsNothing);
  });

  testWidgets('edits the page itself from there', (tester) async {
    await open(tester, page: 1);
    await tap(tester, toggle('Photo'));
    await tap(tester, row('Edit page'));
    expect(find.text('Morning'), findsOneWidget);
    // As it is on this frame, though it doesn't show the page yet
    expect(find.widgetWithText(ListTile, 'Study'), findsOneWidget);
    await tester.enterText(find.byType(TextField).first, 'Breakfast');
    await tap(tester, row('Weather'));
    await tap(tester, find.text('Remove'));
    await tap(tester, find.text('Save'));
    // Back on the frame, with the page as it is now and what was changed here
    expect(row('Breakfast'), findsOneWidget);
    expect(row('Weather'), findsNothing);
    await tap(tester, find.text('Done'));
    expect(chosen!.spots['p']!.widget, noWidget);
  });

  testWidgets('has the picture on the right where there is room', (
    tester,
  ) async {
    await open(tester, page: 1, size: const Size(1000, 700));
    expect(
      tester.getTopLeft(find.byType(PagePreview)).dx,
      greaterThan(tester.getTopRight(row('Weather')).dx - 1),
    );
  });

  testWidgets('asks before giving up changes', (tester) async {
    await open(tester, page: 1);
    await tap(tester, toggle('Photo'));
    await tester.pageBack();
    await tester.pumpAndSettle();
    await tap(tester, find.text('Discard'));
    expect(find.text('open'), findsOneWidget);
    expect(chosen, isNull);
  });

  testWidgets('is shown as it is now each time the frame is read', (
    tester,
  ) async {
    final signedIn = ServerProvider(
      client: server.client,
      now: () => server.now,
    );
    await signedIn.connect('nas.local', 'admin', 'pw');
    final frame = ValueNotifier(ServerFrame.fromJson(const {'id': 4}));
    await pumpScreen(
      tester,
      providerFor(FakeFrame()),
      Material(
        child: ValueListenableBuilder(
          valueListenable: frame,
          builder: (_, now, _) => PageShown(
            frame: now,
            page: 2,
            setups: const {
              2: {
                'v': (
                  widget: null,
                  settings: {
                    'title': 'Inside',
                    'entities': ['sensor.attic'],
                  },
                ),
              },
            },
            onChange: (_) {},
            onEdited: () {},
            onShow: (_, _, _, _) async => true,
            onLook: (_) {},
          ),
        ),
      ),
      server: signedIn,
    );
    await tester.pumpAndSettle();
    expect(find.widgetWithText(ChoiceChip, 'House'), findsOneWidget);
    expect(find.textContaining('to be chosen'), findsNothing);
    server.pages = [
      fakePage(
        2,
        'Home',
        items: [
          ('v', 'cards', 'core/ha-values'),
          ('w', 'cards', 'core/weather'),
        ],
      ),
    ];
    frame.value = ServerFrame.fromJson(const {'id': 4});
    await tester.pumpAndSettle();
    expect(find.text('Home'), findsOneWidget);
    expect(find.text('Place: to be chosen'), findsOneWidget);
  });

  testWidgets('needs a page first', (tester) async {
    server.pages = [];
    await open(tester);
    expect(
      find.text('No pages yet. Make one under Pages first.'),
      findsOneWidget,
    );
  });

  testWidgets('has the settings of the page itself', (tester) async {
    server.pages = [
      {
        ...fakePage(7, 'Mine', layout: 'html'),
        'html': '<p></p>',
        'items': <Object?>[],
        'form': [
          {
            'key': 'look',
            'type': 'choice',
            'label': 'Look',
            'options': ['Light', 'Dark'],
            'default': 'Light',
          },
          {
            'key': 'large',
            'type': 'switch',
            'label': 'Large',
            'default': false,
          },
        ],
      },
    ];
    await open(tester, page: 7);
    await tap(tester, row('Look'));
    expect(find.text('None'), findsNothing);
    await tap(tester, find.text('Dark'));
    await tap(tester, find.text('Large'));
    await tester.pump(const Duration(seconds: 1));
    await tester.pumpAndSettle();
    final asked = (server.bodies.last! as Map)['page'] as Map;
    expect(asked['settings'], {'look': 'Dark', 'large': true});
    await tap(tester, find.text('Large'));
    await tap(tester, find.text('Done'));
    expect(spotsJson(chosen!.spots), {
      '*': {
        'settings': {'look': 'Dark'},
      },
    });
  });

  testWidgets('fills the placeholders of a page', (tester) async {
    const html =
        '<widget id="d" type="core/date"></widget>'
        '<placeholder id="left" label="Left card"></placeholder>'
        '<placeholder id="right" label="Right card" type="core/date">';
    server.pages = [
      {...fakePage(7, 'Mine', layout: 'html'), 'html': html}
        ..['items'] = itemsIn(html),
    ];
    await open(tester, page: 7);
    final asked = (server.bodies.last! as Map)['page'] as Map;
    expect(asked['html'], html);
    expect(asked['items'], hasLength(3));
    expect(toggle('Date'), findsOneWidget);
    expect(toggle('Left card'), findsNothing);
    expect(find.text('Nothing yet'), findsOneWidget);
    // They can stay empty
    expect(
      tester
          .widget<TextButton>(find.widgetWithText(TextButton, 'Done'))
          .enabled,
      isTrue,
    );

    await tap(tester, row('Left card'));
    expect(find.widgetWithText(AppBar, 'Left card'), findsOneWidget);
    await tap(tester, row('Show'));
    await tap(tester, find.text('Nothing').last);
    await tester.pageBack();
    await tester.pumpAndSettle();
    expect(
      tester
          .widget<PopScope>(find.byWidgetPredicate((w) => w is PopScope).last)
          .canPop,
      isTrue,
      reason: 'nothing was changed',
    );
    await tap(tester, row('Left card'));
    await tap(tester, row('Show'));
    await tap(tester, find.text('Calendar'));
    await tap(tester, row('Calendar'));
    await tap(tester, row('Family'));
    await tester.pageBack();
    await tester.pumpAndSettle();
    expect(find.textContaining('Calendar'), findsOneWidget);

    await tap(tester, row('Right card'));
    await tap(tester, row('Show'));
    await tap(tester, find.text('Nothing'));
    await tester.pageBack();
    await tester.pumpAndSettle();
    await tap(tester, find.text('Done'));
    expect(spotsJson(chosen!.spots), {
      'left': {
        'widget': 'core/calendar',
        'settings': {
          'calendar': {'id': 'fam', 'connection_id': 8},
        },
      },
      'right': {'widget': 'none'},
    });
  });

  testWidgets('leaves a placeholder empty whose widget is gone', (
    tester,
  ) async {
    const html =
        '<placeholder id="a" label="Left card" type="ada/gone"></placeholder>';
    server.pages = [
      {...fakePage(7, 'Mine', layout: 'html'), 'html': html}
        ..['items'] = itemsIn(html),
    ];
    await open(tester, page: 7);
    await tap(tester, row('Left card'));
    await tap(tester, row('Show'));
    await tap(tester, find.text('Nothing').last);
    await tester.pageBack();
    await tester.pumpAndSettle();
    await tap(tester, find.text('Done'));
    expect(spotsJson(chosen!.spots)['a'], {'widget': 'none'});
  });
}
