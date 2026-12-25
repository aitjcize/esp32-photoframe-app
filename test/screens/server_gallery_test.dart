import 'dart:async';
import 'dart:typed_data';

import 'package:esp32_photoframe_app/models/device.dart';
import 'package:esp32_photoframe_app/providers/device_provider.dart';
import 'package:esp32_photoframe_app/providers/server_provider.dart';
import 'package:esp32_photoframe_app/screens/gallery_screen.dart';
import 'package:esp32_photoframe_app/screens/server_gallery.dart';
import 'package:esp32_photoframe_app/screens/server_screen.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image_picker_platform_interface/image_picker_platform_interface.dart';
import 'package:universal_ble/universal_ble.dart';

import '../support/fake_ble.dart';
import '../support/fake_frame.dart';
import '../support/fake_image_picker.dart';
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
          'sync_enabled': true,
          'asset_count': 1,
        },
        {'id': 3, 'name': 'Unsynced', 'source': 'immich', 'asset_count': 9},
      ]
      ..photos = [
        {'id': 11, 'source': 'gallery', 'album': 1, 'caption': 'Kyoto'},
        {'id': 12, 'source': 'immich', 'album': 2},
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

  testWidgets('shows the photos, signed in, and each album', (tester) async {
    await openServer(tester);
    expect(photo(11), findsOneWidget);
    expect(photo(12), findsOneWidget);
    final (url, headers) = imageLoads.loads.first;
    expect(url, 'http://nas.local:9607/api/gallery/thumbnail/11');
    expect(headers!['authorization'], 'Bearer ${server.tokens.last}');
    expect(find.text('Unsynced'), findsNothing);
    await tap(tester, find.text('Family · Home'));
    expect(photo(11), findsNothing);
    expect(photo(12), findsOneWidget);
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
    expect(photo(12), findsNothing);
    server.albums = [];
    server.photos = [
      {'id': 12, 'source': 'immich'},
    ];
    await tester.fling(photo(11), const Offset(0, 400), 1000);
    await tester.pumpAndSettle();
    expect(find.text('Trips'), findsNothing);
    expect(photo(12), findsOneWidget);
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
    await openServer(tester);
    await tap(tester, photo(12));
    expect(find.byTooltip('Delete from the server'), findsNothing);
    await tap(tester, find.byType(CloseButton));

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

  testWidgets('makes an album and opens it', (tester) async {
    server.albums = [];
    await openServer(tester);
    await tap(tester, find.text('New album'));
    await tester.enterText(find.byType(TextField), ' Pets ');
    await tap(tester, find.text('Create'));
    expect(server.bodies, contains(equals({'name': 'Pets'})));
    expect(find.widgetWithText(ChoiceChip, 'Pets'), findsOneWidget);
    expect(find.text('No photos here yet'), findsOneWidget);
  });

  testWidgets('a server that is down says so, and can be tried again', (
    tester,
  ) async {
    await open(tester);
    server.up = false;
    await tap(tester, find.text('Server'));
    expect(find.textContaining('did not answer'), findsOneWidget);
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
