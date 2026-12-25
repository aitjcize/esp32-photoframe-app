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
      expect(face.x, closeTo(0.3320, slack));
      expect(face.y, closeTo(0.1537, slack));
      expect(face.w, closeTo(0.2841, slack));
      expect(face.h, closeTo(0.3551, slack));
      expect(face.score, closeTo(0.94, 0.02));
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

  Face face(double x, double y, double w, double h) =>
      (x: x, y: y, w: w, h: h, score: 0.9);

  group('the subject', () {
    Area? subject(List<Face> found, {num boxW = 800, num boxH = 480}) =>
        subjectOf(found, 1000, 1000, boxW, boxH);
    Matcher area(double x, double y, double w, double h) => predicate<Area?>(
      (a) =>
          a != null &&
          [a.x - x, a.y - y, a.w - w, a.h - h].every((d) => d.abs() < 1e-9),
      'is at $x, $y and $w × $h',
    );

    test('is the head of a face large enough', () {
      expect(subject([]), isNull);
      // The face counts, though its head is larger
      expect(subject([face(0.4, 0.4, 0.1, 0.11)]), isNull);
      expect(subject([face(0.4, 0.4, 0.1, 0.2)]), area(0.37, 0.32, 0.16, 0.3));
      // Of the shorter side
      expect(
        subjectOf([face(0.4, 0.4, 0.07, 0.07)], 2000, 1000, 8, 5),
        isNotNull,
      );
    });

    test('ends where the photo does', () {
      expect(subject([face(0.02, 0.05, 0.2, 0.2)]), area(0, 0, 0.28, 0.27));
      expect(
        subject([face(0.78, 0.79, 0.2, 0.2)]),
        area(0.72, 0.71, 0.28, 0.29),
      );
    });

    test('is all main faces, without those in the background', () {
      final large = face(0.1, 0.1, 0.2, 0.2);
      expect(
        subject([large, face(0.5, 0.2, 0.125, 0.125)]),
        area(0.04, 0.02, 0.6225, 0.3175),
      );
      expect(
        subject([large, face(0.5, 0.2, 0.12, 0.08)]),
        area(0.04, 0.02, 0.32, 0.3),
      );
    });

    test('is the largest if their heads do not all fit', () {
      // The faces alone would, in the 0.6 that is seen
      expect(
        subject([face(0.1, 0.1, 0.2, 0.2), face(0.5, 0.5, 0.2, 0.18)]),
        area(0.04, 0.02, 0.32, 0.3),
      );
    });

    test('is moved into view if only the hair is cut', () {
      // From 0.2 to 0.8 is seen of the height
      final crop = cropAround([face(0.4, 0.22, 0.2, 0.2)], 10, 10, 800, 480);
      expect(crop.y, closeTo((0.14 - 0.03) / 0.4, 1e-9));
    });
  });

  group('the crop', () {
    // Shared with the server (backend/pkg/faces/testdata): change both
    final cases =
        (jsonDecode(
                  File('test/fixtures/cover-position.json').readAsStringSync(),
                )
                as Map)['cases']
            as List;
    for (final c in cases.cast<Map<String, dynamic>>()) {
      List<double> numbers(String key) => [
        for (final v in c[key] as List) (v as num).toDouble(),
      ];
      test('${c['name']}', () {
        final [photoW, photoH] = numbers('photo');
        final [boxW, boxH] = numbers('box');
        final [x, y, w, h] = numbers('area');
        final [atX, atY] = numbers('position');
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
