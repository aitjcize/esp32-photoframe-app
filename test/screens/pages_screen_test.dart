import 'dart:async';

import 'package:esp32_photoframe_app/providers/server_provider.dart';
import 'package:esp32_photoframe_app/screens/page_editor_screen.dart';
import 'package:esp32_photoframe_app/screens/pages_screen.dart';
import 'package:esp32_photoframe_app/widgets/color_pick.dart';
import 'package:esp32_photoframe_app/widgets/html_field.dart';
import 'package:esp32_photoframe_app/widgets/page_preview.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';

import '../support/fake_frame.dart';
import '../support/fake_pages.dart';
import '../support/fake_server.dart';
import '../support/harness.dart';

/// The pages on the server, and the editor of one.
void main() {
  late FakeServer server;

  setUp(() {
    resetStorage();
    server = FakeServer()
      ..frames = [
        {
          'id': 4,
          'name': 'Study',
          'host': 'study.local',
          'width': 800,
          'height': 480,
          'orientation': 'landscape',
          'page_id': 1,
          'page_setups': [
            {'schedule_id': '', 'page_id': 1, 'spots': {}},
          ],
        },
        {'id': 5, 'name': 'Hall', 'host': 'hall.local', 'page_id': null},
      ]
      ..pages = [
        fakePage(
          1,
          'Morning',
          items: [('a', 'cards', 'core/date'), ('b', 'cards', 'core/weather')],
          devices: [
            {'id': 4, 'name': 'Study', 'unfinished': true},
          ],
        ),
        fakePage(2, 'Spare', items: [('a', 'cards', 'core/date')]),
      ];
  });

  Future<void> open(
    WidgetTester tester, {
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
      const PagesScreen(active: true),
      server: signedIn,
      size: size,
    );
    await tester.pumpAndSettle();
  }

  Future<void> tap(WidgetTester tester, Finder finder) async {
    await tester.ensureVisible(finder.last);
    await tester.pumpAndSettle();
    await tester.tap(finder.last);
    await tester.pumpAndSettle();
  }

  Future<void> menu(WidgetTester tester, String page, String item) async {
    await tap(tester, find.byTooltip('More for $page'));
    await tap(tester, find.text(item));
  }

  Object? sent(String call) => server.bodies[server.calls.lastIndexOf(call)];

  testWidgets('are listed with the frames that show them', (tester) async {
    await open(tester);
    expect(find.text('Morning'), findsOneWidget);
    expect(find.text('On Study'), findsOneWidget);
    expect(find.text('Not all set up on Study'), findsOneWidget);
    expect(find.text('Not on a frame yet'), findsOneWidget);
    expect(find.byType(PagePreview), findsNWidgets(2));
    final asked = sent('POST /api/layout-preview')! as Map;
    expect(asked['width'], 800);
    expect((asked['page'] as Map)['layout'], 'dashboard');
  });

  testWidgets('need a server that has them', (tester) async {
    server.pages = null;
    await open(tester);
    expect(
      find.text('To set up pages here, update your PhotoFrame server.'),
      findsOneWidget,
    );
    expect(find.text('Add page'), findsNothing);
  });

  testWidgets('can be tried again after an error', (tester) async {
    server.failingOnce.add('GET /api/pages');
    await open(tester);
    expect(find.text('it broke'), findsOneWidget);
    await tap(tester, find.text('Try again'));
    expect(find.text('Morning'), findsOneWidget);
  });

  testWidgets('a new one starts from a template', (tester) async {
    await open(tester);
    await tap(tester, find.text('Add page'));
    expect(find.text('Start from'), findsOneWidget);
    await tap(tester, find.text('Photo with info panel'));
    expect(find.text('New page'), findsOneWidget);
    // Not without a name
    await tap(tester, find.text('Save'));
    expect(find.text('Give the page a name'), findsOneWidget);
    await tester.enterText(find.widgetWithText(TextField, 'Name'), 'Desk ');
    await tap(tester, find.text('Save'));
    expect(find.byType(PageEditorScreen), findsNothing);
    expect(find.text('Desk'), findsOneWidget);
    final page = sent('POST /api/pages')! as Map;
    expect(page['name'], 'Desk');
    expect(page['layout'], 'side_panel');
    expect(
      [for (final i in page['items'] as List) (i as Map)['zone']],
      ['photo', 'start', 'start', 'body'],
    );
  });

  testWidgets('a photo on a card can have its date on it', (tester) async {
    server.pages!.add(
      fakePage(3, 'Wall', items: [('p', 'cards', 'core/photo')]),
    );
    await open(tester);
    await tap(tester, find.text('Wall'));
    final preview = find.byType(PagePreview);
    await tester.tapAt(tester.getTopLeft(preview) + const Offset(40, 40));
    await tester.pumpAndSettle();
    expect(find.text('Date format'), findsNothing);
    await tap(tester, find.text('When the photo was taken'));
    expect(find.text('Date format'), findsOneWidget);
    await tap(tester, find.text('Save'));
    final page = sent('PUT /api/pages/3')! as Map;
    expect(((page['items'] as List).single as Map)['settings'], {
      'taken': true,
    });
  });

  testWidgets('a widget is changed with the preview in view', (tester) async {
    await open(tester);
    await tap(tester, find.text('Morning'));
    // A tap on the picture picks what is there
    final preview = find.byType(PagePreview);
    await tester.tapAt(tester.getTopRight(preview) + const Offset(-20, 40));
    await tester.pumpAndSettle();
    expect(find.text('The weather today'), findsOneWidget);
    expect(
      find.text('Chosen on each frame that shows the page: place.'),
      findsOneWidget,
    );
    await tap(tester, find.text('Card size'));
    await tap(tester, find.text('Short'));
    expect(
      find.textContaining('two have the space of a small'),
      findsOneWidget,
    );
    await tap(tester, find.text('Card size'));
    await tap(tester, find.text('Wide'));
    await tap(tester, find.byTooltip('Blue').first);
    await tester.ensureVisible(find.text('Unit'));
    await tap(tester, find.text('Unit'));
    await tap(tester, find.text('Fahrenheit'));
    await tap(tester, find.byTooltip('Move forward'));
    final shown = sent('POST /api/layout-preview')! as Map;
    expect(((shown['page'] as Map)['items'] as List).first, {
      'id': '2', // Made up for the preview
      'zone': 'cards',
      'widget': 'core/weather',
      'size': 'wide',
      'color': 'blue',
      'settings': {'unit': 'Fahrenheit'},
    });
    await tap(tester, find.text('Save'));
    final page = sent('PUT /api/pages/1')! as Map;
    // The same ones, so frames keep what they have there
    expect(
      [for (final i in page['items'] as List) (i as Map)['id']],
      ['b', 'a'],
    );
  });

  testWidgets('a card has colors for its text and what stands out', (
    tester,
  ) async {
    await open(tester);
    await tap(tester, find.text('Morning'));
    await tap(tester, find.widgetWithText(ListTile, 'Date'));
    Finder swatch(String group, String name) => find.descendant(
      of: find.byWidgetPredicate((w) => w is ColorPick && w.label == group),
      matching: find.byTooltip(name),
    );
    Future<void> choose(String group, String name) async {
      await tester.ensureVisible(swatch(group, name));
      await tap(tester, swatch(group, name));
    }

    // One below the other, with a note or without
    final left = tester.getTopLeft(find.text('Card color')).dx;
    for (final label in ['Text color', 'Weekday color']) {
      expect(tester.getTopLeft(find.text(label)).dx, left, reason: label);
    }
    await choose('Card color', 'White');
    await choose('Text color', 'Yellow');
    expect(find.text('Hard to read on this card.'), findsOneWidget);
    await choose('Text color', 'Blue');
    expect(find.text('Hard to read on this card.'), findsNothing);
    await choose('Weekday color', 'Green');
    await tap(tester, find.text('Save'));
    final page = sent('PUT /api/pages/1')! as Map;
    final item = (page['items'] as List).first as Map;
    expect(
      [item['color'], item['text_color'], item['accent_color']],
      ['white', 'blue', 'green'],
    );
  });

  testWidgets('a card takes any color', (tester) async {
    await open(tester);
    await tap(tester, find.text('Morning'));
    await tap(tester, find.widgetWithText(ListTile, 'Date'));
    bool picked(String name) => tester
        .widgetList<Semantics>(find.byType(Semantics))
        .firstWhere((s) => s.properties.label == 'Card color: $name')
        .properties
        .selected!;
    Finder of(String name) => find.byTooltip(name).first;
    await tap(tester, of('Orange'));
    expect(picked('Orange'), isTrue);
    expect(picked('Another color'), isFalse);
    await tap(tester, of('Another color'));
    // Of white, which has no hue
    final code = find.widgetWithText(TextField, 'Color code');
    await tester.enterText(code, 'ffffff');
    await tester.drag(find.byType(Slider).first, const Offset(60, 0));
    await tester.pumpAndSettle();
    expect(tester.widget<TextField>(code).controller!.text, isNot('FFFFFF'));
    await tester.enterText(code, '#8ecae6');
    await tester.pumpAndSettle();
    await tap(tester, find.text('Use this color'));
    expect(find.textContaining('mixes this color'), findsOneWidget);
    await tap(tester, find.text('Save'));
    final page = sent('PUT /api/pages/1')! as Map;
    expect(((page['items'] as List).first as Map)['color'], '#8ecae6');
  });

  testWidgets('a card seen on a frame in grays has any gray', (tester) async {
    server.frames.first['display_type'] = 'gc4';
    await open(tester);
    await tap(tester, find.text('Morning'));
    await tap(tester, find.widgetWithText(ListTile, 'Date'));
    expect(find.byTooltip('Orange'), findsNothing);
    expect(find.byTooltip('Another color'), findsNothing);
    expect(find.byTooltip('Gray 53%'), findsNWidgets(3));
    await tap(tester, find.byTooltip('Another gray').first);
    expect(find.text('Hue'), findsNothing);
    // It begins with what the card's red is there
    final slider = tester.widget<Slider>(find.byType(Slider));
    expect(slider.value, closeTo(66 / 255, 0.01));
    slider.onChanged!(200 / 255);
    await tester.pumpAndSettle();
    await tap(tester, find.text('Use this gray'));
    expect(find.textContaining('from dots of its own'), findsOneWidget);
    await tap(tester, find.byTooltip('Gray 22%').at(1));
    await tap(tester, find.byTooltip('Another gray').last);
    tester.widget<Slider>(find.byType(Slider)).onChanged!(0);
    await tester.pumpAndSettle();
    await tap(tester, find.text('Use this gray'));
    await tap(tester, find.text('Save'));
    final page = sent('PUT /api/pages/1')! as Map;
    final item = (page['items'] as List).first as Map;
    expect(
      [item['color'], item['text_color'], item['accent_color']],
      ['#c8c8c8', '#383838', 'black'],
    );
  });

  testWidgets('a widget is added and has to be finished', (tester) async {
    await open(tester);
    await tap(tester, find.text('Morning'));
    await tap(tester, find.text('Add widget'));
    await tap(tester, find.text('Values'));
    await tap(tester, find.text('Save'));
    expect(find.text('Needed for this widget'), findsOneWidget);
    expect(find.text('Not finished: Values'), findsOneWidget);
    expect(server.calls, isNot(contains('PUT /api/pages/1')));
    await tester.enterText(find.widgetWithText(TextField, 'Title'), 'Inside');
    await tester.enterText(find.widgetWithText(TextField, 'Hours'), '99');
    await tester.pumpAndSettle();
    expect(find.text('At most 48'), findsOneWidget);
    await tester.enterText(find.widgetWithText(TextField, 'Hours'), '5');
    await tap(tester, find.text('Large numbers'));
    await tap(tester, find.text('Save'));
    final page = sent('PUT /api/pages/1')! as Map;
    expect(((page['items'] as List).last as Map)['settings'], {
      'title': 'Inside',
      'hours': 5,
      'large': true,
    });
  });

  testWidgets('a number is picked from a list, with a default', (tester) async {
    server.pages!.first['items'] = [
      {'id': 'c', 'zone': 'cards', 'widget': 'core/calendar'},
    ];
    await open(tester);
    await tap(tester, find.text('Morning'));
    await tap(tester, find.text('Calendar'));
    final row = find.widgetWithText(ListTile, 'Events to show');
    Finder says(String text) =>
        find.descendant(of: row, matching: find.text(text));
    expect(says('5'), findsOneWidget);
    await tap(tester, row);
    await tap(tester, find.text('Automatic'));
    expect(says('Automatic'), findsOneWidget);
    await tap(tester, find.text('Save'));
    final page = sent('PUT /api/pages/1')! as Map;
    expect(((page['items'] as List).single as Map)['settings'], {'max': 0});
  });

  testWidgets('the page as a whole has settings, not another layout', (
    tester,
  ) async {
    server.pages!.first
      ..['layout'] = 'photo_overlay'
      ..['settings'] = {'backdrop': 'Strong'}
      ..['items'] = [
        {'id': 'a', 'zone': 'start', 'widget': 'core/date'},
      ];
    await open(tester);
    await tap(tester, find.text('Morning'));
    expect(find.text('Layout'), findsNothing);
    expect(find.text('Strong'), findsOneWidget);
    await tap(tester, find.text('Backdrop'));
    await tap(tester, find.text('None'));
    await tap(tester, find.text('Save'));
    final saved = sent('PUT /api/pages/1')! as Map;
    expect(saved['layout'], 'photo_overlay');
    expect(saved['settings'], {'backdrop': 'None'});
  });

  testWidgets('widgets of Home Assistant need it connected', (tester) async {
    server.homeAssistant = false;
    await open(tester);
    await tap(tester, find.text('Morning'));
    await tap(tester, find.text('Add widget'));
    expect(find.text('Values'), findsNothing);
    await tap(tester, find.text('Connect Home Assistant'));
    await tester.enterText(
      find.widgetWithText(TextField, 'Home Assistant address'),
      'ha.local:8123',
    );
    await tester.enterText(find.widgetWithText(TextField, 'Access token'), 't');
    await tester.pumpAndSettle();
    await tap(tester, find.widgetWithText(FilledButton, 'Save'));
    await tester.pageBack();
    await tester.pumpAndSettle();
    // Back at the choice, with them
    expect(find.text('Connect Home Assistant'), findsNothing);
    await tap(tester, find.text('Values'));
    expect(find.widgetWithText(AppBar, 'Values'), findsOneWidget);
  });

  testWidgets('Home Assistant connected elsewhere is noticed', (tester) async {
    server.homeAssistant = false;
    await open(tester);
    await tap(tester, find.text('Morning'));
    server.homeAssistant = true;
    await tap(tester, find.text('Add widget'));
    await tap(tester, find.text('Connect Home Assistant'));
    expect(find.text('Access token'), findsNothing);
    expect(find.text('Values'), findsOneWidget);
  });

  testWidgets('a long list goes on where a card is dragged to its edge', (
    tester,
  ) async {
    server.pages!.first['items'] = [
      for (var i = 0; i < 9; i++)
        {
          'id': '$i',
          'zone': 'cards',
          'widget': i == 0 ? 'core/weather' : 'core/date',
        },
    ];
    await open(tester, size: const Size(420, 800));
    await tap(tester, find.text('Morning'));
    final list = find.byType(ListView);
    final row = find.widgetWithText(ListTile, 'Weather');
    await tester.scrollUntilVisible(
      row,
      50,
      scrollable: find
          .descendant(of: list, matching: find.byType(Scrollable))
          .first,
    );
    await tester.pumpAndSettle();
    final at = tester.state<ScrollableState>(
      find.descendant(of: list, matching: find.byType(Scrollable)).first,
    );
    final before = at.position.pixels;
    final hold = await tester.startGesture(tester.getCenter(row));
    await tester.pump(const Duration(milliseconds: 400));
    await hold.moveTo(tester.getRect(list).bottomCenter - const Offset(0, 8));
    for (var i = 0; i < 20; i++) {
      await tester.pump(const Duration(milliseconds: 50));
    }
    expect(at.position.pixels, greaterThan(before));
    // Also once the list that it came from is gone
    tester.widget<PagePreview>(find.byType(PagePreview)).onPick!('1');
    await tester.pump();
    await hold.moveBy(const Offset(0, -20));
    await tester.pump();
    expect(tester.takeException(), isNull);
    await hold.up();
    await tester.pumpAndSettle();
  });

  testWidgets('nothing is added when Home Assistant stays away', (
    tester,
  ) async {
    server.homeAssistant = false;
    await open(tester);
    await tap(tester, find.text('Morning'));
    await tap(tester, find.text('Edit as HTML'));
    await tap(tester, find.text('Insert'));
    await tap(tester, find.text('Connect Home Assistant'));
    await tester.pageBack();
    await tester.pumpAndSettle();
    expect(find.text('Back to the widgets'), findsOneWidget);
  });

  testWidgets('cards are dragged to another place', (tester) async {
    server.pages!.first['items'] = [
      for (final id in ['date', 'weather', 'ha-values'])
        {
          'id': id,
          'zone': 'cards',
          'widget': 'core/$id',
          'settings': {'title': 'Rooms'},
        },
    ];
    await open(tester);
    await tap(tester, find.text('Morning'));
    Future<void> drag(Offset from, Offset to) async {
      final hold = await tester.startGesture(from);
      await tester.pump(const Duration(milliseconds: 400));
      await hold.moveTo(Offset.lerp(from, to, 0.5)!);
      await tester.pump();
      await hold.moveTo(to);
      await tester.pump();
      await hold.up();
      await tester.pump(const Duration(seconds: 1));
      await tester.pumpAndSettle();
    }

    // On the picture, from the left to the right
    final picture = tester.getRect(find.byType(PagePreview));
    await drag(
      picture.centerLeft + const Offset(20, 0),
      picture.centerRight - const Offset(20, 0),
    );
    // And in the list
    Finder row(String name) => find.widgetWithText(ListTile, name);
    await tester.ensureVisible(row('Values'));
    await tester.pumpAndSettle();
    await drag(
      tester.getCenter(row('Values')),
      tester.getCenter(row('Weather')),
    );
    await tap(tester, find.text('Save'));
    expect(
      [
        for (final i in (sent('PUT /api/pages/1')! as Map)['items'] as List)
          (i as Map)['widget'],
      ],
      ['core/ha-values', 'core/weather', 'core/date'],
    );
  });

  testWidgets('says what does not fit', (tester) async {
    server.pages!.first['items'] = [
      for (var i = 0; i < 5; i++)
        {'id': '$i', 'zone': 'cards', 'widget': 'core/date'},
    ];
    await open(tester);
    await tap(tester, find.text('Morning'));
    expect(find.textContaining("Date don't fit here."), findsOneWidget);
  });

  testWidgets('a widget is removed', (tester) async {
    await open(tester);
    await tap(tester, find.text('Morning'));
    await tap(tester, find.widgetWithText(ListTile, 'Weather'));
    await tap(tester, find.text('Remove'));
    expect(find.widgetWithText(ListTile, 'Weather'), findsNothing);
    await tap(tester, find.text('Save'));
    expect((sent('PUT /api/pages/1')! as Map)['items'], hasLength(1));
  });

  testWidgets('a tap on a preview from before means what was there', (
    tester,
  ) async {
    await open(tester);
    await tap(tester, find.text('Morning'));
    final preview = find.byType(PagePreview);
    final left = tester.getTopLeft(preview) + const Offset(20, 40);
    final right = tester.getTopRight(preview) + const Offset(-20, 40);
    // The next one takes its time
    final gate = Completer<void>();
    server.gates['POST /api/layout-preview'] = gate.future;
    Future<void> soon() async {
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
    }

    await tester.tapAt(right);
    await soon();
    await tester.tap(find.byTooltip('Move forward'));
    await soon();
    await tester.tapAt(left);
    await soon();
    expect(find.text('The day it is'), findsOneWidget);
    await tester.ensureVisible(find.text('Remove'));
    await tester.tap(find.text('Remove'));
    await soon();
    // It is gone
    await tester.tapAt(left);
    await soon();
    expect(tester.takeException(), isNull);
    expect(find.text('Edit page'), findsOneWidget);
    gate.complete();
    await tester.pumpAndSettle();
  });

  testWidgets('another server is asked anew', (tester) async {
    server.pages = null;
    await open(tester);
    expect(find.textContaining('update your PhotoFrame'), findsOneWidget);
    server.pages = [fakePage(1, 'Morning')];
    final provider = tester
        .element(find.byType(PagesScreen))
        .read<ServerProvider>();
    await provider.disconnect();
    await tester.pump();
    final gate = Completer<void>();
    server.gates['GET /api/pages'] = gate.future;
    await provider.connect('nas.local', 'admin', 'pw');
    await tester.pump();
    expect(find.textContaining('update your PhotoFrame'), findsNothing);
    expect(find.byType(CircularProgressIndicator), findsOneWidget);
    gate.complete();
    await tester.pumpAndSettle();
    expect(find.text('Morning'), findsOneWidget);
  });

  testWidgets('changes are not lost by going back', (tester) async {
    await open(tester);
    await tap(tester, find.text('Morning'));
    await tap(tester, find.widgetWithText(ListTile, 'Weather'));
    await tap(tester, find.byTooltip('Blue'));
    await tester.pageBack();
    await tester.pumpAndSettle();
    expect(find.text('Edit page'), findsOneWidget);
    await tester.pageBack();
    await tester.pumpAndSettle();
    expect(find.text('Discard your changes?'), findsOneWidget);
    await tap(tester, find.text('Cancel'));
    expect(find.text('Edit page'), findsOneWidget);
    await tester.pageBack();
    await tester.pumpAndSettle();
    await tap(tester, find.text('Discard'));
    expect(find.byType(PageEditorScreen), findsNothing);
    expect(server.calls, isNot(contains('PUT /api/pages/1')));
  });

  testWidgets('a page is duplicated, shown and deleted', (tester) async {
    await open(tester);
    await menu(tester, 'Morning', 'Duplicate');
    expect(find.text('Morning copy'), findsOneWidget);

    await menu(tester, 'Morning', 'Show now on…');
    // Only a frame that has something for it
    expect(find.text('Hall'), findsNothing);
    await tap(tester, find.text('Study'));
    expect(sent('POST /api/devices/4/push'), {'page_id': 1});
    expect(find.text('Study shows the page'), findsOneWidget);

    await tap(tester, find.byTooltip('More for Spare'));
    expect(find.text('Show now on…'), findsNothing);
    await tap(tester, find.text('Delete'));
    await tap(tester, find.widgetWithText(FilledButton, 'Delete'));
    expect(find.text('Spare'), findsNothing);

    server.inUse = 'this page is shown on: Study';
    await menu(tester, 'Morning', 'Delete');
    await tap(tester, find.widgetWithText(FilledButton, 'Delete'));
    expect(find.text('this page is shown on: Study'), findsOneWidget);
    expect(find.text('Morning'), findsOneWidget);
  });

  testWidgets('a preview drawn a while ago is drawn again', (tester) async {
    server.pages = [server.pages!.first];
    final fresh = <bool>[];
    server.onPreview = (asked) {
      fresh.add(asked['fresh'] == true);
      return jsonAnswer({...fakePreview(asked), 'old': !fresh.last});
    };
    await open(tester);
    expect(fresh, [false, true]);
  });

  testWidgets('what is wrong with a page is said', (tester) async {
    await open(tester);
    await tap(tester, find.text('Morning'));
    server.onPreview = (_) => jsonAnswer({'error': 'too much'}, 400);
    await tap(tester, find.widgetWithText(ListTile, 'Weather'));
    await tap(tester, find.byTooltip('Blue'));
    expect(find.text('too much'), findsOneWidget);
    server.onPreview = null;
    await tap(tester, find.byTooltip('Red'));
    expect(find.text('too much'), findsNothing);
  });

  testWidgets('have room for large and small text', (tester) async {
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    for (final (scale, pages) in [
      (2.0, server.pages!),
      (0.8, [server.pages!.last]),
    ]) {
      tester.platformDispatcher.textScaleFactorTestValue = scale;
      server.pages = pages;
      await open(tester);
      expect(find.text('Spare'), findsOneWidget);
      expect(tester.takeException(), isNull);
      await tap(tester, find.text('Add page'));
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
    }
  });

  testWidgets('fit a phone held sideways and a tablet', (tester) async {
    for (final size in const [
      Size(780, 360),
      Size(1100, 800),
      Size(320, 560),
    ]) {
      await open(tester, size: size);
      await tap(tester, find.text('Morning'));
      expect(tester.takeException(), isNull, reason: '$size');
      final weather = find.widgetWithText(ListTile, 'Weather');
      await tester.scrollUntilVisible(
        weather,
        80,
        // Not that of the name
        scrollable: find
            .descendant(
              of: find.byType(ListView).last,
              matching: find.byType(Scrollable),
            )
            .first,
      );
      await tap(tester, weather);
      expect(tester.takeException(), isNull, reason: '$size');
      await tester.pumpWidget(const SizedBox());
    }
  });

  testWidgets('a page is written in HTML', (tester) async {
    await open(tester);
    await tap(tester, find.text('Add page'));
    await tap(tester, find.text('Your own HTML'));
    Map<dynamic, dynamic> asked() =>
        (server.bodies.last! as Map)['page'] as Map;
    expect(asked()['html'], contains('<placeholder '));
    expect(asked().containsKey('items'), isFalse, reason: 'it has its own');
    expect(find.text('Layout'), findsNothing);
    final field = find.widgetWithText(TextField, 'HTML');
    TextEditingController html() => tester.widget<TextField>(field).controller!;

    server.onPreview = (asked) => jsonAnswer({
      ...fakePreview(asked),
      'unseen': ['side'],
    });
    await tester.enterText(field, '${html().text} ');
    await tester.pump();
    await tester.pump(const Duration(seconds: 1));
    await tester.pumpAndSettle();
    expect(
      find.textContaining('Takes no space here: Beside the photo'),
      findsOneWidget,
    );
    server.onPreview = null;

    // What is wrong leads to its line
    final wrong = find.text('Line 2: not so');
    int marked() => tester.widget<HtmlField>(find.byType(HtmlField)).wrong;
    server.onPreview = (_) => jsonAnswer({'error': 'Line 2: not so'}, 400);
    await tester.enterText(field, '${html().text} ');
    await tester.pump();
    await tester.pump(const Duration(seconds: 1));
    await tester.pumpAndSettle();
    expect(marked(), 2);
    await tap(tester, wrong);
    expect(
      html().selection.textInside(html().text),
      html().text.split('\n')[1],
    );
    server.onPreview = null;
    await tester.enterText(field, html().text.trimRight());
    await tester.pump();
    await tester.pump(const Duration(seconds: 1));
    await tester.pumpAndSettle();
    expect(wrong, findsNothing);
    expect(marked(), 0);

    // A tap on the picture finds it in there
    final preview = find.byType(PagePreview);
    await tester.tapAt(tester.getTopRight(preview) + const Offset(-20, 40));
    await tester.pumpAndSettle();
    expect(
      html().selection.textInside(html().text),
      startsWith('<placeholder id="side"'),
    );

    await tester.ensureVisible(field);
    await tester.enterText(field, '<p>AB</p>');
    html().selection = const TextSelection.collapsed(offset: 4);
    await tap(tester, find.text('Insert'));
    await tap(tester, find.text('Weather'));
    const written = '<p>A<widget type="core/weather"></widget>B</p>';
    expect(html().text, written);
    await tap(tester, find.text('Insert'));
    await tap(tester, find.text('Setting'));
    expect(
      html().text,
      contains('</widget><setting id="heading" type="choice"'),
    );
    await tester.enterText(field, written);
    await tester.enterText(find.widgetWithText(TextField, 'Name'), 'Mine');
    await tap(tester, find.text('Save'));
    final saved = server.pages!.last;
    expect(saved['layout'], 'html');
    expect(saved['html'], written);
    expect(saved.containsKey('items'), isFalse);
  });

  testWidgets('a line that is wrong comes into view, and so does a widget', (
    tester,
  ) async {
    await open(tester);
    await tap(tester, find.text('Add page'));
    await tap(tester, find.text('Your own HTML'));
    final field = find.widgetWithText(TextField, 'HTML');
    final lines = List.filled(200, '<p></p>')
      ..[1] = '<widget id="a" type="core/date"></widget>';
    server.onPreview = (_) => jsonAnswer({'error': 'Line 150: not so'}, 400);
    await tester.enterText(field, lines.join('\n'));
    await tester.pump();
    await tester.pump(const Duration(seconds: 1));
    await tester.pumpAndSettle();

    final options = find.ancestor(of: field, matching: find.byType(ListView));
    void expectSeen(int line) {
      final written = tester.allRenderObjects
          .whereType<RenderEditable>()
          .firstWhere((r) => r.plainText.contains('core/date'));
      final at = (line - 1) * 8 + (line > 2 ? lines[1].length - 7 : 0);
      final y = written
          .localToGlobal(
            written.getLocalRectForCaret(TextPosition(offset: at)).center,
          )
          .dy;
      final seen = tester.getRect(options);
      expect(y, inInclusiveRange(seen.top, seen.bottom), reason: '$line');
    }

    // Also while it is being written in
    await tester.tap(find.text('Line 150: not so'));
    await tester.pumpAndSettle();
    expectSeen(150);
    tester.widget<PagePreview>(find.byType(PagePreview)).onPick!('a');
    await tester.pumpAndSettle();
    expectSeen(2);
    await tester.tap(find.text('Line 150: not so'));
    await tester.pumpAndSettle();
    expectSeen(150);
  });

  testWidgets('a page goes on as HTML, and back until that is saved', (
    tester,
  ) async {
    await open(tester);
    await tap(tester, find.text('Morning'));
    await tap(tester, find.text('Edit as HTML'));
    final field = find.widgetWithText(TextField, 'HTML');
    expect(field, findsOneWidget);
    expect(find.text('Add widget'), findsNothing);
    await tester.pump(const Duration(seconds: 1));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Back to the widgets'));
    await tester.pump();
    // The picture is still the one of the HTML
    final before = tester.widget<PagePreview>(find.byType(PagePreview));
    before.onPick!('when');
    await tester.pumpAndSettle();
    expect(field, findsNothing);
    expect(find.widgetWithText(ListTile, 'Weather'), findsOneWidget);
    await tap(tester, find.text('Edit as HTML'));
    // What was written in it stays, with the widgets in that
    final made = tester.widget<TextField>(field).controller!.text;
    await tester.enterText(field, '<p>Mine</p>$made');
    await tap(tester, find.text('Back to the widgets'));
    expect(field, findsNothing);
    expect(find.text('Add widget'), findsNothing);
    expect(find.widgetWithText(ListTile, 'Date'), findsOneWidget);
    await tap(tester, find.text('Edit as HTML'));
    expect(
      tester.widget<TextField>(field).controller!.text,
      '<p>Mine</p>$made',
    );
    await tester.enterText(field, made);
    await tap(tester, find.text('Save'));
    expect(server.pages!.first['html'], contains('core/date'));

    // It is that from now on, and so is a copy
    await menu(tester, 'Morning', 'Duplicate');
    expect(server.pages!.last['html'], server.pages!.first['html']);
    expect(server.pages!.last.containsKey('items'), isFalse);
    for (final body in server.bodies.whereType<Map>()) {
      if (body['page'] case {'html': String _} && final Map asked) {
        expect(asked.containsKey('items'), isFalse, reason: 'it has its own');
      }
    }
    await tap(tester, find.text('Morning'));
    expect(field, findsNothing);
    expect(find.text('Edit as HTML'), findsOneWidget);
  });

  testWidgets('a page of HTML has a list of its widgets, and only their tags '
      'change', (tester) async {
    const html =
        '<setting id="look" type="choice" label="Look" '
        'options="Light, Dark"></setting>\n<h1>Hi</h1>\n'
        '<widget id="top" type="core/date"></widget>\n'
        '<widget id="low" type="core/date" format="2006"></widget>\n'
        '<placeholder id="side" label="Side"></placeholder>';
    server.pages = [
      {...fakePage(1, 'Mine'), 'layout': 'html', 'html': html}..remove('items'),
    ];
    await open(tester);
    await tap(tester, find.text('Mine'));
    expect(find.widgetWithText(TextField, 'HTML'), findsNothing);
    expect(find.text('Tap a widget to change it'), findsOneWidget);
    // Two of the same are told apart
    expect(find.widgetWithText(ListTile, 'top'), findsOneWidget);
    await tap(tester, find.text('Look'));
    await tap(tester, find.text('Dark').last);

    await tap(tester, find.widgetWithText(ListTile, 'low'));
    expect(find.text('Card size'), findsNothing);
    expect(find.textContaining('What is behind it'), findsOneWidget);
    await tap(tester, find.byTooltip('Blue').first);
    await tap(tester, find.text('Text size'));
    await tap(tester, find.text('150%'));
    await tap(tester, find.text('Show in the HTML'));
    final field = find.widgetWithText(TextField, 'HTML');
    final text = tester.widget<TextField>(field).controller!;
    expect(
      text.selection.textInside(text.text),
      '<widget id="low" type="core/date" format="2006" color="blue" '
      'scale="1.5">',
    );
    await tap(tester, find.text('Back to the widgets'));

    // A picture of before what was written is gone by its IDs, and by where
    // it is for one without
    final written = text.text;
    String? picked() =>
        tester.widget<PagePreview>(find.byType(PagePreview)).picked;
    Future<void> press(String id) async {
      tester.widget<PagePreview>(find.byType(PagePreview)).onPick!(id);
      await tester.pumpAndSettle();
    }

    await tap(tester, find.text('Edit as HTML'));
    text.text = '<widget id="new" type="core/date"></widget>$written';
    await press('low');
    expect(
      text.selection.textInside(text.text),
      startsWith('<widget id="low"'),
    );
    // One that is gone isn't the one picked
    await tester.enterText(field, '<p>Hi</p>');
    await tester.pump();
    expect(picked(), isNull);
    await tester.enterText(field, written);
    await tester.pumpAndSettle();
    await tap(tester, find.text('Back to the widgets'));
    await press('gone');
    expect(picked(), isNull);

    // From the picture, by what the server found in the HTML
    tester.widget<PagePreview>(find.byType(PagePreview)).onPick!('side');
    await tester.pumpAndSettle();
    expect(find.text('Side'), findsWidgets);
    await tester.enterText(
      find.widgetWithText(TextFormField, 'Name'),
      'On the side',
    );
    await tap(tester, find.text('Starts with'));
    await tap(tester, find.text('Weather').last);
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(find.text('Starts with Weather'), findsOneWidget);
    await tap(tester, find.text('Save'));
    expect(
      server.pages!.single['html'],
      html
          .replaceFirst('Dark"', 'Dark" default="Dark"')
          .replaceFirst('"2006"', '"2006" color="blue" scale="1.5"')
          .replaceFirst('"Side"', '"On the side" type="core/weather"'),
    );
  });

  testWidgets('a server without pages of HTML is not asked for any', (
    tester,
  ) async {
    server.widgets = {
      ...fakeWidgets,
      'layouts': [
        for (final l in fakeWidgets['layouts']! as List)
          if (l['id'] != 'html') l,
      ],
    };
    await open(tester);
    await tap(tester, find.text('Morning'));
    expect(find.text('Add widget'), findsOneWidget);
    expect(find.text('Edit as HTML'), findsNothing);
    await tester.pageBack();
    await tester.pumpAndSettle();
    await tap(tester, find.text('Add page'));
    expect(find.text('Your own HTML', skipOffstage: false), findsNothing);
  });
}
