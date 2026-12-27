import 'dart:async';

import 'package:esp32_photoframe_app/providers/server_provider.dart';
import 'package:esp32_photoframe_app/screens/server_gallery.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import '../support/fake_frame.dart';
import '../support/fake_server.dart';
import '../support/harness.dart';

/// Choosing what the server copies from a photo source, under Photos.
void main() {
  late FakeServer server;

  setUp(() {
    resetStorage();
    server = FakeServer()
      ..connections = [
        {'id': 3, 'source': 'immich', 'name': 'Home'},
        {'id': 5, 'source': 'synology_photos', 'name': 'NAS'},
        {'id': 6, 'source': 'pexels', 'name': ''},
      ]
      ..remoteAlbums = {
        3: [
          {'id': 'a-1', 'albumName': 'Family', 'assetCount': 1},
          {'id': 'a-2', 'albumName': 'Iceland', 'assetCount': 40},
        ],
        5: [
          {'id': 17, 'name': 'Garden', 'shared_with_me': true},
        ],
      }
      ..remoteFolders = [
        {'id': 'folder:9', 'name': '2026/Trips'},
      ]
      ..albums = [
        {
          'id': 2,
          'name': 'Iceland',
          'source': 'immich',
          'connection_id': 3,
          'external_id': 'a-2',
          'sync_enabled': true,
          'asset_count': 1,
        },
        {
          'id': 7,
          'name': 'Favorites',
          'source': 'immich',
          'connection_id': 3,
          'external_id': '__favorites__',
          'sync_enabled': true,
          'asset_count': 1,
        },
        {
          'id': 8,
          'name': 'Old',
          'source': 'immich',
          'connection_id': 3,
          'external_id': 'a-9',
          'sync_enabled': false,
        },
      ]
      ..photos = [
        {'id': 21, 'source': 'immich', 'album': 2, 'connection_id': 3},
      ];
  });

  Future<void> open(WidgetTester tester, String source) async {
    final signedIn = ServerProvider(
      client: server.client,
      now: () => server.now,
    );
    await signedIn.connect('nas.local', 'admin', 'pw');
    await pumpScreen(
      tester,
      providerFor(FakeFrame()),
      const Scaffold(body: ServerGallery()),
      server: signedIn,
    );
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(ValueKey(source)));
    await tester.pumpAndSettle();
  }

  Future<void> tap(WidgetTester tester, String text) async {
    await tester.tap(find.text(text).last);
    await tester.pumpAndSettle();
  }

  bool? on(WidgetTester tester, String text) => tester
      .widget<CheckboxListTile>(find.widgetWithText(CheckboxListTile, text))
      .value;
  List<Object?> sent(String call) => [
    for (final (i, c) in server.calls.indexed)
      if (c == call) server.bodies[i],
  ];
  const save = 'POST /api/connections/3/sync-albums';

  testWidgets('lists every album, those copied first', (tester) async {
    await open(tester, 'conn:3');
    expect(find.text('1 photo'), findsOneWidget);
    await tap(tester, 'Choose albums');
    expect(on(tester, 'Iceland'), isTrue);
    expect(on(tester, 'Favorites'), isTrue);
    expect(on(tester, 'Family'), isFalse);
    expect(on(tester, 'All photos'), isFalse);
    expect(find.text('Old'), findsNothing);
    expect(find.text('40 photos'), findsOneWidget);
    expect(
      tester.getTopLeft(find.text('Iceland')).dy,
      lessThan(tester.getTopLeft(find.text('Family')).dy),
    );
  });

  testWidgets('Save keeps its margin beside what the phone shows there', (
    tester,
  ) async {
    await open(tester, 'conn:3');
    await tap(tester, 'Choose albums');
    tester.view.padding = const FakeViewPadding(right: 72, bottom: 34);
    await tester.pumpAndSettle();
    final save = tester.getRect(find.widgetWithText(FilledButton, 'Save'));
    expect((save.left, save.right), (16, 420 - 72 - 16));
  });

  testWidgets('saves the whole choice, then copies and shows the photos', (
    tester,
  ) async {
    await open(tester, 'conn:3');
    await tap(tester, 'Choose albums');
    await tap(tester, 'Family');
    await tester.tap(find.text('Save'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 600));
    expect(sent(save), [
      {
        'album_ids': ['a-2', 'a-1'],
        'all': false,
        'favorites': true,
        'memories': false,
      },
    ]);
    expect(server.calls, contains('POST /api/connections/3/sync'));
    expect(find.text('Getting photos…'), findsOneWidget);
    server
      ..syncing = false
      ..photos = [
        {'id': 22, 'source': 'immich', 'album': 3, 'connection_id': 3},
        ...server.photos,
      ];
    for (var i = 0; i < 6; i++) {
      await tester.pump(const Duration(seconds: 1));
    }
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey(22)), findsOneWidget);
    expect(find.text('2 photos'), findsOneWidget);
    // And asks no more
    final asked = server.calls.length;
    await tester.pump(const Duration(seconds: 10));
    expect(server.calls, hasLength(asked));
  });

  testWidgets('asks before photos are removed from the server', (tester) async {
    await open(tester, 'conn:3');
    await tap(tester, 'Choose albums');
    await tap(tester, 'Iceland');
    await tap(tester, 'Save');
    expect(find.textContaining('stops copying "Iceland"'), findsOneWidget);
    await tap(tester, 'Cancel');
    expect(sent(save), isEmpty);
    server.inUse = 'the album "Iceland" is used by 1 frame: Study.';
    await tap(tester, 'Save');
    await tap(tester, 'Remove');
    // Still there, to be chosen again
    expect(find.text(server.inUse!), findsOneWidget);
    await tap(tester, 'OK');
    expect(on(tester, 'Iceland'), isFalse);
  });

  testWidgets('asks before leaving a changed choice', (tester) async {
    await open(tester, 'conn:3');
    await tap(tester, 'Choose albums');
    await tap(tester, 'Family');
    await tester.pageBack();
    await tester.pumpAndSettle();
    await tap(tester, 'Discard');
    expect(find.text('Save'), findsNothing);
    expect(sent(save), isEmpty);
  });

  testWidgets('stays until a choice is saved', (tester) async {
    final gate = Completer<void>();
    server.syncGate = gate.future;
    await open(tester, 'conn:3');
    await tap(tester, 'Choose albums');
    await tap(tester, 'Family');
    await tester.tap(find.text('Save'));
    await tester.pump();
    await tester.pageBack();
    await tester.pump(const Duration(seconds: 1));
    expect(find.text('Choose albums'), findsOneWidget);
    expect(find.text('Discard'), findsNothing);
    gate.complete();
    await tester.pump(const Duration(seconds: 1));
    await tester.pump(const Duration(seconds: 1));
    expect(find.text('Getting photos…'), findsOneWidget);
    server.syncing = false;
    await tester.pump(const Duration(seconds: 4));
    await tester.pumpAndSettle();
  });

  testWidgets('keeps what is copied when the source is away', (tester) async {
    server.remoteAlbums = {};
    // Its login there ended, not the one here
    server.remoteError = (401, 'Session expired.');
    await open(tester, 'conn:3');
    await tap(tester, 'Choose albums');
    expect(find.textContaining('Session expired.'), findsOneWidget);
    expect(on(tester, 'Iceland'), isTrue);
    server.remoteAlbums = {
      3: [
        {'id': 'a-1', 'albumName': 'Family', 'assetCount': 1},
      ],
    };
    await tap(tester, 'All photos');
    await tap(tester, 'Try again');
    // With what was chosen meanwhile, and the album gone there
    expect(on(tester, 'All photos'), isTrue);
    expect(on(tester, 'Iceland'), isTrue);
    expect(on(tester, 'Family'), isFalse);
  });

  testWidgets('has the folders of a Synology, and no favorites', (
    tester,
  ) async {
    await open(tester, 'conn:5');
    await tap(tester, 'Choose albums');
    expect(find.text('Favorites'), findsNothing);
    expect(find.text('Shared with you'), findsOneWidget);
    await tap(tester, '2026/Trips');
    await tap(tester, 'Garden');
    await tester.tap(find.text('Save'));
    await tester.pump(const Duration(milliseconds: 100));
    await tester.pump(const Duration(seconds: 1));
    server.syncing = false;
    await tester.pump(const Duration(seconds: 4));
    await tester.pumpAndSettle();
    expect((sent('POST /api/connections/5/sync-albums').single as Map), {
      'album_ids': ['folder:9', '17'],
      'all': false,
      'favorites': false,
      'memories': false,
    });
  });

  testWidgets('finds an album in a long list', (tester) async {
    server.remoteAlbums[3] = [
      for (var i = 0; i < 40; i++) {'id': 'b-$i', 'albumName': 'Year $i'},
    ];
    await open(tester, 'conn:3');
    await tap(tester, 'Choose albums');
    await tester.enterText(find.byType(TextField), 'year 33');
    await tester.pumpAndSettle();
    expect(find.byType(CheckboxListTile), findsOneWidget);
    await tester.enterText(find.byType(TextField), 'nowhere');
    await tester.pumpAndSettle();
    expect(find.text('No album is called that.'), findsOneWidget);
  });

  testWidgets('chooses topics where there are no albums', (tester) async {
    server.topics = ['forest'];
    await open(tester, 'conn:6');
    await tap(tester, 'Choose topics');
    for (final topic in [' Mountains ', 'mountains', '']) {
      await tester.enterText(find.byType(TextField), topic);
      await tester.tap(find.byTooltip('Add'));
      await tester.pumpAndSettle();
    }
    await tester.tap(find.byTooltip('Remove forest'));
    await tester.pumpAndSettle();
    await tap(tester, 'Save');
    await tester.tap(find.text('Remove'));
    await tester.pump(const Duration(milliseconds: 100));
    await tester.pump(const Duration(seconds: 1));
    server.syncing = false;
    await tester.pump(const Duration(seconds: 4));
    await tester.pumpAndSettle();
    expect(server.topics, ['Mountains']);
    expect(server.calls, contains('POST /api/connections/6/sync'));
  });

  testWidgets('says what the last sync failed with, and tries again', (
    tester,
  ) async {
    server.syncError = 'out of space';
    await open(tester, 'conn:3');
    expect(find.text('Last sync failed: out of space'), findsOneWidget);
    server.failing.add('POST /api/connections/3/sync');
    await tester.tap(find.byTooltip('Sync now'));
    await tester.pumpAndSettle();
    expect(find.text('Last sync failed: it broke'), findsOneWidget);
  });
}
