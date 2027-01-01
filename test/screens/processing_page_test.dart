import 'dart:io';
import 'dart:typed_data';

import 'package:esp32_photoframe_app/models/device.dart';
import 'package:esp32_photoframe_app/providers/device_provider.dart';
import 'package:esp32_photoframe_app/providers/server_provider.dart';
import 'package:esp32_photoframe_app/screens/picture_style_screen.dart';
import 'package:esp32_photoframe_app/screens/settings/picture_page.dart';
import 'package:esp32_photoframe_app/screens/settings/processing_page.dart';
import 'package:esp32_photoframe_app/services/stored_settings.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:image_picker_platform_interface/image_picker_platform_interface.dart';

import '../support/fake_frame.dart';
import '../support/fake_image_picker.dart';
import '../support/fake_server.dart';
import '../support/harness.dart';

/// How the frame's pictures are processed, from the frame's settings.
void main() {
  late FakeFrame frame;
  late FakeServer server;

  setUp(() {
    resetStorage();
    // A tiny panel keeps the dithering fast
    frame = FakeFrame(width: 40, height: 24);
    server = FakeServer()
      ..frames = [
        {
          'id': 4,
          'name': 'Study',
          'host': 'frame',
          'frame_id': 'aa:bb:cc',
          'width': 40,
          'height': 24,
        },
      ];
  });

  /// Lets the engine decode the photo and an isolate make the preview.
  Future<void> settle(WidgetTester tester) => letWork(tester, steps: 20);

  Finder preview() => find.byWidgetPredicate(
    (w) => w is Image && w.semanticLabel == 'What the frame would show',
  );

  /// Waits for [done]: a new photo is also searched for faces.
  Future<void> until(WidgetTester tester, bool Function() done) async {
    for (var i = 0; i < 20 && !done(); i++) {
      await settle(tester);
    }
    expect(done(), isTrue, reason: 'timed out waiting');
  }

  Future<void> tap(WidgetTester tester, Finder finder) async {
    await tester.ensureVisible(finder);
    await settle(tester);
    await tester.tap(finder);
    await settle(tester);
  }

  Future<void> open(
    WidgetTester tester,
    DeviceProvider provider, {
    ServerProvider? signedIn,
  }) async {
    await pumpScreen(tester, provider, const PicturePage(), server: signedIn);
    tester.view.physicalSize = const Size(800, 1800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await settle(tester);
    await tap(tester, find.text('Image processing'));
    await until(tester, () => preview().evaluate().isNotEmpty);
  }

  Future<void> tryPhoto(WidgetTester tester, List<int> photo) async {
    ImagePickerPlatform.instance = FakeImagePicker(Uint8List.fromList(photo));
    final before = tester.widget<Image>(preview()).image;
    await tap(tester, find.text('Try another photo'));
    await until(tester, () => tester.widget<Image>(preview()).image != before);
  }

  Finder save = find.widgetWithText(FilledButton, 'Save');
  bool canSave(WidgetTester tester) =>
      tester.widget<FilledButton>(save).enabled;
  testWidgets('a preset is tried on a photo, then saved whole', (tester) async {
    await open(tester, await connectedProvider(frame));
    expect(preview(), findsOneWidget);
    expect(canSave(tester), isFalse);
    final before = tester.widget<Image>(preview()).image;
    await tap(tester, find.text('Vivid'));
    expect(tester.widget<Image>(preview()).image, isNot(before));
    expect(frame.processingSettings['saturation'], 1.0);
    await tap(tester, save);
    expect(frame.processingSettings['saturation'], 1.6);
    expect(frame.processingSettings, hasLength(13));
    expect(find.textContaining('pictures from now on'), findsOneWidget);
    expect(canSave(tester), isFalse);
    await tester.pageBack();
    await settle(tester);
    expect(find.text('Vivid, fills the frame'), findsOneWidget);
  });

  testWidgets('shows the colors a frame tells about late', (tester) async {
    Map<String, int> gray(int v) => {'r': v, 'g': v, 'b': v};
    frame.paletteSettings = {
      for (final (i, name) in [
        'black',
        'white',
        'yellow',
        'red',
        'blue',
        'green',
      ].indexed)
        name: gray(i * 40),
    };
    final provider = providerFor(frame);
    await provider.connectToDevice(frameDevice);
    expect(provider.paletteSettings, isNull);
    await pumpScreen(tester, provider, const ProcessingPage());
    await until(tester, () => preview().evaluate().isNotEmpty);
    final shown = tester.widget<Image>(preview()).image as MemoryImage;
    final picture = img.decodeImage(shown.bytes)!;
    // None of the usual colors, which are not gray
    expect(picture.every((p) => p.r == p.g && p.g == p.b), isTrue);
  });

  testWidgets(
    'one\'s own photo is shown as the frame hangs, the sample is not',
    (tester) async {
      frame.config['display_orientation'] = 'portrait';
      await open(tester, await connectedProvider(frame));
      void shows(int width, int height) {
        final shown = tester.widget<Image>(preview()).image as MemoryImage;
        final picture = img.decodeImage(shown.bytes)!;
        expect((picture.width, picture.height), (width, height));
        expect(
          tester.getSize(preview()).aspectRatio,
          closeTo(width / height, 0.01),
        );
      }

      shows(40, 24);
      await tryPhoto(tester, img.encodePng(img.Image(width: 30, height: 30)));
      shows(24, 40);
    },
  );

  testWidgets('a photo of another shape can be shown whole', (tester) async {
    await open(tester, await connectedProvider(frame));
    expect(find.text('Background'), findsNothing);
    await tap(tester, find.text('Fit'));
    await tap(tester, find.text('Black'));
    await tap(tester, save);
    expect(frame.processingSettings['scaleMode'], 'fit');
    expect(frame.processingSettings['backgroundColor'], 'black');
  });

  testWidgets('cover keeps a face in view, also in the original', (
    tester,
  ) async {
    await open(tester, await connectedProvider(frame));
    await tryPhoto(
      tester,
      File('test/fixtures/portrait.jpg').readAsBytesSync(),
    );
    final hold = await tester.startGesture(tester.getCenter(preview()));
    await tester.pump(const Duration(seconds: 1));
    final original = tester.widget<Image>(
      find.byWidgetPredicate((w) => w is Image && w.fit == BoxFit.cover),
    );
    expect((original.alignment as Alignment).y, closeTo(-0.98, 0.02));
    await hold.up();
    await settle(tester);
  });

  testWidgets('leaving asks first, and reset brings the usual back', (
    tester,
  ) async {
    frame.processingSettings['exposure'] = 1.5;
    await open(tester, await connectedProvider(frame));
    await tap(tester, find.text('Reset'));
    expect(find.text('1.50'), findsNothing);
    await tester.pageBack();
    await settle(tester);
    expect(find.text('Discard your changes?'), findsOneWidget);
    await tap(tester, find.text('Cancel'));
    await tap(tester, save);
    expect(frame.processingSettings['exposure'], 1.0);
    await tester.pageBack();
    await settle(tester);
    expect(find.byType(ProcessingPage), findsNothing);
  });

  testWidgets('a frame that does not take them says so', (tester) async {
    await open(tester, await connectedProvider(frame));
    await tap(tester, find.text('Soft'));
    frame.unreachable = true;
    await tap(tester, save);
    expect(find.textContaining('Not saved'), findsOneWidget);
    expect(canSave(tester), isTrue);
  });

  testWidgets('of a sleeping frame go to the server', (tester) async {
    server
      ..frameConfig = {'device_name': 'Study', 'auto_rotate': true}
      ..frameProcessing = {...FakeFrame.defaultProcessing};
    final signedIn = ServerProvider(
      client: server.client,
      now: () => server.now,
    );
    await signedIn.connect('nas.local', 'admin', 'pw');
    final provider = providerFor(frame);
    final stored = await StoredSettings.load(signedIn, (f) => f.single);
    provider.openStored(const Device(name: 'Study', host: 'frame'), stored!);
    await open(tester, provider, signedIn: signedIn);
    await tap(tester, find.text('Dynamic'));
    await tap(tester, save);
    expect(find.textContaining('Saved on your server'), findsOneWidget);
    expect(server.frameProcessing!['saturation'], 1.3);
    // What else it keeps goes along, as it replaces all
    expect(server.frameConfig!['device_name'], 'Study');
    expect(provider.processingSettings!['saturation'], 1.3);
  });

  testWidgets('the server\'s picture style is there too if it has the frame', (
    tester,
  ) async {
    final signedIn = ServerProvider(
      client: server.client,
      now: () => server.now,
    );
    await signedIn.connect('nas.local', 'admin', 'pw');
    await pumpScreen(
      tester,
      await connectedProvider(frame),
      const PicturePage(),
      server: signedIn,
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('Picture style'));
    await tester.pumpAndSettle();
    expect(find.byType(PictureStyleScreen), findsOneWidget);
  });

  testWidgets('but not where pages have taken over from it', (tester) async {
    server.frames.single['page_id'] = null;
    final signedIn = ServerProvider(
      client: server.client,
      now: () => server.now,
    );
    await signedIn.connect('nas.local', 'admin', 'pw');
    await pumpScreen(
      tester,
      await connectedProvider(frame),
      const PicturePage(),
      server: signedIn,
    );
    await tester.pumpAndSettle();
    expect(find.text('Image processing'), findsOneWidget);
    expect(find.text('Picture style'), findsNothing);
  });
}
