import 'dart:io';
import 'dart:typed_data';

import 'package:esp32_photoframe_app/providers/device_provider.dart';
import 'package:esp32_photoframe_app/screens/gallery_screen.dart';
import 'package:esp32_photoframe_app/screens/preview_screen.dart';
import 'package:esp32_photoframe_app/services/epaper/image_processor.dart';
import 'package:esp32_photoframe_app/services/epaper/presets.dart';
import 'package:esp32_photoframe_app/services/frame_pictures.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:universal_ble/universal_ble.dart';

import '../support/fake_ble.dart';
import '../support/fake_frame.dart';
import '../support/harness.dart';

/// A [w]x[h] PNG: left half red, right half blue.
Uint8List photo(int w, int h) {
  final image = img.Image(width: w, height: h);
  for (var y = 0; y < h; y++) {
    for (var x = 0; x < w; x++) {
      image.setPixelRgb(x, y, x < w ~/ 2 ? 230 : 20, 40, x < w ~/ 2 ? 30 : 220);
    }
  }
  return Uint8List.fromList(img.encodePng(image));
}

void main() {
  late FakeFrame frame;
  late List<bool?> results;

  setUp(() {
    resetStorage();
    // A tiny panel keeps the dithering in each test fast.
    frame = FakeFrame(width: 40, height: 24);
    results = [];
  });

  /// Pumps, letting the engine's image decoding and background isolates
  /// run, until [done] holds.
  Future<void> pumpUntil(WidgetTester tester, bool Function() done) async {
    await letWork(tester, steps: 200, done: done);
    expect(done(), isTrue, reason: 'timed out waiting');
  }

  /// The dithered preview, once one is shown.
  Finder dithered() => find.byWidgetPredicate(
    (w) => w is Image && w.filterQuality == FilterQuality.none,
  );

  Future<DeviceProvider> open(
    WidgetTester tester, {
    Uint8List? bytes,
    Map<String, dynamic>? settings,
    bool useFrameSettings = true,
    String album = 'Trips',
  }) async {
    final provider = await connectedProvider(frame);
    await pumpPushed<bool>(
      tester,
      provider,
      PreviewScreen(
        imageBytes: bytes ?? photo(60, 36),
        filename: 'IMG_1.png',
        album: album,
        initialSettings: useFrameSettings
            ? (settings ?? provider.processingSettings)
            : null,
      ),
      results,
      // The label-and-dropdown rows need more than a phone's width in the
      // test font, whose glyphs are all em-square.
      size: const Size(1000, 1600),
    );
    await pumpUntil(tester, () => dithered().evaluate().isNotEmpty);
    return provider;
  }

  bool selected(WidgetTester tester, String chip) =>
      tester.widget<FilterChip>(find.widgetWithText(FilterChip, chip)).selected;

  Set<ScaleMode> layout(WidgetTester tester) => tester
      .widget<SegmentedButton<ScaleMode>>(
        find.byType(SegmentedButton<ScaleMode>),
      )
      .selected;

  Future<void> choose<T>(WidgetTester tester, String item) async {
    await tester.tap(find.byType(DropdownButton<T>));
    await tester.pumpAndSettle();
    await tester.tap(find.text(item).last);
    await tester.pumpAndSettle();
  }

  testWidgets('settings matching a preset select that preset', (tester) async {
    await open(tester);
    expect(selected(tester, 'Balanced'), isTrue);
    expect(selected(tester, 'Custom'), isFalse);
    expect(find.text('Saturation'), findsOneWidget);
    expect(layout(tester), {ScaleMode.cover});
    // Cover has no letterbox, so no background choice.
    expect(find.text('Background'), findsNothing);
  });

  testWidgets('the frame\'s layout and background are the starting point', (
    tester,
  ) async {
    await open(
      tester,
      settings: {
        ...frame.processingSettings,
        'scaleMode': 'fit',
        'backgroundColor': 'yellow', // legacy: nearer to white
      },
    );
    expect(layout(tester), {ScaleMode.fit});
    final bg = tester.widget<SegmentedButton<String>>(
      find.byType(SegmentedButton<String>),
    );
    expect(bg.selected, {'white'});
  });

  testWidgets('a setting changed while it looks for faces is of the new '
      'layout too', (tester) async {
    await open(
      tester,
      bytes: File('test/fixtures/portrait.jpg').readAsBytesSync(),
      settings: {...frame.processingSettings, 'scaleMode': 'fit'},
    );
    // Whether the panel is empty at the left, as an upright photo leaves it
    bool letterboxed() {
      final shown = tester.widget<Image>(dithered()).image as MemoryImage;
      final picture = img.decodePng(shown.bytes)!;
      final first = picture.getPixel(0, 0);
      return Iterable.generate(
        24,
        (y) => picture.getPixel(0, y),
      ).every((p) => p.r == first.r && p.g == first.g && p.b == first.b);
    }

    expect(letterboxed(), isTrue);
    await tester.tap(find.text('Cover'));
    await tester.tap(find.widgetWithText(FilterChip, 'Vivid'));
    await letWork(tester);
    expect(find.byType(CircularProgressIndicator), findsNothing);
    expect(letterboxed(), isFalse);
  });

  testWidgets('settings that match no preset are Custom', (tester) async {
    await open(
      tester,
      settings: {
        'exposure': 1.37,
        'toneMode': 'scurve',
        'colorMethod': 'lab',
        'ditherAlgorithm': 'sierra',
        'compressDynamicRange': false,
      },
    );
    expect(selected(tester, 'Custom'), isTrue);
    expect(find.text('1.37'), findsOneWidget);
    expect(find.text('Sierra'), findsOneWidget);
    expect(find.text('LAB'), findsOneWidget);
    expect(find.text('S-curve'), findsOneWidget);
    expect(find.text('Strength'), findsOneWidget);
    expect(find.text('Contrast'), findsNothing);
  });

  testWidgets('shadow boost runs from -1 and keeps a negative value', (
    tester,
  ) async {
    await open(tester, settings: {'toneMode': 'scurve', 'shadowBoost': -0.5});
    final slider = tester.widget<Slider>(
      find.descendant(
        of: find
            .ancestor(
              of: find.text('Shadow boost'),
              matching: find.byType(Column),
            )
            .first,
        matching: find.byType(Slider),
      ),
    );
    expect(slider.min, -1.0);
    expect(slider.max, 1.0);
    expect(slider.value, -0.5);
    expect(find.text('-0.50'), findsOneWidget);
  });

  testWidgets('no highlight compression is where its slider begins', (
    tester,
  ) async {
    await open(
      tester,
      settings: {'toneMode': 'scurve', 'highlightCompress': 0},
    );
    final slider = tester.widget<Slider>(
      find.byWidgetPredicate(
        (w) => w is Slider && w.label == 'Highlight compress',
      ),
    );
    expect((slider.min, slider.value), (0, 0));
  });

  testWidgets('settings stored as 32-bit floats still match their preset', (
    tester,
  ) async {
    await open(
      tester,
      settings: {
        'exposure': 1.100000023841858,
        'saturation': 1.600000023841858,
        'toneMode': 'scurve',
        'strength': 0.699999988079071,
        'shadowBoost': 0.10000000149011612,
        'highlightCompress': 1.2999999523162842,
        'colorMethod': 'rgb',
        'ditherAlgorithm': 'floyd-steinberg',
        'compressDynamicRange': false,
      },
    );
    expect(selected(tester, 'Vivid'), isTrue);
  });

  for (final (name, label) in [('stucki', 'Stucki'), ('burkes', 'Burkes')]) {
    testWidgets('dithering "$name" from the frame shows as $label', (
      tester,
    ) async {
      await open(tester, settings: {'ditherAlgorithm': name});
      expect(find.text(label), findsOneWidget);
    });
  }

  testWidgets('a grayscale frame without settings starts on Grayscale', (
    tester,
  ) async {
    frame.systemInfo['display_type'] = 'gc4';
    frame.paletteSettings = {'black_y': 0.01, 'white_y': 0.5};
    await open(tester, useFrameSettings: false);
    expect(selected(tester, 'Grayscale'), isTrue);
    // Saturation does nothing on a gray panel.
    expect(find.text('Saturation'), findsNothing);
  });

  testWidgets('settings the frame reports late are still applied', (
    tester,
  ) async {
    frame.processingSettings['scaleMode'] = 'fit';
    await open(tester, useFrameSettings: false);
    expect(layout(tester), {ScaleMode.fit});
  });

  testWidgets('without a frame layout, a portrait photo on a landscape '
      'panel is fitted', (tester) async {
    // As firmware before the setting
    frame.processingSettings.remove('scaleMode');
    await open(tester, bytes: photo(30, 60), useFrameSettings: false);
    expect(layout(tester), {ScaleMode.fit});
  });

  testWidgets('a preset sets every slider and dropdown', (tester) async {
    await open(tester);
    await tester.tap(find.text('Vivid'));
    await pumpUntil(tester, () => selected(tester, 'Vivid'));
    expect(find.text('1.10'), findsOneWidget); // exposure
    expect(find.text('1.60'), findsOneWidget); // saturation
    expect(find.text('S-curve'), findsOneWidget);
    await tester.tap(find.text('Soft'));
    await tester.pumpAndSettle();
    expect(find.text('Stucki'), findsOneWidget);
    expect(find.text('Strength'), findsNothing); // back to contrast mode
  });

  testWidgets('changing a parameter makes the preset Custom', (tester) async {
    await open(tester);
    await choose<DitherAlgorithm>(tester, 'Burkes');
    expect(selected(tester, 'Custom'), isTrue);
    await choose<ColorMethod>(tester, 'LAB');
    await choose<ToneMode>(tester, 'S-curve');
    expect(find.text('Midpoint'), findsOneWidget);
    await tester.tap(find.text('Compress dynamic range'));
    await tester.pump(const Duration(milliseconds: 500));
    final before = tester.widget<Image>(dithered()).image;
    await tester.drag(find.byType(Slider).first, const Offset(200, 0));
    await tester.pump(const Duration(milliseconds: 500));
    await pumpUntil(
      tester,
      () => tester.widget<Image>(dithered()).image != before,
    );
  });

  group('layout', () {
    testWidgets('fit offers a black or white background', (tester) async {
      await open(tester);
      await tester.tap(find.text('Fit'));
      await pumpUntil(tester, () => layout(tester).single == ScaleMode.fit);
      await tester.tap(find.byTooltip('Black'));
      await tester.pump(const Duration(milliseconds: 500));
      await pumpUntil(tester, () => dithered().evaluate().isNotEmpty);
      final bg = tester.widget<SegmentedButton<String>>(
        find.byType(SegmentedButton<String>),
      );
      expect(bg.selected, {'black'});
    });

    testWidgets('custom pans the picture by dragging', (tester) async {
      await open(tester);
      await tester.tap(find.text('Custom').first);
      await tester.pump();
      expect(find.text('Drag the picture to move it, pinch to zoom'), findsOne);
      final preview = find.byType(ClipRRect).first;
      await tester.drag(preview, const Offset(40, 10));
      await pumpUntil(tester, () => dithered().evaluate().isNotEmpty);
      // Background is offered for custom too.
      expect(find.text('Background'), findsOneWidget);
    });
  });

  group('on a large screen', () {
    // An iPhone Duo unfolded, with the time in a strip at its side
    Future<Rect> openWide(WidgetTester tester) async {
      await open(tester);
      tester.view
        ..physicalSize = const Size(951, 669)
        ..padding = const FakeViewPadding(right: 72, bottom: 34);
      await tester.pump();
      return tester.getRect(dithered());
    }

    testWidgets('the controls are beside the whole picture', (tester) async {
      final picture = await openWide(tester);
      expect(picture.width / picture.height, closeTo(40 / 24, 0.01));
      final cover = tester.getRect(find.text('Cover'));
      expect(cover.left, greaterThan(picture.right));
      expect(cover.top, lessThan(picture.bottom));
      expect(
        tester.getRect(find.byTooltip('Mirror')).right,
        lessThan(951 - 72),
      );
      // In line with the buttons below
      expect(
        tester.getRect(find.byType(FilledButton)).right,
        tester.getRect(find.byType(SegmentedButton<ScaleMode>)).right,
      );
    });

    testWidgets('a portrait frame\'s picture fits in the height', (
      tester,
    ) async {
      frame.config['display_orientation'] = 'portrait';
      final picture = await openWide(tester);
      expect(picture.width / picture.height, closeTo(24 / 40, 0.01));
      expect(
        picture.bottom,
        lessThan(tester.getRect(find.text('Show now')).top),
      );
      expect(picture.top, greaterThanOrEqualTo(56));
    });

    testWidgets('a dragged picture follows the finger', (tester) async {
      final box = await openWide(tester);
      await tester.tap(find.text('Custom').first);
      await tester.pump();
      Offset at() => tester.getTopLeft(
        find.descendant(
          of: find.byType(ClipRRect).first,
          matching: find.byType(Positioned),
        ),
      );
      final finger = await tester.startGesture(box.center);
      await finger.moveBy(const Offset(30, 0));
      await tester.pump();
      final started = at();
      await finger.moveBy(const Offset(25, 10));
      await tester.pump();
      expect((at() - started).dx, closeTo(25, 0.5));
      expect((at() - started).dy, closeTo(10, 0.5));
      await finger.up();
      await pumpUntil(tester, () => dithered().evaluate().isNotEmpty);
    });

    for (final (name, from, to) in const [
      ('folded', Size(951, 669), Size(466, 678)),
      ('unfolded', Size(466, 678), Size(951, 669)),
    ]) {
      testWidgets('a drag goes on when the phone is $name', (tester) async {
        await openWide(tester);
        tester.view.physicalSize = from;
        await tester.pump();
        await tester.tap(find.text('Custom').first);
        await tester.pump();
        final finger = await tester.startGesture(const Offset(200, 250));
        await finger.moveBy(const Offset(30, 0));
        await tester.pump();
        tester.view.physicalSize = to;
        await tester.pump();
        await finger.moveBy(const Offset(10, 0));
        await finger.up();
        await tester.pump();
        expect(tester.takeException(), isNull);
        await pumpUntil(tester, () => dithered().evaluate().isNotEmpty);
        // The page scrolls again
        for (final list in tester.widgetList<ListView>(find.byType(ListView))) {
          expect(list.physics, isNot(isA<NeverScrollableScrollPhysics>()));
        }
      });
    }
  });

  group('turning and mirroring', () {
    // Where the red half of the photo is in what the frame gets
    Future<String> red(WidgetTester tester) async {
      await pumpUntil(tester, () => dithered().evaluate().isNotEmpty);
      await tester.tap(find.text('Show now'));
      await pumpUntil(
        tester,
        () =>
            find.text('The frame shows the new picture').evaluate().isNotEmpty,
      );
      final sent = img.decodeJpg(frame.uploads.single.part('thumbnail').bytes)!;
      bool redAt(double x, double y) {
        final p = sent.getPixel(
          (sent.width * x).toInt(),
          (sent.height * y).toInt(),
        );
        return p.r > p.b;
      }

      return switch ((redAt(.2, .5), redAt(.8, .5), redAt(.5, .2))) {
        (true, false, _) => 'left',
        (false, true, _) => 'right',
        (_, _, true) => 'top',
        _ => 'bottom',
      };
    }

    for (final (taps, side) in [
      (['Turn right'], 'top'),
      (['Turn left'], 'bottom'),
      (['Mirror'], 'right'),
      // Turned as it looks: the mirrored one
      (['Mirror', 'Turn right'], 'bottom'),
      (['Turn right', 'Mirror', 'Turn right'], 'right'),
    ]) {
      testWidgets('${taps.join(', ')}: red is at the $side', (tester) async {
        await open(tester);
        for (final tap in taps) {
          await tester.tap(find.byTooltip(tap));
          await tester.pump();
        }
        expect(await red(tester), side);
      });
    }

    testWidgets('a mirrored photo is cropped to its face too', (tester) async {
      // The person at the far left, on white
      final wide = img.Image(width: 1400, height: 430)
        ..clear(img.ColorRgb8(255, 255, 255));
      img.compositeImage(
        wide,
        img.decodeJpg(File('test/fixtures/portrait.jpg').readAsBytesSync())!,
      );
      await open(tester, bytes: img.encodePng(wide));
      Future<double> filled() async {
        await letWork(tester);
        final shown = tester.widget<Image>(dithered()).image as MemoryImage;
        final picture = img.decodePng(shown.bytes)!;
        final all = [for (final p in picture) (p.r, p.g, p.b)];
        final white = all.reduce((a, b) => a.$1 + a.$2 > b.$1 + b.$2 ? a : b);
        return all.where((c) => c != white).length / all.length;
      }

      expect(await filled(), greaterThan(0.2));
      await tester.tap(find.byTooltip('Mirror'));
      expect(await filled(), greaterThan(0.2));
    });

    testWidgets('what is dragged is turned the same way', (tester) async {
      await open(tester);
      await tester.tap(find.byTooltip('Mirror'));
      await tester.pump();
      await tester.tap(find.byTooltip('Turn right'));
      await tester.pump();
      await tester.tap(find.text('Custom').first);
      await tester.pump();
      final live = tester.widget<RotatedBox>(
        find.ancestor(
          of: find.byType(Image),
          matching: find.byType(RotatedBox),
        ),
      );
      expect(live.quarterTurns, 3);
      expect(
        tester
            .widget<Transform>(
              find.ancestor(
                of: find.byType(RotatedBox),
                matching: find.byWidgetPredicate(
                  (w) => w is Transform && w.transform.entry(0, 0) == -1,
                ),
              ),
            )
            .transform
            .entry(0, 0),
        -1,
      );
    });
  });

  group('sending', () {
    testWidgets('display sends the dithered panel image and stays', (
      tester,
    ) async {
      final provider = await open(tester);
      await tester.tap(find.text('Show now'));
      await tester.pump();
      expect(find.text('Sending it to the frame…'), findsOneWidget);
      await pumpUntil(
        tester,
        () =>
            find.text('The frame shows the new picture').evaluate().isNotEmpty,
      );
      final part = frame.uploads.single.part('image');
      expect(frame.uploads.single.album, isNull);
      expect(part.filename, 'IMG_1.png.epdgz');
      // 4 bits per pixel of the 40x24 panel.
      expect(gzip.decode(part.bytes), hasLength(40 * 24 ~/ 2));
      expect(find.byType(PreviewScreen), findsOneWidget);
      // The list of frames and the frame's page show it too
      final thumbnail = frame.uploads.single.part('thumbnail').bytes;
      expect(provider.picture, thumbnail);
      expect((await FramePictures.load(frameDevice))?.picture, thumbnail);
    });

    testWidgets('a portrait frame gets its image in panel orientation', (
      tester,
    ) async {
      frame.config['display_orientation'] = 'portrait';
      await open(tester);
      await tester.tap(find.text('Show now'));
      await pumpUntil(tester, () => frame.uploads.isNotEmpty);
      expect(
        gzip.decode(frame.uploads.single.part('image').bytes),
        hasLength(40 * 24 ~/ 2),
      );
    });

    testWidgets('a refused display says why', (tester) async {
      frame.failures['POST /api/display-image'] = 500;
      await open(tester);
      await tester.tap(find.text('Show now'));
      await pumpUntil(
        tester,
        () => find
            .textContaining('The frame was not updated: injected failure')
            .evaluate()
            .isNotEmpty,
      );
      expect(find.text('Sending it to the frame…'), findsNothing);
    });

    testWidgets('upload stores image and thumbnail in the album and closes', (
      tester,
    ) async {
      await open(tester);
      await tester.tap(find.textContaining('Save to '));
      await pumpUntil(tester, () => results.isNotEmpty);
      expect(results.single, isTrue);
      final upload = frame.uploads.single;
      expect(upload.album, 'Trips');
      final image = upload.part('image');
      final thumb = upload.part('thumbnail');
      // A 12-character hashed name shared by image and thumbnail.
      expect(
        image.filename,
        matches(RegExp(r'^[0-9a-f]{8}[0-9a-z]{4}\.epdgz$')),
      );
      expect(thumb.filename, image.filename.replaceAll('.epdgz', '.jpg'));
      expect(img.decodeJpg(thumb.bytes)!.width, 40);
      expect(find.text('Saved on the frame'), findsWidgets);
    });

    testWidgets('a refused upload stays in the editor', (tester) async {
      frame.failures['POST /api/upload'] = 507;
      await open(tester);
      await tester.tap(find.textContaining('Save to '));
      await pumpUntil(
        tester,
        () => find
            .textContaining('Could not save the photo')
            .evaluate()
            .isNotEmpty,
      );
      expect(results, isEmpty);
      expect(find.byType(PreviewScreen), findsOneWidget);
    });
  });

  group('a sleeping frame', () {
    late FakeBle ble;

    setUp(() {
      frame.systemInfo.addAll(fakeRadioInfo);
      UniversalBle.setInstance(ble = FakeBle());
      ble.onPress = (_) => frame.unreachable = false;
    });

    bool shows(String text) => find.textContaining(text).evaluate().isNotEmpty;

    testWidgets('is woken to display the edited image', (tester) async {
      await open(tester);
      frame.unreachable = true;
      await tester.tap(find.text('Show now'));
      await pumpUntil(tester, () => shows('Waking the frame'));
      await pumpUntil(tester, () => shows('The frame shows the new picture'));
      await tester.pumpAndSettle();
      expect(ble.calls, contains('connect $fakeRadioMac'));
      expect(ble.calls, isNot(contains('scan')));
      expect(frame.uploads, hasLength(1));
      expect(find.byType(AlertDialog), findsNothing);
      expect(find.byType(PreviewScreen), findsOneWidget);
    });

    testWidgets('is woken to upload it', (tester) async {
      await open(tester);
      frame.unreachable = true;
      await tester.tap(find.textContaining('Save to '));
      await pumpUntil(tester, () => results.isNotEmpty);
      expect(results.single, isTrue);
      expect(ble.calls, contains('connect $fakeRadioMac'));
      expect(frame.uploads.single.album, 'Trips');
      expect(frame.albums['Trips'], hasLength(2));
    });

    testWidgets('one that is awake gets no Bluetooth', (tester) async {
      await open(tester);
      await tester.tap(find.text('Show now'));
      await pumpUntil(tester, () => shows('The frame shows the new picture'));
      expect(ble.calls, isEmpty);
    });

    testWidgets('left asleep keeps the image in the editor', (tester) async {
      await open(tester);
      frame.unreachable = true;
      ble.on = false;
      await tester.tap(find.textContaining('Save to '));
      await pumpUntil(tester, () => shows('Turn on Bluetooth'));
      await tester.tap(find.text('Cancel'));
      await pumpUntil(
        tester,
        () => shows('Could not save the photo: The frame is still asleep.'),
      );
      expect(results, isEmpty);
      expect(dithered(), findsWidgets);
      expect(frame.uploads, isEmpty);
      // And it can still be sent
      ble.on = true;
      await tester.pumpAndSettle();
      await tester.tap(find.textContaining('Save to '));
      await pumpUntil(tester, () => results.isNotEmpty);
      expect(frame.uploads, hasLength(1));
    });

    testWidgets('does not close the editor over the gallery', (tester) async {
      final provider = await connectedProvider(frame);
      await pumpScreen(
        tester,
        provider,
        const GalleryScreen(),
        size: const Size(1000, 1600),
      );
      await tester.pumpAndSettle();
      Navigator.of(tester.element(find.byType(GalleryScreen))).push(
        MaterialPageRoute<bool>(
          builder: (_) => PreviewScreen(
            imageBytes: photo(60, 36),
            filename: 'IMG_1.png',
            album: 'Trips',
            initialSettings: provider.processingSettings,
          ),
        ),
      );
      await tester.pumpAndSettle();
      await pumpUntil(tester, () => dithered().evaluate().isNotEmpty);
      frame.unreachable = true;
      await tester.pump(const Duration(seconds: 61));
      await tester.pump(const Duration(seconds: 61));
      await tester.pumpAndSettle();
      expect(provider.asleep, isTrue);
      expect(ble.calls, isEmpty);
      expect(dithered(), findsWidgets);
      await tester.tap(find.text('Show now'));
      await pumpUntil(tester, () => frame.uploads.isNotEmpty);
      await pumpUntil(tester, () => !provider.asleep);
    });
  });
}
