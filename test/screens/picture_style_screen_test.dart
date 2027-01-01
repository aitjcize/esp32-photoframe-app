import 'dart:async';
import 'dart:io';

import 'package:cached_network_image/cached_network_image.dart';
import 'package:esp32_photoframe_app/models/server.dart';
import 'package:esp32_photoframe_app/providers/server_provider.dart';
import 'package:esp32_photoframe_app/screens/picture_style_screen.dart';
import 'package:esp32_photoframe_app/screens/place_search_screen.dart';
import 'package:esp32_photoframe_app/widgets/style_preview.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import '../support/fake_frame.dart';
import '../support/fake_server.dart';
import '../support/harness.dart';

/// What the server writes on the pictures of a frame, and where.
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
          'ai_prompt': 'A lighthouse',
          'use_device_parameter': true,
        },
      ]
      ..connections = [
        {'id': 8, 'source': 'google_calendar', 'name': 'ada'},
      ]
      ..calendars = {
        8: [
          {'id': 'fam', 'summary': 'Family', 'primary': false},
          {'id': 'me', 'summary': 'Ada', 'primary': true},
        ],
      }
      ..places = [
        {
          'name': 'Taipei',
          'region': 'Taipei City',
          'country': 'Taiwan',
          'lat': 25.05,
          'lon': 121.53,
        },
      ];
  });

  Future<void> open(WidgetTester tester) async {
    final signedIn = ServerProvider(
      client: server.client,
      now: () => server.now,
    );
    await signedIn.connect('nas.local', 'admin', 'pw');
    await pumpScreen(
      tester,
      providerFor(FakeFrame()),
      PictureStyleScreen(
        frame: ServerFrame.fromJson(server.frames.first.cast()),
      ),
      server: signedIn,
    );
    await tester.pumpAndSettle();
  }

  Future<void> tap(WidgetTester tester, String text) async {
    await tester.scrollUntilVisible(
      find.text(text),
      120,
      scrollable: find.byType(Scrollable).last,
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text(text));
    await tester.pumpAndSettle();
  }

  bool on(WidgetTester tester, String text) => tester
      .widget<SwitchListTile>(find.widgetWithText(SwitchListTile, text))
      .value;
  PictureStyle shown(WidgetTester tester) =>
      tester.widget<StylePreview>(find.byType(StylePreview)).style;
  Map<String, Object?> frame() => server.frames.single;

  testWidgets('shows a change at once and keeps the other settings', (
    tester,
  ) async {
    await open(tester);
    expect(find.text('Layout'), findsNothing);
    await tap(tester, "Today's date");
    expect(on(tester, "Today's date"), isTrue);
    expect(shown(tester).date, isTrue);
    await tap(tester, 'Collage');
    expect(frame(), containsPair('show_date', true));
    expect(frame(), containsPair('enable_collage', true));
    expect(frame(), containsPair('ai_prompt', 'A lighthouse'));
    expect(frame(), containsPair('use_device_parameter', true));
  });

  testWidgets('leaves collages to the photo sources where they have them', (
    tester,
  ) async {
    frame()
      ..['page_id'] = null
      ..['source'] = '';
    await open(tester);
    expect(find.text("Today's date"), findsOneWidget);
    expect(find.text('Collage'), findsNothing);
    // Its own can't be chosen in the app
    frame()['source'] = 'immich';
    await open(tester);
    await tap(tester, 'Collage');
    expect(frame(), containsPair('enable_collage', true));
  });

  testWidgets('says that it is not for pages', (tester) async {
    const page = 'not on a page';
    await open(tester);
    expect(find.textContaining(page), findsNothing);
    frame()['schedule_bindings'] = [
      {'schedule_id': '00000001', 'source': 'page', 'page_id': 3},
    ];
    await open(tester);
    expect(find.textContaining(page), findsOneWidget);
  });

  testWidgets('is shown on the photo this frame shows, not another', (
    tester,
  ) async {
    ImageProvider? photo() =>
        tester.widget<StylePreview>(find.byType(StylePreview)).photo;
    await open(tester);
    expect(photo(), const AssetImage('assets/sample.jpg'));
    frame()['photo_at'] = '2026-12-26T01:00:00Z';
    server.frames.add({
      ...frame(),
      'id': 5,
      'photo_at': '2026-12-26T02:00:00Z',
    });
    await open(tester);
    expect(
      (photo()! as CachedNetworkImageProvider).url,
      endsWith('/api/devices/4/photo?at=2026-12-26T01%3A00%3A00Z'),
    );
  });

  testWidgets('offers the layouts for the way the frame hangs', (tester) async {
    frame()['show_date'] = true;
    await open(tester);
    expect(find.text('Info strip'), findsNothing);
    await tap(tester, 'Side panel');
    expect(frame()['layout'], PictureStyle.sidePanel);
    expect(shown(tester).layout, PictureStyle.sidePanel);
  });

  testWidgets('and those of an upright one', (tester) async {
    frame().addAll({'show_date': true, 'orientation': 'portrait'});
    await open(tester);
    expect(find.text('Side panel'), findsNothing);
    await tap(tester, 'Info strip');
    expect(frame()['layout'], PictureStyle.infoStrip);
  });

  testWidgets('says so and goes back when the server refuses', (tester) async {
    await open(tester);
    server.failing.add('PUT /api/devices/4');
    await tap(tester, "Today's date");
    expect(find.text('Not saved: it broke'), findsOneWidget);
    expect(on(tester, "Today's date"), isFalse);
  });

  testWidgets('a failed change does not take back the one after it', (
    tester,
  ) async {
    await open(tester);
    server.failing.add('PUT /api/devices/4');
    await tester.tap(find.text("Today's date"));
    await tester.pump();
    await tester.tap(find.text('When the photo was taken'));
    server.failing.clear();
    await tester.pumpAndSettle();
    expect(frame()['show_photo_date'], isTrue);
    expect(on(tester, 'When the photo was taken'), isTrue);
    expect(on(tester, "Today's date"), frame()['show_date'] == true);
  });

  testWidgets('asks where the weather is for before showing it', (
    tester,
  ) async {
    await open(tester);
    await tap(tester, 'Weather');
    await tester.enterText(find.byType(TextField), 'taip');
    await tester.pump(const Duration(seconds: 1));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Taipei City, Taiwan'));
    await tester.pumpAndSettle();
    expect(frame()['show_weather'], isTrue);
    expect(frame()['weather_lat'], 25.05);
    expect(frame()['weather_lon'], 121.53);
    expect(find.text('Taipei'), findsOneWidget);
  });

  testWidgets('forgets the name of a place the server refused', (tester) async {
    frame().addAll({
      'show_weather': true,
      'weather_lat': 48.1,
      'weather_lon': 11.6,
    });
    await open(tester);
    server.failing.add('PUT /api/devices/4');
    await tap(tester, 'Weather for');
    await tester.enterText(find.byType(TextField), 'taip');
    await tester.pump(const Duration(seconds: 1));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Taipei City, Taiwan'));
    await tester.pumpAndSettle();
    expect(find.text('Not saved: it broke'), findsOneWidget);
    expect(find.text('Taipei'), findsNothing);
  });

  testWidgets('stops looking for a place when the name is cleared', (
    tester,
  ) async {
    final answer = Completer<List<WeatherPlace>?>();
    await tester.pumpWidget(
      MaterialApp(home: PlaceSearchScreen(search: (_) => answer.future)),
    );
    await tester.enterText(find.byType(TextField), 'taip');
    await tester.pump(const Duration(seconds: 1));
    expect(find.byType(CircularProgressIndicator), findsOneWidget);
    await tester.enterText(find.byType(TextField), '');
    await tester.pump();
    expect(find.byType(CircularProgressIndicator), findsNothing);
    answer.complete(const []);
    await tester.pumpAndSettle();
  });

  testWidgets('leaves the weather off when no place is chosen', (tester) async {
    await open(tester);
    await tap(tester, 'Weather');
    await tester.tap(find.byType(CloseButton));
    await tester.pumpAndSettle();
    expect(on(tester, 'Weather'), isFalse);
    expect(server.calls, isNot(contains('PUT /api/devices/4')));
  });

  testWidgets('takes coordinates from a server too old to look', (
    tester,
  ) async {
    server.places = null;
    await open(tester);
    await tap(tester, 'Weather');
    await tester.enterText(find.byType(TextField), 'Taipei');
    await tester.pump(const Duration(seconds: 1));
    await tester.pumpAndSettle();
    expect(find.textContaining('too old'), findsOneWidget);
    await tester.enterText(find.widgetWithText(TextField, 'Latitude'), '95');
    await tester.enterText(find.widgetWithText(TextField, 'Longitude'), '0');
    await tester.pumpAndSettle();
    expect(find.text('Between -90 and 90'), findsOneWidget);
    await tester.enterText(find.widgetWithText(TextField, 'Latitude'), '51,48');
    await tester.pumpAndSettle();
    await tester.tap(find.text('Use this place'));
    await tester.pumpAndSettle();
    expect(frame()['weather_lat'], 51.48);
    // 0 is none to the server
    expect(frame()['weather_lon'], isNot(0));
    expect(frame()['show_weather'], isTrue);
  });

  testWidgets('asks for a calendar before showing events', (tester) async {
    await open(tester);
    await tap(tester, 'Calendar events');
    await tester.tap(find.text('Family'));
    await tester.pumpAndSettle();
    expect(frame()['show_calendar'], isTrue);
    expect(frame()['calendar_connection_id'], 8);
    expect(frame()['calendar_id'], 'fam');
    expect(find.text('Family'), findsOneWidget);
    expect(find.text('Automatic'), findsOneWidget);
    await tap(tester, 'Events to show');
    await tester.tap(find.text('3'));
    await tester.pumpAndSettle();
    expect(frame()['max_calendar_events'], 3);
  });

  testWidgets('says when an account may not show its calendars', (
    tester,
  ) async {
    server.calendars = {};
    await open(tester);
    await tap(tester, 'Calendar events');
    expect(find.textContaining('signed in again'), findsOneWidget);
    expect(on(tester, 'Calendar events'), isFalse);
  });

  testWidgets('needs an account for events', (tester) async {
    server.connections = [];
    await open(tester);
    await tap(tester, 'Calendar events');
    expect(on(tester, 'Calendar events'), isFalse);
    expect(find.textContaining('Sign in to Google Calendar'), findsOneWidget);
  });

  testWidgets('shows a photo whole on a frame that does', (tester) async {
    Future<void> show(
      Map<String, Object?> frame, [
      Map<String, Object?> style = const {},
    ]) => tester.pumpWidget(
      MaterialApp(
        home: Center(
          child: SizedBox(
            height: 180,
            child: StylePreview(
              frame: ServerFrame.fromJson({
                'id': 1,
                'width': 800,
                'height': 480,
                ...frame,
              }),
              style: const PictureStyle().changed(style),
              photo: MemoryImage(
                File('test/fixtures/portrait.jpg').readAsBytesSync(),
              ),
            ),
          ),
        ),
      ),
    );
    List<BoxFit?> fits() => [
      for (final image in tester.widgetList<Image>(find.byType(Image)))
        image.fit,
    ];
    final fit = {
      'device_processing_settings':
          '{"scaleMode":"fit","backgroundColor":"black"}',
    };

    await show(fit);
    expect(fits(), [BoxFit.contain]);
    expect(
      find.byWidgetPredicate((w) => w is ColoredBox && w.color == Colors.black),
      findsOneWidget,
    );
    // The server puts a blurred copy behind it when it writes on it
    await show(fit, {'show_date': true});
    expect(fits(), [BoxFit.cover, BoxFit.contain]);
    await show(fit, {'enable_collage': true});
    expect(fits(), [BoxFit.cover, BoxFit.cover]);
    // A frame that has not told goes by the server's older setting
    await show({'display_mode': 'fit', 'device_processing_settings': '{}'});
    expect(fits(), [BoxFit.contain]);
    await show({
      'display_mode': 'fit',
      'device_processing_settings': '{"scaleMode":"cover"}',
    });
    expect(fits(), [BoxFit.cover]);
  });

  testWidgets('keeps the face of the photo in view', (tester) async {
    final portrait = MemoryImage(
      File('test/fixtures/portrait.jpg').readAsBytesSync(),
    );
    Future<double> top({bool collage = false}) async {
      await tester.pumpWidget(
        MaterialApp(
          home: Center(
            child: SizedBox(
              height: 180,
              child: StylePreview(
                frame: ServerFrame.fromJson({
                  'id': 1,
                  'width': 800,
                  'height': 480,
                }),
                style: const PictureStyle().changed({
                  'show_date': true,
                  'enable_collage': collage,
                }),
                photo: portrait,
              ),
            ),
          ),
        ),
      );
      await letWork(tester);
      return (tester.widget<Image>(find.byType(Image).first).alignment
              as Alignment)
          .y;
    }

    expect(await top(), closeTo(-0.98, 0.02));
    // Half a panel is upright, which shows all of its height
    expect(await top(collage: true), 0);
  });

  testWidgets('draws every layout without overflowing', (tester) async {
    for (final (width, height) in [(800, 480), (480, 800), (1200, 1600)]) {
      for (final layout in [
        PictureStyle.overlay,
        PictureStyle.infoStrip,
        PictureStyle.sidePanel,
      ]) {
        for (final format in ['', 'Monday, January 02, 2006']) {
          await tester.pumpWidget(
            MaterialApp(
              home: Center(
                child: SizedBox(
                  height: 180,
                  child: StylePreview(
                    frame: ServerFrame.fromJson({
                      'id': 1,
                      'width': width,
                      'height': height,
                    }),
                    style: const PictureStyle().changed({
                      'show_date': true,
                      'show_photo_date': true,
                      'show_weather': true,
                      'show_calendar': true,
                      'max_calendar_events': 10,
                      'enable_collage': true,
                      'date_format': format,
                      'layout': layout,
                    }),
                  ),
                ),
              ),
            ),
          );
          expect(tester.takeException(), isNull, reason: '$layout $width');
        }
      }
    }
  });
}
