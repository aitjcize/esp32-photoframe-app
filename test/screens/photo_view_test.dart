import 'dart:io';
import 'dart:typed_data';

import 'package:esp32_photoframe_app/screens/photo_view.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;

import '../support/fake_frame.dart';
import '../support/harness.dart';

/// A photo from elsewhere, as the open frame would show it.
void main() {
  late FakeFrame frame;

  setUp(() {
    resetStorage();
    imageCache.clear();
    imageCache.clearLiveImages();
    frame = FakeFrame();
  });

  double top(WidgetTester tester) =>
      (tester.widget<Image>(find.byType(Image)).alignment as Alignment).y;

  /// Opens the photo, and returns where it was cropped from then on, with each
  /// place once.
  Future<List<double>> open(
    WidgetTester tester, {
    bool keepFaces = true,
    ImageProvider? large,
  }) async {
    await pumpScreen(
      tester,
      await connectedProvider(frame),
      Builder(
        builder: (context) => Scaffold(
          body: Center(
            child: Hero(
              tag: 1,
              child: TextButton(
                child: const Text('open'),
                onPressed: () => Navigator.push(
                  context,
                  MaterialPageRoute<void>(
                    builder: (_) => PhotoView<Object>(
                      heroTag: 1,
                      image: MemoryImage(
                        File('test/fixtures/portrait.jpg').readAsBytesSync(),
                      ),
                      large: large,
                      keepFaces: keepFaces,
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('open'));
    await tester.pump();
    final places = <double>[];
    for (var i = 0; i < 120; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 15)),
      );
      await tester.pump(const Duration(milliseconds: 15));
      // While it flies here, only that is on the screen
      expect(find.byType(Image), findsOneWidget);
      if (places.lastOrNull != top(tester)) places.add(top(tester));
    }
    return places;
  }

  testWidgets('cover moves gently to the face', (tester) async {
    final places = await open(tester);
    expect(places.first, 0);
    expect(places.last, closeTo(-0.98, 0.02));
    // One way, in small steps
    expect(places.length, greaterThan(8));
    for (var i = 1; i < places.length; i++) {
      expect(places[i - 1] - places[i], inInclusiveRange(0, 0.15));
    }
  });

  group('in more detail', () {
    ImageProvider shown(WidgetTester tester) =>
        tester.widget<Image>(find.byType(Image)).image;

    testWidgets('takes its place without a jump', (tester) async {
      final photo = img.decodeJpg(
        File('test/fixtures/portrait.jpg').readAsBytesSync(),
      )!;
      final large = MemoryImage(
        img.encodeJpg(img.copyResize(photo, width: 900)),
      );
      final places = await open(tester, large: large);
      expect(shown(tester), large);
      expect(places.last, closeTo(-0.98, 0.03));
      for (var i = 1; i < places.length; i++) {
        expect(places[i - 1] - places[i], inInclusiveRange(-0.03, 0.15));
      }
    });

    testWidgets('is done without when it can not be had', (tester) async {
      final large = MemoryImage(Uint8List.fromList([1, 2, 3]));
      final places = await open(tester, large: large);
      expect(shown(tester), isNot(large));
      expect(places.last, closeTo(-0.98, 0.02));
      expect(tester.takeException(), isNull);
    });
  });

  testWidgets('or at once with reduced motion', (tester) async {
    tester.platformDispatcher.accessibilityFeaturesTestValue =
        const FakeAccessibilityFeatures(disableAnimations: true);
    addTearDown(tester.platformDispatcher.clearAccessibilityFeaturesTestValue);
    final places = await open(tester);
    expect(places, hasLength(2));
    expect(places.last, closeTo(-0.98, 0.02));
  });

  testWidgets('a photo that shows the face anyway stays', (tester) async {
    frame.config['display_orientation'] = 'portrait';
    expect(await open(tester), [0]);
  });

  testWidgets('and one shown whole', (tester) async {
    frame.processingSettings['scaleMode'] = 'fit';
    expect(await open(tester), [0]);
  });

  testWidgets('and those the frame has', (tester) async {
    expect(await open(tester, keepFaces: false), [0]);
  });
}
