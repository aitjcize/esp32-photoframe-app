import 'dart:convert';
import 'dart:io';

import 'package:esp32_photoframe_app/services/epaper/face_crop.dart';
import 'package:esp32_photoframe_app/services/epaper/face_detector.dart';
import 'package:esp32_photoframe_app/services/epaper/image_processor.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/painting.dart' show Alignment;
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;

/// Beth Jens at NASA's Jet Propulsion Laboratory (NASA, public domain)
final portrait = img.decodeJpg(
  File('test/fixtures/portrait.jpg').readAsBytesSync(),
)!;

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('the detector', () {
    final weights = ByteData.sublistView(
      File('assets/yunet.bin').readAsBytesSync(),
    );

    // What the server's finds in the same file (backend/pkg/faces)
    void isTheFace(List<Face> found, double slack) {
      final face = found.single;
      expect(face.x, closeTo(0.3342, slack));
      expect(face.y, closeTo(0.1525, slack));
      expect(face.w, closeTo(0.2857, slack));
      expect(face.h, closeTo(0.3565, slack));
      expect(face.score, closeTo(0.95, 0.02));
      expect(face.turn, closeTo(-0.0052, 0.02));
    }

    test('finds what the server does', () {
      isTheFace(detectFaces(portrait, weights), 0.002);
    });

    test('none in an empty picture', () {
      expect(detectFaces(img.Image(width: 0, height: 0), weights), isEmpty);
    });

    test('in a photo of any size', () {
      for (final width in [180, 1000]) {
        isTheFace(
          detectFaces(
            img.copyResize(
              portrait,
              width: width,
              interpolation: img.Interpolation.linear,
            ),
            weights,
          ),
          0.02,
        );
      }
    });

    test('every face, the largest first', () {
      final two = img.Image(width: 600, height: 320);
      img.compositeImage(two, img.copyResize(portrait, width: 200));
      img.compositeImage(two, portrait, dstX: 300);
      final found = detectFaces(two, weights);
      expect(found, hasLength(2));
      expect(found.first.x, greaterThan(0.5));
      expect(found.last.x, lessThan(0.5));
    });

    test('and none where there is none', () {
      final street = img.decodeJpg(File('assets/sample.jpg').readAsBytesSync());
      expect(detectFaces(street!, weights), isEmpty);
      expect(detectFaces(img.Image(width: 1, height: 900), weights), isEmpty);
    });
  });

  // Shared with the server (backend/pkg/faces/testdata): change both
  final shared =
      jsonDecode(File('test/fixtures/cover-position.json').readAsStringSync())
          as Map;
  List<Map<String, dynamic>> cases(String key) =>
      (shared[key] as List).cast<Map<String, dynamic>>();
  List<double> numbers(Object? list) => [
    for (final v in list as List) (v as num).toDouble(),
  ];

  group('the subject', () {
    for (final c in cases('subjects')) {
      test('${c['name']}', () {
        final [photoW, photoH] = numbers(c['photo']);
        final [boxW, boxH] = numbers(c['box']);
        final area = subjectOf(
          [
            for (final f in c['faces'] as List)
              if (numbers(f) case [
                final x,
                final y,
                final w,
                final h,
                ...final turn,
              ])
                (
                  x: x,
                  y: y,
                  w: w,
                  h: h,
                  score: 0.9,
                  turn: turn.firstOrNull ?? 0,
                ),
          ],
          photoW,
          photoH,
          boxW,
          boxH,
        );
        if (c['area'] == null) return expect(area, isNull);
        final found = [area!.x, area.y, area.w, area.h];
        for (final (i, v) in numbers(c['area']).indexed) {
          expect(found[i], closeTo(v, 1e-9));
        }
      });
    }

    test('is moved into view if only the hair is cut', () {
      // From 0.2 to 0.8 is seen of the height
      final crop = cropAround(
        [(x: 0.4, y: 0.22, w: 0.2, h: 0.2, score: 0.9, turn: 0)],
        10,
        10,
        800,
        480,
      );
      expect(crop.y, closeTo((0.14 - 0.03) / 0.4, 1e-9));
    });
  });

  group('the crop', () {
    for (final c in cases('cases')) {
      test('${c['name']}', () {
        final [photoW, photoH] = numbers(c['photo']);
        final [boxW, boxH] = numbers(c['box']);
        final [x, y, w, h] = numbers(c['area']);
        final [atX, atY] = numbers(c['position']);
        final crop = positionOf(
          (x: x, y: y, w: w, h: h),
          photoW,
          photoH,
          boxW,
          boxH,
        );
        expect(crop.x, closeTo(atX, 1e-6));
        expect(crop.y, closeTo(atY, 1e-6));
      });
    }

    test('is around the center of nothing', () {
      final faces = [(x: 0.1, y: 0.0, w: 0.3, h: 0.4, score: 0.9, turn: 0.0)];
      for (final (w, h, boxW, boxH) in [
        (0, 0, 800, 480),
        (400, 500, 0, 0),
        (400, 500, 800, 0),
      ]) {
        expect(cropAround(faces, w, h, boxW, boxH), centered);
      }
    });

    test('is the same for an image widget', () {
      expect(centered.alignment, Alignment.center);
      expect((x: 1.0, y: 0.0).alignment, Alignment.topRight);
    });

    test('is around the center for any other mode or photo', () async {
      expect(await cropFor(ScaleMode.fit, portrait, 800, 480), centered);
      expect(
        await cropFor(
          ScaleMode.cover,
          img.Image(width: 64, height: 64),
          800,
          480,
        ),
        centered,
      );
      // Whole as it is
      expect(await cropFor(ScaleMode.cover, portrait, 480, 800), centered);
    });

    test('keeps someone at the left who looks away', () async {
      // The International Space Station (NASA, public domain)
      final side = img.decodeJpg(
        File('test/fixtures/side.jpg').readAsBytesSync(),
      )!;
      final crop = await cropFor(ScaleMode.cover, side, 480, 800);
      expect(crop.x, closeTo(0.463, 0.01)); // The server's
      expect((await facesIn(side)).first.turn, closeTo(-0.186, 0.02));
      expect(crop.y, 0.5);
    });

    test('shows the face of a portrait on a wide frame', () async {
      final crop = await cropFor(ScaleMode.cover, portrait, 800, 480);
      expect(crop.x, 0.5);
      expect(crop.y, closeTo(0.0095, 0.005)); // The server's
    });
  });

  test('a photo is cropped where asked', () {
    // Each row its own gray
    final photo = img.Image(width: 10, height: 20);
    for (final p in photo) {
      p.r = p.g = p.b = p.y * 10;
    }
    for (final (y, top) in [(0.0, 0), (0.5, 5), (1.0, 10)]) {
      final made = prepareFromImage(
        photo,
        displayWidth: 10,
        displayHeight: 10,
        cropAt: (x: 0.5, y: y),
      );
      expect(made.rgbaData.first, top * 10, reason: '$y');
    }
  });

  test('the detector is on the page of licenses', () async {
    registerFaceDetectorLicense();
    final yunet = await LicenseRegistry.licenses.firstWhere(
      (l) => l.packages.contains('YuNet'),
    );
    expect(yunet.paragraphs.map((p) => p.text).join(), contains('Shiqi Yu'));
  });
}
