import 'package:esp32_photoframe_app/models/page.dart';
import 'package:esp32_photoframe_app/models/server.dart';
import 'package:esp32_photoframe_app/services/cron.dart';
import 'package:esp32_photoframe_app/services/pages.dart';
import 'package:esp32_photoframe_app/services/server_sources.dart';
import 'package:esp32_photoframe_app/widgets/page_setup.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/fake_pages.dart';

PageItem item(
  String widget,
  String zone, {
  String id = '',
  String size = '',
  String color = '',
  WidgetSettings settings = const {},
}) => PageItem(
  id: id,
  zone: zone,
  widget: 'core/$widget',
  size: size,
  color: color,
  settings: settings,
);

void main() {
  final kit = PageKit(
    widgets: [
      for (final w in fakeWidgets['widgets']!)
        PageWidget.fromJson(w.cast<String, dynamic>()),
    ],
    layouts: [
      for (final l in fakeWidgets['layouts']!)
        pageLayoutFrom(l.cast<String, dynamic>()),
    ],
  );
  const nothing = (photos: null, place: null, calendar: null);

  List<(String, String)> where(Iterable<PageItem> items) => [
    for (final i in items) (i.widget.substring(5), i.zone),
  ];

  group('a page', () {
    test('starts only with widgets there are', () {
      List<String> day(PageKit kit) => [
        for (final i in templatesWith(kit).first.$1.items) i.widget,
      ];
      final chart = PageWidget.fromJson({
        'id': 'core/ha-chart',
        'name': 'Chart',
        'sizes': ['card'],
        'settings': [
          {'key': 'entity', 'type': 'ha_entity', 'label': 'Entity'},
        ],
      });
      PageKit having({required bool home}) => PageKit(
        widgets: [...kit.widgets.where((w) => w.id != chart.id), chart],
        layouts: kit.layouts,
        homeAssistant: home,
      );
      expect(day(having(home: true)), contains('core/ha-chart'));
      expect(day(having(home: false)), isNot(contains('core/ha-chart')));
      expect(day(having(home: false)), contains('core/date'));
    });

    test('shows three events where there is less room', () {
      final events = {
        for (final (page, _) in templatesWith(kit))
          for (final i in page.items)
            if (i.widget == 'core/calendar') page.name: i.settings['max'],
      };
      expect(events['Photo with info overlay'], 3);
      expect(events['Day at a glance'], 3);
      expect(events['Photo with info panel'], isNull, reason: 'the usual five');
    });

    test('has a picture for each name a widget can pick from', () {
      IconData of(String name) => widgetIcon(
        PageWidget.fromJson({'id': 'ada/one', 'name': 'One', 'icon': name}),
      );
      // As widget/manifest.go of the server has them
      const names =
          'bolt calendar camera car chart checklist clock day gauge home list '
          'mail money music news person picture plant quote sport star train '
          'video water weather';
      final plain = widgetIcon(null);
      for (final name in names.split(' ')) {
        expect(of(name), isNot(plain), reason: name);
      }
      expect(of('moon'), plain);
    });

    test('takes the widgets made for its zones', () {
      expect(
        [for (final (w, zone) in kit.addable('side_panel', [])) (w.name, zone)],
        [('Date', 'start'), ('Weather', 'start'), ('Calendar', 'body')],
      );
      final photos = [for (var i = 0; i < 4; i++) item('photo', 'cards')];
      expect(
        kit.addable('dashboard', photos).map((a) => a.$1.name),
        isNot(contains('Photo')),
      );
      expect(
        kit.addable('dashboard', [
          for (var i = 0; i < 12; i++) item('date', 'cards'),
        ]),
        isEmpty,
      );
    });

    test('has settings as a whole, and each frame can have others', () {
      const page = ServerPage(
        layout: 'photo_overlay',
        settings: {'backdrop': 'Strong'},
      );
      Spots own(Object? value) => {
        wholePage: (widget: null, settings: {'backdrop': value}),
      };
      Object? now(Spots spots) => kit.pageSettings(page, spots)['backdrop'];
      expect(now(const {}), 'Strong');
      expect(now(own('None')), 'None');
      // Its HTML has other options since
      expect(now(own('Gone')), 'Strong');
      expect(kit.pageSettings(const ServerPage(layout: 'photo_overlay')), {
        'backdrop': 'Medium',
      });
      expect(kit.onPage(page, own('None')).settings, {'backdrop': 'None'});
      expect(
        spotsJson(kit.withPageSettings(page, const {}, {'backdrop': 'None'})),
        spotsJson(own('None')),
      );
      expect(
        kit.withPageSettings(page, own('None'), {'backdrop': 'Strong'}),
        isEmpty,
      );
      expect(kit.pageSettings(const ServerPage(layout: 'dashboard')), isEmpty);
    });

    test('moves widgets among those of their zone', () {
      final items = [
        item('date', 'start', id: 'a'),
        item('photo', 'photo', id: 'b'),
        item('weather', 'start', id: 'c'),
      ];
      String ids(List<PageItem> all) => all.map((i) => i.id).join();
      String zone(PageItem i) => i.zone;
      expect(ids(moveItem(items, 0, 1, zoneOf: zone)), 'cba');
      expect(ids(moveItem(items, 2, -1, zoneOf: zone)), 'cba');
      expect(ids(moveItem(items, 1, 1, zoneOf: zone)), 'abc');
    });

    test('is looked at on a frame that shows it', () {
      final panels = panelsOf([
        for (final (id, width) in [(1, 0), (2, 1200)])
          ServerFrame.fromJson({
            'id': id,
            'width': width,
            'height': 1600,
            'orientation': 'portrait',
          }),
      ]);
      expect(panels.keys, ['2', 'landscape', 'portrait']);
      const on = [(id: 2, name: '', unfinished: false)];
      expect(panelFor(panels, on), '2');
      expect(panelFor(panels, const []), '2');
      expect(shapeOf(panels['2']!), 0.75);
      expect(shapeOf(panels['portrait']!), 0.6);
    });
  });

  group('a card', () {
    test('has a named color or any other', () {
      expect(cardPaint('blue'), const Color(0xFF2A4DB0));
      expect(cardPaint('#8ecae6'), const Color(0xFF8ECAE6));
      expect(cardPaint('nonsense'), const Color(0xFFFFFFFF));
      // Those to offer are of the panel a page is seen on
      expect(colorsFor('spectra6'), cardColors);
      expect(colorsFor('').keys, cardColors.keys);
      expect(colorsFor('bwry').keys, ['white', 'black', 'red', 'yellow']);
      expect(colorsFor('gc16'), hasLength(7));
      expect(colorsFor('gc4').keys, ['white', '#868686', '#383838', 'black']);
      expect(colorsFor('bw').keys, ['white', 'black']);
      expect(isMixed('#868686', 'gc4'), isFalse);
      expect(isMixed('#b2b2b2', 'gc4'), isTrue);
      expect(isMixed('#123123', 'gc16'), isFalse);
      expect(isMixed('blue', 'bwry'), isTrue);
      expect(isMixed('blue'), isFalse);
      expect(isMixed('orange'), isTrue);
      expect(grayOf(cardPaint('orange')), 161);
      expect(hexOf(const Color(0xFF0ECAE6)), '#0ecae6');
    });
  });

  group('settings', () {
    final values = kit.widget('core/ha-values')!;

    test('are missing when empty', () {
      Set<String> missing(WidgetSettings s) => {
        for (final one in missingOf(values.settings, s)) one.key,
      };
      expect(missing({}), {'title', 'entities'});
      expect(missing({'title': '', 'entities': <String>[]}), {
        'title',
        'entities',
      });
      expect(
        missing({
          'title': 'x',
          'entities': ['sensor.a'],
        }),
        isEmpty,
      );
    });

    test('of photos need what to make or fetch', () {
      final photo = kit.widget('core/photo')!;
      bool missing(Map<String, dynamic>? photos) =>
          missingOf(photo.settings, {'photos': photos}).isNotEmpty;
      expect(missing(null), isTrue);
      expect(missing({'source': 'gallery'}), isFalse);
      expect(missing({'source': 'ai_generation', 'ai_prompt': ' '}), isTrue);
      expect(missing({'source': 'ai_generation', 'ai_prompt': 'A'}), isFalse);
      expect(missing({'source': 'url_proxy', 'image_urls': []}), isTrue);
      expect(
        missing({
          'source': 'url_proxy',
          'image_urls': ['https://a.b/c'],
        }),
        isFalse,
      );
    });

    test('say when a number is out of range', () {
      final hours = values.settings[1];
      expect(numberProblem(hours, 0), 'At least 1');
      expect(numberProblem(hours, 49), 'At most 48');
      expect(numberProblem(hours, 5), '');
      expect(numberProblem(hours, null), '');
    });

    test('of a page are only how it looks', () {
      expect(values.look('card').map((s) => s.key), [
        'title',
        'hours',
        'large',
      ]);
      final photo = kit.widget('core/photo')!;
      expect(photo.look('card').map((s) => s.key), ['taken', 'format']);
      expect(photo.look('photo'), isEmpty);
      // On a frame too
      List<String> forFrame(String zone, String layout) => [
        for (final s in kit.settingsOf(
          PageItem(zone: zone, widget: 'core/photo'),
          layout,
        ))
          s.key,
      ];
      expect(forFrame('cards', 'dashboard'), ['photos', 'taken', 'format']);
      expect(forFrame('photo', 'side_panel'), ['photos']);
      // And nothing opens where there is none of them
      final wide = PageWidget.fromJson({
        'id': 'ada/wide',
        'name': 'Wide',
        'sizes': ['card', 'panel'],
        'settings': [
          {
            'key': 'big',
            'type': 'switch',
            'label': 'Large',
            'sizes': ['panel'],
          },
        ],
      });
      bool opens(String zone, String layout) => PageOnFrame(
        data: PagesData(
          kit: PageKit(widgets: [wide], layouts: kit.layouts),
          pages: const [],
          frames: const [],
        ),
        frame: ServerFrame.fromJson(const {'id': 1}),
        page: ServerPage(name: 'Mine', layout: layout),
        spots: const {},
      ).opens(PageItem(zone: zone, widget: wide.id));
      expect(opens('body', 'side_panel'), isTrue);
      expect(opens('cards', 'dashboard'), isFalse);
    });
  });

  group('what a frame has on a page', () {
    final page = ServerPage(
      layout: 'dashboard',
      items: [
        item('photo', 'cards', id: 'p'),
        item('weather', 'cards', id: 'w', settings: {'unit': 'Fahrenheit'}),
        item('calendar', 'cards', id: 'c'),
      ],
    );

    test('starts with what is known of it', () {
      final first = kit.firstSpots(page, nothing);
      expect(first['p']!.settings, {
        'photos': {'source': 'gallery'},
      });
      expect(first['w']!.widget, noWidget);
      expect(first['c']!.widget, noWidget);
      expect(kit.unfinished(page, first), isEmpty);

      // Nothing of a Home Assistant there isn't
      final values = ServerPage(
        layout: 'dashboard',
        items: [item('ha-values', 'cards', id: 'v')],
      );
      final without = PageKit(
        widgets: kit.widgets,
        layouts: kit.layouts,
        homeAssistant: false,
      );
      expect(kit.firstSpots(values, nothing), isEmpty);
      expect(without.firstSpots(values, nothing)['v']!.widget, noWidget);
      expect(kit.offeredOn(values).items, hasLength(1));
      expect(without.offeredOn(values).items, isEmpty);
      expect(without.offeredOn(page).items, hasLength(3));

      final known = kit.firstSpots(page, (
        photos: {'source': 'immich'},
        place: {'lat': 1.0, 'lon': 2.0},
        calendar: {'id': 'me', 'connection_id': 8},
      ));
      expect(known['p']!.settings['photos'], {'source': 'immich'});
      expect(
        known['w'],
        (
          widget: null,
          settings: {
            'place': {'lat': 1.0, 'lon': 2.0},
          },
        ).matching,
      );
      expect(known['c']!.widget, isNull);
    });

    test('keeps only what differs from the page', () {
      final weather = page.items[1];
      expect(
        spotWith(weather, 'core/weather', {
          'unit': 'Fahrenheit',
          'place': {'lat': 1, 'lon': 2},
        }).settings,
        {
          'place': {'lat': 1, 'lon': 2},
        },
      );
      final other = spotWith(weather, 'core/date', {'format': ''});
      expect(other.widget, 'core/date');
      final shown = kit.onPage(page, {
        'w': other,
        'c': (widget: noWidget, settings: {}),
      });
      expect(where(shown.items), [('photo', 'cards'), ('date', 'cards')]);
      // The page's own settings show through
      expect(
        kit.onSpot(page, weather, (widget: null, settings: {'x': 1}))!.settings,
        {'unit': 'Fahrenheit', 'x': 1},
      );
    });

    test('is the page\'s own where another widget no longer suits', () {
      final side = ServerPage(
        layout: 'side_panel',
        items: [item('date', 'start', id: 'd')],
      );
      const spot = (widget: 'core/ha-values', settings: <String, dynamic>{});
      expect(kit.onSpot(side, side.items.single, spot)!.widget, 'core/date');
    });

    test('comes back from JSON as it went', () {
      final spots = spotsFrom({
        'w': {'widget': 'none'},
        'p': {
          'settings': {
            'photos': {'source': 'gallery'},
          },
        },
      });
      expect(spotsJson(spots), {
        'w': {'widget': 'none'},
        'p': {
          'settings': {
            'photos': {'source': 'gallery'},
          },
        },
      });
      expect(
        sameSpots(
          {
            'a': (widget: null, settings: {'x': 1, 'y': 2}),
          },
          {
            'a': (widget: null, settings: {'y': 2, 'x': 1}),
          },
        ),
        isTrue,
      );
      expect(sameSpots(spots, const {}), isFalse);
      expect(sameSpots(null, const {}), isFalse);
    });

    test('takes the place of another frame if it has none', () {
      ServerFrame frame(int id, Map<String, Object?> more) =>
          ServerFrame.fromJson({'id': id, ...more});
      final bare = frame(1, {});
      final other = frame(2, {
        'page_setups': [
          {
            'schedule_id': '',
            'page_id': 1,
            'spots': {
              'w': {
                'settings': {
                  'place': {'lat': 25.0, 'lon': 121.5},
                },
              },
            },
          },
        ],
      });
      expect(frameDataOf(bare, [bare, other]).place, {
        'lat': 25.0,
        'lon': 121.5,
      });
      expect(frameDataOf(bare, [bare]).place, isNull);
    });
  });

  test('photos are picked as for a schedule and back', () {
    const sources = ServerSources(
      connections: [
        ServerConnection(id: 3, source: 'immich', name: 'Home'),
        ServerConnection(id: 4, source: 'immich', name: 'Work'),
      ],
      albums: [
        ServerAlbum(id: 2, name: '', source: 'immich', connectionId: 4),
        ServerAlbum(id: 5, name: '', source: 'immich', connectionId: 4),
      ],
    );
    final other = pickFrom(sources, {
      'source': 'immich',
      'connection_id': 4,
      'album_ids': [2],
    }, {})..source = 'gallery';
    expect(photosFrom(sources, other)['album_ids'], isEmpty);
    for (final photos in <Map<String, dynamic>>[
      {
        'source': 'immich',
        'connection_id': 4,
        'album_ids': [2, 5],
        'rotation_order': 'newest_first',
        'collage': true,
      },
      {
        'source': 'immich',
        'connection_id': null,
        'album_ids': <int>[],
        'rotation_order': 'random',
      },
      {
        'source': 'url_proxy',
        'image_urls': ['https://a.b/c', 'https://a.b/d'],
      },
      {
        'source': 'ai_generation',
        'ai_provider': 'openai',
        'ai_model': 'gpt-image-2',
        'ai_prompt': 'A lighthouse',
      },
    ]) {
      expect(
        photosFrom(sources, pickFrom(sources, photos, {'openai'})),
        photos,
      );
    }
    expect(pickFrom(sources, null, {}).source, 'gallery');
  });

  test('a schedule is changed by another page or setup of it', () {
    ServerPick pick({int page = 1, String source = 'gallery'}) => ServerPick(
      ServerSources.page,
      page: page,
      setups: {
        1: {
          'p': (
            widget: null,
            settings: {
              'photos': {'source': source},
            },
          ),
        },
      },
    );
    expect(pick().sameAs(pick()), isTrue);
    expect(pick().sameAs(pick().copy()), isTrue);
    expect(pick().sameAs(pick(page: 2)), isFalse);
    expect(pick().sameAs(pick(source: 'immich')), isFalse);
  });

  group('HTML', () {
    test('has widgets in the form they have', () {
      expect(
        tagFor(const PageWidget(id: 'core/date', name: '', sizes: ['card'])),
        '<widget type="core/date"></widget>',
      );
      expect(
        tagFor(const PageWidget(id: 'a/b', name: '', sizes: ['overlay'])),
        '<widget type="a/b" form="overlay"></widget>',
      );
      expect(tagFor(), startsWith('<placeholder '));
    });

    test('is searched for the nth of them', () {
      const html = """<style>/* <widget> */</style>
<!-- <placeholder> --><widgets></widgets>
<widget type="a" title="1 > 0"/><Placeholder
  id="b"></placeholder>""";
      String? text(int n) => switch (tagAt(html, n)) {
        (final from, final to) => html.substring(from, to),
        null => null,
      };
      expect(text(0), '<widget type="a" title="1 > 0"/>');
      expect(text(1), '<Placeholder\n  id="b">');
      expect(text(2), isNull);
      expect(text(-1), isNull);
    });

    test('takes its own items unless a frame has others there', () {
      const page = ServerPage(layout: ServerPage.ownHtml, html: '<p></p>');
      expect(page.asWritten, isTrue);
      expect(page.copyWith(name: 'A').asWritten, isTrue);
      // All of them turned off
      expect(page.copyWith(items: const []).asWritten, isFalse);
    });
  });

  test('a frame keeps what it has for what is still on a page', () {
    PageItem item(String id, String widget, {bool open = false}) =>
        PageItem(id: id, zone: 'cards', widget: widget, open: open);
    const own = (widget: null, settings: {'entity': 'sensor.a'});
    const off = (widget: noWidget, settings: <String, Object?>{});
    const put = (widget: 'core/todo', settings: <String, Object?>{});
    final kept = stillThere(
      const {'a': own, 'b': own, 'c': off, 'd': off, 'e': put, 'f': own},
      [
        item('a', 'x'),
        item('b', 'x'),
        item('c', 'x'),
        item('d', 'x', open: true),
        item('e', 'x', open: true),
      ],
      [
        item('a', 'x'),
        item('b', 'y'),
        item('c', 'y'),
        item('d', 'y', open: true),
        item('e', 'y', open: true),
      ],
    );
    expect(kept.keys, ['a', 'd', 'e', 'f']);
  });
}

extension on Spot {
  /// Records compare their maps by identity
  Matcher get matching => predicate<Spot?>(
    (s) => s != null && sameSpots({'': s}, {'': this}),
    'is $this',
  );
}
