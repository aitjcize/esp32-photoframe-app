import 'dart:typed_data';

import 'package:esp32_photoframe_app/models/device.dart';
import 'package:esp32_photoframe_app/providers/server_provider.dart';
import 'package:esp32_photoframe_app/screens/gallery_screen.dart';
import 'package:esp32_photoframe_app/screens/photo_view.dart';
import 'package:esp32_photoframe_app/widgets/now_showing.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;

import '../support/fake_frame.dart';
import '../support/fake_server.dart';
import '../support/harness.dart';

/// Tapping what a frame shows now makes it larger.
void main() {
  late FakeFrame frame;
  late FakeServer server;

  Uint8List picture(int width, int height, {int red = 0}) => img.encodePng(
    img.fill(
      img.Image(width: width, height: height),
      color: img.ColorRgb8(red, 90, 90),
    ),
  );

  final small = picture(400, 240), large = picture(800, 480);

  setUp(() {
    resetStorage();
    imageCache.clear();
    imageCache.clearLiveImages();
    frame = FakeFrame(deviceName: 'Living room')..picture = small;
    server = FakeServer()
      ..frames = [
        {
          'id': 4,
          'name': 'Living room',
          'host': 'frame',
          'picture_at': '2026-12-31T05:00:00Z',
        },
      ]
      ..pictures = {4: small}
      ..largePictures = {4: large};
  });

  Finder inView(Type type) => find.descendant(
    of: find.byType(PhotoView<void>),
    matching: find.byType(type),
  );

  /// Opens the frame's page on a large screen and taps its picture.
  Future<void> enlarge(
    WidgetTester tester, {
    bool signedIn = true,
    Device device = frameDevice,
    Size size = const Size(1400, 1400),
  }) async {
    final provider = ServerProvider(
      client: server.client,
      now: () => server.now,
    );
    if (signedIn) await provider.connect('nas.local', 'admin', 'pw');
    final frames = await connectedProvider(frame, device: device);
    await pumpScreen(
      tester,
      frames,
      const GalleryScreen(),
      server: provider,
      size: size,
    );
    await letWork(tester);
    await tester.tap(
      find.descendant(
        of: find.byType(NowShowing),
        matching: find.byType(Image),
      ),
    );
    await letWork(tester);
    await tester.pumpAndSettle();
    expect(find.byType(PhotoView<void>), findsOneWidget);
    expect(tester.takeException(), isNull);
  }

  Size shown(WidgetTester tester) => tester.getSize(inView(RawImage));
  Uint8List bytes(WidgetTester tester) =>
      (tester.widget<Image>(inView(Image)).image as MemoryImage).bytes;

  bool askedForLarge() => server.queries.any((q) => q['size'] == 'large');

  testWidgets('no larger than it is without a server', (tester) async {
    await enlarge(tester, signedIn: false);
    expect(bytes(tester), small);
    expect(shown(tester).width, closeTo(400, 1));
    expect(shown(tester).height, closeTo(240, 1));
    // And back
    await tester.tap(find.byType(CloseButton));
    await tester.pumpAndSettle();
    expect(find.byType(NowShowing), findsOneWidget);
  });

  testWidgets('in more detail from the server', (tester) async {
    await enlarge(tester);
    expect(bytes(tester), large);
    expect(shown(tester).width, closeTo(800, 1));
  });

  testWidgets('within the screen of a phone', (tester) async {
    await enlarge(tester, size: const Size(420, 900));
    expect(bytes(tester), large);
    expect(shown(tester).width, lessThan(420));
    expect(shown(tester).width, greaterThan(300));
  });

  testWidgets('not another one that the server sent before', (tester) async {
    server.pictures = {4: picture(400, 240, red: 200)};
    await enlarge(tester);
    expect(bytes(tester), small);
    expect(askedForLarge(), isFalse);
  });

  testWidgets('not the next one, sent while it was asked', (tester) async {
    server.onLargePicture = () => server
      ..pictures = {4: picture(400, 240, red: 200)}
      ..largePictures = {4: picture(800, 480, red: 200)};
    await enlarge(tester);
    expect(askedForLarge(), isTrue);
    expect(bytes(tester), small);
  });

  testWidgets('found by the ID the frame told', (tester) async {
    frame.systemInfo['device_id'] = 'ABC123';
    server.frames = [
      {...server.frames.single as Map, 'host': '', 'frame_id': 'ABC123'},
    ];
    await enlarge(tester);
    expect(bytes(tester), large);
  });

  testWidgets('found by the ID it was saved with', (tester) async {
    frame.systemInfo.remove('device_id');
    server.frames = [
      {...server.frames.single as Map, 'host': '', 'frame_id': 'ABC123'},
    ];
    await enlarge(
      tester,
      device: const Device(name: 'Study', host: 'frame', id: 'ABC123'),
    );
    expect(bytes(tester), large);
  });

  testWidgets('from a server that keeps small ones only', (tester) async {
    server.largePictures = {};
    await enlarge(tester);
    expect(bytes(tester), small);
    expect(shown(tester).width, closeTo(400, 1));
  });

  testWidgets('from a server that fails', (tester) async {
    server.failing.add('GET /api/devices');
    await enlarge(tester);
    expect(bytes(tester), small);
  });

  testWidgets('there is nothing to tap without a picture', (tester) async {
    frame
      ..picture = null
      ..pictureless = true;
    final frames = await connectedProvider(frame);
    await pumpScreen(tester, frames, const GalleryScreen());
    await tester.pumpAndSettle();
    await tester.tap(find.byType(NowShowing), warnIfMissed: false);
    await tester.tap(find.text('No picture yet'), warnIfMissed: false);
    await tester.pumpAndSettle();
    expect(find.byType(PhotoView<void>), findsNothing);
  });
}
