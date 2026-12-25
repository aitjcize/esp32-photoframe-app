import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:esp32_photoframe_app/widgets/frame_picture.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  Future<Uint8List> png(WidgetTester tester, int width, int height) async =>
      (await tester.runAsync(() async {
        final recorder = ui.PictureRecorder();
        Canvas(recorder).drawColor(Colors.teal, BlendMode.src);
        final image = await recorder.endRecording().toImage(width, height);
        final data = await image.toByteData(format: ui.ImageByteFormat.png);
        return data!.buffer.asUint8List();
      }))!;

  Future<Size> panel(
    WidgetTester tester,
    Uint8List? picture,
    double? shape, {
    Color? around,
  }) async {
    await tester.pumpWidget(
      MaterialApp(
        home: Center(
          child: SizedBox(
            width: 300,
            height: 300,
            child: FramePicture(
              image: picture == null ? null : MemoryImage(picture),
              shape: shape,
              around: around,
            ),
          ),
        ),
      ),
    );
    if (picture != null) {
      await tester.runAsync(
        () => precacheImage(
          MemoryImage(picture),
          tester.element(find.byType(FramePicture)),
        ),
      );
      await tester.pumpAndSettle();
    }
    return tester.getSize(
      find.byType(picture == null ? ColoredBox : RawImage).last,
    );
  }

  testWidgets('a photo of another shape is cut to the panel', (tester) async {
    final photo = await png(tester, 400, 400);
    final size = await panel(tester, photo, 5 / 3);
    expect(size.aspectRatio, closeTo(5 / 3, 0.01));
    expect(tester.widget<RawImage>(find.byType(RawImage)).fit, BoxFit.cover);
  });

  testWidgets('or shown whole with the color around it', (tester) async {
    final photo = await png(tester, 400, 400);
    final size = await panel(tester, photo, 5 / 3, around: Colors.black);
    expect(size.aspectRatio, closeTo(5 / 3, 0.01));
    expect(tester.widget<RawImage>(find.byType(RawImage)).fit, BoxFit.contain);
    final around = tester.widget<ColoredBox>(
      find
          .ancestor(
            of: find.byType(RawImage),
            matching: find.byType(ColoredBox),
          )
          .first,
    );
    expect(around.color, Colors.black);
  });

  testWidgets('without the panel known the picture has its own shape', (
    tester,
  ) async {
    final photo = await png(tester, 300, 400);
    final size = await panel(tester, photo, null);
    expect(size.aspectRatio, closeTo(3 / 4, 0.01));
  });

  testWidgets('a blank panel of an upright frame is upright', (tester) async {
    final size = await panel(tester, null, 3 / 5);
    expect(size.aspectRatio, closeTo(3 / 5, 0.01));
  });
}
