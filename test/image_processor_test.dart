import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:esp32_photoframe_app/services/epaper/image_processor.dart';
import 'package:esp32_photoframe_app/services/epaper/palettes.dart';
import 'package:esp32_photoframe_app/services/epaper/presets.dart';
import 'package:flutter/foundation.dart' show listEquals;
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;

/// A [w]x[h] buffer filled with one color.
PixelBuffer solid(int w, int h, int r, int g, int b) {
  final data = Uint8List(w * h * 4);
  for (var i = 0; i < data.length; i += 4) {
    data
      ..[i] = r
      ..[i + 1] = g
      ..[i + 2] = b
      ..[i + 3] = 255;
  }
  return PixelBuffer(data, w, h);
}

List<int> rgbAt(PixelBuffer buf, int x, int y) {
  final i = (y * buf.width + x) * 4;
  return buf.data.sublist(i, i + 3);
}

/// Every distinct RGB triple in [buf].
Set<String> colorsOf(PixelBuffer buf) => {
  for (var i = 0; i < buf.data.length; i += 4)
    '${buf.data[i]},${buf.data[i + 1]},${buf.data[i + 2]}',
};

/// The 4-bit palette indices packed in an EPDGZ, two per byte, high first.
List<int> nibbles(Uint8List epdgz) => [
  for (final b in gzip.decode(epdgz)) ...[b >> 4, b & 0x0f],
];

img.Image imageOf(int w, int h, img.Color color) =>
    img.Image(width: w, height: h)..clear(color);

void main() {
  group('color space', () {
    for (final (rgb, lab) in [
      ([0.0, 0.0, 0.0], [0.0, 0.0, 0.0]),
      ([255.0, 255.0, 255.0], [100.0, 0.0, 0.0]),
      ([255.0, 0.0, 0.0], [53.24, 80.09, 67.20]),
      ([0.0, 0.0, 255.0], [32.30, 79.19, -107.86]),
      ([128.0, 128.0, 128.0], [53.59, 0.0, 0.0]),
    ]) {
      test('rgbToLab$rgb is CIE L*a*b* $lab', () {
        final out = rgbToLab(rgb[0], rgb[1], rgb[2]);
        for (var i = 0; i < 3; i++) {
          expect(out[i], closeTo(lab[i], 0.05));
        }
      });
    }

    test('labToRgb inverts rgbToLab across the cube', () {
      for (final c in [
        [0, 0, 0],
        [255, 255, 255],
        [12, 200, 77],
        [190, 200, 200],
        [5, 64, 158],
        [3, 3, 3],
      ]) {
        final lab = rgbToLab(c[0].toDouble(), c[1].toDouble(), c[2].toDouble());
        expect(labToRgb(lab[0], lab[1], lab[2]), c);
      }
    });

    test('xyzToRgb clamps out-of-gamut values to 0..255', () {
      expect(xyzToRgb(200, 200, 200), [255, 255, 255]);
      expect(xyzToRgb(-10, -10, -10), [0, 0, 0]);
    });

    test('deltaE is the Euclidean distance in Lab', () {
      expect(deltaE([50, 0, 0], [50, 0, 0]), 0);
      expect(deltaE([0, 3, 4], [0, 0, 0]), 5);
      expect(deltaE([10, 0, 0], [0, 0, 0]), deltaE([0, 0, 0], [10, 0, 0]));
    });
  });

  group('adjustments', () {
    test('exposure scales each channel and clamps at white', () {
      final buf = PixelBuffer(Uint8List.fromList([100, 200, 0, 7]), 1, 1);
      applyExposure(buf, 1.5);
      expect(buf.data, [150, 255, 0, 7]); // alpha untouched
    });

    test('exposure 1.0 leaves the buffer alone', () {
      final buf = solid(2, 2, 10, 20, 30);
      applyExposure(buf, 1.0);
      expect(colorsOf(buf), {'10,20,30'});
    });

    test('contrast stretches around 128 and clamps both ends', () {
      final buf = PixelBuffer(Uint8List.fromList([100, 200, 128, 255]), 1, 1);
      applyContrast(buf, 2.0);
      expect(buf.data.sublist(0, 3), [72, 255, 128]);
      final low = PixelBuffer(Uint8List.fromList([10, 128, 250, 255]), 1, 1);
      applyContrast(low, 0.5);
      expect(low.data.sublist(0, 3), [69, 128, 189]);
    });

    test('saturation 0 turns a color into its HSL lightness gray', () {
      final buf = PixelBuffer(
        Uint8List.fromList([255, 0, 0, 255, 0, 255, 0, 255, 0, 0, 255, 255]),
        3,
        1,
      );
      applySaturation(buf, 0);
      for (var x = 0; x < 3; x++) {
        expect(rgbAt(buf, x, 0), [128, 128, 128]);
      }
    });

    test('saturation leaves grays untouched', () {
      final buf = solid(1, 1, 90, 90, 90);
      applySaturation(buf, 2.0);
      expect(rgbAt(buf, 0, 0), [90, 90, 90]);
    });

    test('more saturation moves channels away from the lightness', () {
      // One pixel per hue sector, so every branch of the HSL round trip runs.
      final colors = [
        [200, 120, 100], // red is max, sector 0
        [160, 200, 100], // green max, sector 1
        [100, 200, 160], // sector 2
        [100, 150, 200], // blue max, sector 3
        [160, 100, 200], // sector 4
        [200, 100, 160], // sector 5
      ];
      final buf = PixelBuffer(
        Uint8List.fromList([
          for (final c in colors) ...[...c, 255],
        ]),
        colors.length,
        1,
      );
      applySaturation(buf, 1.5);
      for (var x = 0; x < colors.length; x++) {
        final before = colors[x];
        final after = rgbAt(buf, x, 0);
        int spread(List<int> c) =>
            c.reduce((a, b) => a > b ? a : b) -
            c.reduce((a, b) => a < b ? a : b);
        expect(spread(after), greaterThan(spread(before)), reason: '$before');
        // The dominant channel stays dominant: hue is kept.
        expect(
          after.indexOf(after.reduce((a, b) => a > b ? a : b)),
          before.indexOf(before.reduce((a, b) => a > b ? a : b)),
        );
      }
    });

    test('S-curve keeps black and white and darkens shadows', () {
      final buf = PixelBuffer(
        Uint8List.fromList([0, 64, 255, 255, 128, 192, 0, 255]),
        2,
        1,
      );
      applyScurveTonemap(buf, 0.9, 0.0, 1.5, 0.5);
      expect(buf.data[0], 0);
      expect(buf.data[2], 255);
      // 64 is in the shadows: with shadowBoost 0 it is unchanged.
      expect(buf.data[1], 64);
      // 192 is in the highlights: compressed toward the midpoint.
      expect(buf.data[5], lessThan(192));
      expect(buf.data[5], greaterThan(128));
    });

    test('S-curve shadow boost lifts the shadows', () {
      final buf = solid(1, 1, 64, 64, 64);
      applyScurveTonemap(buf, 1.0, 0.5, 1.5, 0.5);
      expect(buf.data[0], greaterThan(64));
    });

    test('a negative S-curve shadow boost compresses the shadows', () {
      final buf = solid(2, 1, 64, 64, 64);
      // Second pixel in the highlights, which the shadow boost leaves alone
      buf.data.setRange(4, 7, [192, 192, 192]);
      final ref = solid(2, 1, 64, 64, 64);
      ref.data.setRange(4, 7, [192, 192, 192]);
      applyScurveTonemap(buf, 1.0, -0.5, 1.5, 0.5);
      applyScurveTonemap(ref, 1.0, 0.0, 1.5, 0.5);
      expect(buf.data[0], lessThan(64));
      expect(buf.data[4], ref.data[4]);
    });

    test('S-curve strength 0 is a no-op', () {
      final buf = solid(1, 1, 64, 192, 10);
      applyScurveTonemap(buf, 0, 1, 1, 0.5);
      expect(rgbAt(buf, 0, 0), [64, 192, 10]);
    });
  });

  group('preprocessImage', () {
    test('default params with compression map white to the panel white', () {
      final buf = solid(1, 1, 255, 255, 255);
      preprocessImage(buf, const ProcessingParams(), spectra6.perceived);
      final whiteL = rgbToLab(190, 200, 200)[0];
      final out = rgbAt(buf, 0, 0);
      final outL = rgbToLab(
        out[0].toDouble(),
        out[1].toDouble(),
        out[2].toDouble(),
      )[0];
      expect(outL, closeTo(whiteL, 0.5));
    });

    test('without compression the defaults leave pixels alone', () {
      final buf = solid(2, 1, 30, 140, 220);
      preprocessImage(
        buf,
        const ProcessingParams(compressDynamicRange: false),
        spectra6.perceived,
      );
      expect(colorsOf(buf), {'30,140,220'});
    });

    test('each step runs when its parameter is set', () {
      ProcessingParams p({
        double exposure = 1,
        double saturation = 1,
        double contrast = 1,
        ToneMode tone = ToneMode.contrast,
      }) => ProcessingParams(
        exposure: exposure,
        saturation: saturation,
        contrast: contrast,
        toneMode: tone,
        compressDynamicRange: false,
      );
      List<int> run(ProcessingParams params) {
        final buf = solid(1, 1, 100, 150, 60);
        preprocessImage(buf, params, spectra6.perceived);
        return rgbAt(buf, 0, 0);
      }

      expect(run(p(exposure: 1.2)), [120, 180, 72]);
      expect(run(p(saturation: 0)), [105, 105, 105]);
      expect(run(p(contrast: 2)), [72, 172, 0]);
      expect(run(p(tone: ToneMode.scurve)), isNot([100, 150, 60]));
    });
  });

  group('findClosestColor', () {
    final palette = spectra6.theoretical.toArray();
    final lab = [
      for (final c in palette)
        rgbToLab(c[0].toDouble(), c[1].toDouble(), c[2].toDouble()),
    ];

    for (final method in ColorMethod.values) {
      for (final (rgb, index) in [
        ([10.0, 10.0, 10.0], 0),
        ([250.0, 250.0, 245.0], 1),
        ([240.0, 230.0, 20.0], 2),
        ([230.0, 20.0, 10.0], 3),
        ([10.0, 20.0, 230.0], 5),
        ([20.0, 230.0, 30.0], 6),
      ]) {
        test('${method.name}: $rgb is palette index $index', () {
          expect(
            findClosestColor(rgb[0], rgb[1], rgb[2], method, palette, lab),
            index,
          );
        });
      }
    }

    test('never picks the reserved index 4, even for an exact match', () {
      // Index 4 holds [0,0,0] in the array: black must win as index 0.
      for (final method in ColorMethod.values) {
        expect(findClosestColor(0, 0, 0, method, palette, lab), 0);
      }
    });

    test('picks gray level 4 on a 16-level ramp', () {
      final ramp = grayscale16.theoretical.toArray();
      final rampLab = [
        for (final c in ramp)
          rgbToLab(c[0].toDouble(), c[1].toDouble(), c[2].toDouble()),
      ];
      final v = ramp[4][0].toDouble();
      for (final method in ColorMethod.values) {
        expect(findClosestColor(v, v, v, method, ramp, rampLab), 4);
      }
    });
  });

  group('error diffusion', () {
    final bw = makeGrayscale(levels: 2).theoretical.toArray();

    for (final algorithm in DitherAlgorithm.values) {
      test('${algorithm.name} renders mid-gray as about half white', () {
        final buf = solid(32, 32, 128, 128, 128);
        applyErrorDiffusionDither(buf, ColorMethod.rgb, bw, bw, algorithm);
        expect(colorsOf(buf), {'0,0,0', '255,255,255'});
        var white = 0;
        for (var i = 0; i < buf.data.length; i += 4) {
          if (buf.data[i] == 255) white++;
        }
        expect(white / (32 * 32), closeTo(128 / 255, 0.05));
      });

      test('${algorithm.name} leaves palette colors exactly as they are', () {
        final buf = solid(8, 8, 255, 255, 255);
        applyErrorDiffusionDither(buf, ColorMethod.lab, bw, bw, algorithm);
        expect(colorsOf(buf), {'255,255,255'});
      });
    }

    // The textbook kernels, as (dx, dy, numerator) over a divisor, written
    // out independently of the code under test.
    const kernels = {
      DitherAlgorithm.floydSteinberg: (
        16,
        [(1, 0, 7), (-1, 1, 3), (0, 1, 5), (1, 1, 1)],
      ),
      DitherAlgorithm.stucki: (
        42,
        [
          (1, 0, 8), (2, 0, 4), //
          (-2, 1, 2), (-1, 1, 4), (0, 1, 8), (1, 1, 4), (2, 1, 2),
          (-2, 2, 1), (-1, 2, 2), (0, 2, 4), (1, 2, 2), (2, 2, 1),
        ],
      ),
      DitherAlgorithm.burkes: (
        32,
        [
          (1, 0, 8), (2, 0, 4), //
          (-2, 1, 2), (-1, 1, 4), (0, 1, 8), (1, 1, 4), (2, 1, 2),
        ],
      ),
      DitherAlgorithm.sierra: (
        32,
        [
          (1, 0, 5), (2, 0, 3), //
          (-2, 1, 2), (-1, 1, 4), (0, 1, 5), (1, 1, 4), (2, 1, 2),
          (-1, 2, 2), (0, 2, 3), (1, 2, 2),
        ],
      ),
    };

    /// Black/white error diffusion of a gray image, the reference way.
    List<int> referenceDither(List<int> gray, int w, DitherAlgorithm a) {
      final (divisor, taps) = kernels[a]!;
      final h = gray.length ~/ w;
      final err = List<double>.filled(gray.length, 0);
      final out = List<int>.filled(gray.length, 0);
      for (var y = 0; y < h; y++) {
        for (var x = 0; x < w; x++) {
          final v = (gray[y * w + x] + err[y * w + x]).clamp(0.0, 255.0);
          out[y * w + x] = v >= 127.5 ? 255 : 0;
          final e = v - out[y * w + x];
          for (final (dx, dy, n) in taps) {
            final nx = x + dx, ny = y + dy;
            if (nx >= 0 && nx < w && ny < h) {
              err[ny * w + nx] += e * n / divisor;
            }
          }
        }
      }
      return out;
    }

    /// [referenceDither] of the image amid its own mirror images, cut out.
    List<int> borderedDither(List<int> gray, int w, DitherAlgorithm a) {
      final h = gray.length ~/ w;
      // The image, mirrored to and fro: 0 1 2 2 1 0 0 1 2 ...
      List<int> mirrored(int n) => [
        for (var i = 0; i < 100; i++) ...[
          for (var j = 0; j < n; j++) j,
          for (var j = n - 1; j >= 0; j--) j,
        ],
      ];
      // 32 before the copy that starts at 2n * 50, and more than enough after
      List<int> around(int n) =>
          mirrored(n).sublist(2 * n * 50 - 32, 2 * n * 50 + n + 2);
      final xs = around(w), ys = around(h);
      final out = referenceDither(
        [
          for (final y in ys)
            for (final x in xs) gray[y * w + x],
        ],
        xs.length,
        a,
      );
      return [
        for (var y = 0; y < h; y++)
          for (var x = 0; x < w; x++) out[(y + 32) * xs.length + x + 32],
      ];
    }

    for (final algorithm in DitherAlgorithm.values) {
      test('${algorithm.name} matches the textbook kernel on a ramp', () {
        // A diagonal ramp with odd steps, so no pixel sits on the threshold.
        const w = 12;
        final gray = [
          for (var y = 0; y < 10; y++)
            for (var x = 0; x < w; x++) (x * 19 + y * 7 + 3) % 256,
        ];
        final buf = PixelBuffer(
          Uint8List.fromList([
            for (final g in gray) ...[g, g, g, 255],
          ]),
          w,
          10,
        );
        applyErrorDiffusionDither(buf, ColorMethod.rgb, bw, bw, algorithm);
        expect([
          for (var i = 0; i < buf.data.length; i += 4) buf.data[i],
        ], borderedDither(gray, w, algorithm));
      });
    }

    /// The longest run of one color along a row or column.
    int longestRun(PixelBuffer buf, int at, {required bool row}) {
      var best = 0, run = 0;
      List<int>? last;
      for (var i = 0; i < (row ? buf.width : buf.height); i++) {
        final color = row ? rgbAt(buf, i, at) : rgbAt(buf, at, i);
        run = listEquals(color, last) ? run + 1 : 1;
        best = max(best, run);
        last = color;
      }
      return best;
    }

    // Flat colors whose interior has no solid rows or columns
    for (final (name, pair, (r, g, b), algorithm) in [
      ('Spectra 6', spectra6, (150, 170, 200), DitherAlgorithm.floydSteinberg),
      ('Spectra 6', spectra6, (150, 170, 200), DitherAlgorithm.stucki),
      ('Spectra 6', spectra6, (120, 150, 185), DitherAlgorithm.sierra),
      (
        '16 grays',
        makeGrayscale(levels: 16),
        (170, 170, 170),
        DitherAlgorithm.floydSteinberg,
      ),
    ]) {
      test('a flat $name area breaks up at its edges like inside, '
          '${algorithm.name}', () {
        final buf = solid(240, 120, r, g, b);
        applyErrorDiffusionDither(
          buf,
          ColorMethod.rgb,
          pair.theoretical.toArray(),
          pair.perceived.toArray(),
          algorithm,
        );
        final rows = [
          for (var y = 40; y < 120; y++) longestRun(buf, y, row: true),
        ].reduce(max);
        final columns = [
          for (var x = 80; x < 240; x++) longestRun(buf, x, row: false),
        ].reduce(max);
        expect(longestRun(buf, 0, row: true), lessThanOrEqualTo(rows));
        expect(longestRun(buf, 0, row: false), lessThanOrEqualTo(columns));
      });
    }

    test('the image is mirrored into its background', () {
      // Columns 2..4 and rows 1..2 are the image, numbered from 1
      final buf = solid(7, 4, 0, 0, 0);
      bool background(int i) =>
          i % 7 < 2 || i % 7 > 4 || i ~/ 7 < 1 || i ~/ 7 > 2;
      for (var i = 0, n = 0; i < 28; i++) {
        if (!background(i)) buf.data[i * 4] = ++n;
      }
      mirrorIntoBackground(buf, background);
      expect(
        [for (var i = 0; i < 28; i++) buf.data[i * 4]],
        [
          2, 1, 1, 2, 3, 3, 2, //
          2, 1, 1, 2, 3, 3, 2, //
          5, 4, 4, 5, 6, 6, 5, //
          5, 4, 4, 5, 6, 6, 5,
        ],
      );
    });

    test('a background without an image is left alone', () {
      final buf = solid(3, 3, 7, 7, 7);
      mirrorIntoBackground(buf, (_) => true);
      expect(colorsOf(buf), {'7,7,7'});
    });

    test('a letterboxed image starts like one without bars', () {
      const params = ProcessingParams(
        compressDynamicRange: false,
        colorMethod: ColorMethod.rgb,
      );
      final image = img.encodePng(
        imageOf(120, 60, img.ColorRgb8(150, 170, 200)),
      );
      final boxed = PixelBuffer.fromImage(
        processImage(
          image,
          nativeWidth: 120,
          nativeHeight: 100,
          scaleMode: ScaleMode.fit,
          backgroundColor: 'black',
          params: params,
        ).processed,
      );
      final rows = [
        for (var y = 40; y < 80; y++) longestRun(boxed, y, row: true),
      ].reduce(max);
      expect(longestRun(boxed, 20, row: true), lessThanOrEqualTo(rows));
      expect(rgbAt(boxed, 60, 19), [0, 0, 0]);
    });

    test('output colors come from the output palette, matched on the '
        'dither palette', () {
      // Matching on the perceived panel colors, writing the ideal ones: a
      // pixel at the panel's measured red becomes pure red.
      final buf = solid(4, 4, 135, 19, 0);
      applyErrorDiffusionDither(
        buf,
        ColorMethod.rgb,
        spectra6.theoretical.toArray(),
        spectra6.perceived.toArray(),
        DitherAlgorithm.floydSteinberg,
      );
      expect(colorsOf(buf), {'255,0,0'});
    });

    test('a 4-gray ramp only produces its four levels', () {
      final pair = makeGrayscale(levels: 4);
      final buf = PixelBuffer(
        Uint8List.fromList([
          for (var i = 0; i < 64; i++) ...[i * 4, i * 4, i * 4, 255],
        ]),
        8,
        8,
      );
      applyErrorDiffusionDither(
        buf,
        ColorMethod.lab,
        pair.theoretical.toArray(),
        pair.perceived.toArray(),
        DitherAlgorithm.burkes,
      );
      expect(
        colorsOf(
          buf,
        ).difference({'0,0,0', '85,85,85', '170,170,170', '255,255,255'}),
        isEmpty,
      );
    });
  });

  group('rgbToPaletteIndex', () {
    for (final (rgb, index) in [
      ([0, 0, 0], 0),
      ([255, 255, 255], 1),
      ([255, 255, 0], 2),
      ([255, 0, 0], 3),
      ([0, 0, 255], 5),
      ([0, 255, 0], 6),
      ([12, 34, 56], 1), // not a palette color: white
    ]) {
      test('color $rgb packs as $index', () {
        expect(rgbToPaletteIndex(rgb[0], rgb[1], rgb[2]), index);
      });
    }

    for (final (value, level) in [
      (0, 0),
      (17, 1),
      (136, 8),
      (255, 15),
      (8, 0),
    ]) {
      test('gray $value packs as level $level', () {
        expect(rgbToPaletteIndex(value, value, value, grayscale: true), level);
      });
    }
  });

  group('createEpdgz', () {
    test('packs two pixels per byte, high nibble first, row by row', () {
      final colors = [
        [0, 0, 0],
        [255, 255, 255],
        [255, 255, 0],
        [255, 0, 0],
        [0, 0, 255],
        [0, 255, 0],
        [255, 0, 0],
        [0, 0, 0],
      ];
      final buf = PixelBuffer(
        Uint8List.fromList([
          for (final c in colors) ...[...c, 255],
        ]),
        4,
        2,
      );
      expect(gzip.decode(createEpdgz(buf)), [0x01, 0x23, 0x56, 0x30]);
    });

    test('pads an odd row with white', () {
      final buf = solid(3, 1, 0, 0, 0);
      expect(nibbles(createEpdgz(buf)), [0, 0, 0, 1]);
      expect(nibbles(createEpdgz(buf, grayscale: true)), [0, 0, 0, 15]);
    });

    test('pads every row of an odd-width image', () {
      final buf = solid(3, 2, 0, 255, 0);
      expect(gzip.decode(createEpdgz(buf)), [0x66, 0x61, 0x66, 0x61]);
    });

    test('grayscale packs the gray level', () {
      final buf = PixelBuffer(
        Uint8List.fromList([0, 0, 0, 255, 85, 85, 85, 255]),
        2,
        1,
      );
      expect(gzip.decode(createEpdgz(buf, grayscale: true)), [0x05]);
    });
  });

  group('PixelBuffer', () {
    test('round-trips through img.Image and forces opaque alpha', () {
      final source = img.Image(width: 2, height: 1, numChannels: 4)
        ..setPixelRgba(0, 0, 1, 2, 3, 0)
        ..setPixelRgba(1, 0, 250, 251, 252, 128);
      final buf = PixelBuffer.fromImage(source);
      expect(buf.data, [1, 2, 3, 255, 250, 251, 252, 255]);
      final back = buf.toImage();
      expect(back.getPixel(1, 0).r, 250);
      expect(back.getPixel(1, 0).a, 255);
    });
  });

  group('prepareFromImage', () {
    // Left half red, right half blue.
    img.Image halves(int w, int h) {
      final image = img.Image(width: w, height: h);
      for (var y = 0; y < h; y++) {
        for (var x = 0; x < w; x++) {
          image.setPixelRgb(
            x,
            y,
            x < w ~/ 2 ? 255 : 0,
            0,
            x < w ~/ 2 ? 0 : 255,
          );
        }
      }
      return image;
    }

    test('cover scales to fill and crops the overflow, no mask', () {
      final p = prepareFromImage(
        halves(40, 10),
        displayWidth: 10,
        displayHeight: 10,
      );
      expect((p.width, p.height), (10, 10));
      expect(p.bgMask, isNull);
      // The center crop of a 40x10 image keeps the seam in the middle.
      final buf = PixelBuffer(p.rgbaData, p.width, p.height);
      expect(rgbAt(buf, 0, 5), [255, 0, 0]);
      expect(rgbAt(buf, 9, 5), [0, 0, 255]);
    });

    test('cover of a tall image into a wide frame crops top and bottom', () {
      final p = prepareFromImage(
        imageOf(10, 40, img.ColorRgb8(0, 255, 0)),
        displayWidth: 20,
        displayHeight: 10,
      );
      expect((p.width, p.height), (20, 10));
      expect(colorsOf(PixelBuffer(p.rgbaData, 20, 10)), {'0,255,0'});
    });

    test('fit letterboxes in the background color and masks the bars', () {
      final p = prepareFromImage(
        imageOf(20, 10, img.ColorRgb8(255, 0, 0)),
        displayWidth: 20,
        displayHeight: 20,
        scaleMode: ScaleMode.fit,
        backgroundColor: 'black',
      );
      final buf = PixelBuffer(p.rgbaData, 20, 20);
      // 20x10 centered in 20x20: rows 0-4 and 15-19 are bars.
      expect(rgbAt(buf, 0, 0), [0, 0, 0]);
      expect(rgbAt(buf, 10, 10), [255, 0, 0]);
      expect(p.bgMask![0], 1);
      expect(p.bgMask![10 * 20 + 10], 0);
      expect(p.bgMask!.where((m) => m == 1).length, 20 * 10);
    });

    test('fit with an unknown background falls back to black', () {
      final p = prepareFromImage(
        imageOf(10, 5, img.ColorRgb8(255, 255, 255)),
        displayWidth: 10,
        displayHeight: 10,
        scaleMode: ScaleMode.fit,
        backgroundColor: 'magenta',
      );
      expect(rgbAt(PixelBuffer(p.rgbaData, 10, 10), 0, 0), [0, 0, 0]);
    });

    test('custom places the scaled image at the pan offset', () {
      final p = prepareFromImage(
        imageOf(10, 10, img.ColorRgb8(0, 0, 255)),
        displayWidth: 10,
        displayHeight: 10,
        scaleMode: ScaleMode.custom,
        zoom: 0.5,
        panX: 2,
        panY: 3,
      );
      final buf = PixelBuffer(p.rgbaData, 10, 10);
      // 5x5 at (2,3): (2..6, 3..7) is image, the rest white background.
      expect(rgbAt(buf, 2, 3), [0, 0, 255]);
      expect(rgbAt(buf, 6, 7), [0, 0, 255]);
      expect(rgbAt(buf, 7, 7), [255, 255, 255]);
      expect(rgbAt(buf, 1, 3), [255, 255, 255]);
      expect(p.bgMask!.where((m) => m == 0).length, 25);
    });

    test('custom clips an image panned partly off the frame', () {
      final p = prepareFromImage(
        imageOf(10, 10, img.ColorRgb8(0, 0, 255)),
        displayWidth: 10,
        displayHeight: 10,
        scaleMode: ScaleMode.custom,
        zoom: 1.0,
        panX: -6,
        panY: 7,
      );
      final buf = PixelBuffer(p.rgbaData, 10, 10);
      expect(rgbAt(buf, 3, 9), [0, 0, 255]);
      expect(rgbAt(buf, 4, 9), [255, 255, 255]);
      expect(rgbAt(buf, 0, 6), [255, 255, 255]);
      expect(p.bgMask!.where((m) => m == 0).length, 4 * 3);
    });

    test('custom with zero zoom is all background', () {
      final p = prepareFromImage(
        imageOf(10, 10, img.ColorRgb8(0, 0, 255)),
        displayWidth: 4,
        displayHeight: 4,
        scaleMode: ScaleMode.custom,
        zoom: 0,
      );
      expect(p.bgMask!.every((m) => m == 1), isTrue);
    });
  });

  group('processImage', () {
    Uint8List png(int w, int h, img.Color color) =>
        Uint8List.fromList(img.encodePng(imageOf(w, h, color)));

    test('undecodable bytes are refused', () {
      expect(
        () => processImage(Uint8List.fromList([1, 2, 3])),
        throwsArgumentError,
      );
    });

    test('a native-orientation image keeps the panel size', () {
      final r = processImage(
        png(16, 8, img.ColorRgb8(255, 0, 0)),
        nativeWidth: 16,
        nativeHeight: 8,
        params: const ProcessingParams(compressDynamicRange: false),
      );
      expect((r.processed.width, r.processed.height), (16, 8));
      expect((r.original.width, r.original.height), (16, 8));
      expect(nibbles(r.epdgz), List.filled(16 * 8, 3));
    });

    test('portrait on a landscape panel processes rotated, packs native', () {
      final r = processImage(
        png(8, 16, img.ColorRgb8(0, 0, 255)),
        nativeWidth: 16,
        nativeHeight: 8,
        orientation: 'portrait',
        params: const ProcessingParams(compressDynamicRange: false),
      );
      expect((r.processed.width, r.processed.height), (8, 16));
      expect(gzip.decode(r.epdgz), hasLength(16 * 8 ~/ 2));
      expect(nibbles(r.epdgz).toSet(), {5});
    });

    test('perceived output renders the panel colors', () {
      final r = processImage(
        png(8, 8, img.ColorRgb8(255, 255, 255)),
        nativeWidth: 8,
        nativeHeight: 8,
        usePerceivedOutput: true,
      );
      final buf = PixelBuffer.fromImage(r.processed);
      expect(colorsOf(buf), {'190,200,200'});
    });

    test('fit replaces dithered bars with the clean background', () {
      for (final perceived in [false, true]) {
        final r = processImage(
          png(16, 4, img.ColorRgb8(0, 0, 255)),
          nativeWidth: 16,
          nativeHeight: 16,
          scaleMode: ScaleMode.fit,
          backgroundColor: 'yellow',
          usePerceivedOutput: perceived,
          params: const ProcessingParams(compressDynamicRange: false),
        );
        final yellow = perceived ? '205,202,0' : '255,255,0';
        final top = PixelBuffer.fromImage(
          img.copyCrop(r.processed, x: 0, y: 0, width: 16, height: 6),
        );
        expect(colorsOf(top), {yellow}, reason: 'perceived=$perceived');
      }
    });

    test('custom zoom and pan reach the output', () {
      final r = processImage(
        png(4, 4, img.ColorRgb8(255, 0, 0)),
        nativeWidth: 8,
        nativeHeight: 8,
        scaleMode: ScaleMode.custom,
        zoom: 1,
        panX: 4,
        panY: 4,
        params: const ProcessingParams(compressDynamicRange: false),
      );
      final n = nibbles(r.epdgz);
      expect(n[0], 1); // top-left is background (white)
      expect(n[7 * 8 + 7], 3); // bottom-right is the red image
    });

    test('a grayscale palette packs gray levels', () {
      final r = processImage(
        png(4, 2, img.ColorRgb8(255, 255, 255)),
        nativeWidth: 4,
        nativeHeight: 2,
        palette: makeGrayscale16(),
        params: const ProcessingParams(compressDynamicRange: false),
      );
      expect(nibbles(r.epdgz).toSet(), {15});
    });

    test('EXIF orientation is applied before resizing', () {
      final source = imageOf(8, 4, img.ColorRgb8(0, 255, 0));
      source.exif.imageIfd.orientation = 6; // rotate 90 cw
      final bytes = Uint8List.fromList(img.encodeJpg(source));
      final r = processImage(
        bytes,
        nativeWidth: 4,
        nativeHeight: 8,
        scaleMode: ScaleMode.fit,
      );
      // After rotation the image is 4x8 and fills the 4x8 portrait panel:
      // no letterbox bars, so nothing is white.
      expect(nibbles(r.epdgz), isNot(contains(1)));
    });
  });

  group('preview and device output', () {
    final prepared = prepareFromImage(
      imageOf(12, 6, img.ColorRgb8(200, 30, 30)),
      displayWidth: 12,
      displayHeight: 6,
    );

    test('preview is a PNG of the display size in panel colors', () {
      final png = processPreview(prepared, params: balanced);
      final decoded = img.decodePng(png)!;
      expect((decoded.width, decoded.height), (12, 6));
      final perceived = spectra6.perceived.toArray().map((c) => c.join(','));
      expect(
        colorsOf(PixelBuffer.fromImage(decoded)).difference(perceived.toSet()),
        isEmpty,
      );
    });

    test('preview cleans the letterbox to the perceived background', () {
      final fit = prepareFromImage(
        imageOf(12, 2, img.ColorRgb8(0, 0, 0)),
        displayWidth: 12,
        displayHeight: 12,
        scaleMode: ScaleMode.fit,
        backgroundColor: 'red',
      );
      final png = processPreview(fit, backgroundColor: 'red');
      final decoded = img.decodePng(png)!;
      expect(decoded.getPixel(0, 0).r, 135);
      expect(decoded.getPixel(0, 0).g, 19);
    });

    test(
      'device output runs in an isolate and packs the native size',
      () async {
        final epdgz = await processForDeviceInBackground(
          prepared,
          nativeWidth: 12,
          nativeHeight: 6,
          params: const ProcessingParams(compressDynamicRange: false),
        );
        expect(gzip.decode(epdgz), hasLength(36));
      },
    );

    test(
      'device output rotates a portrait layout onto a landscape panel',
      () async {
        final portrait = prepareFromImage(
          imageOf(6, 12, img.ColorRgb8(0, 0, 0)),
          displayWidth: 6,
          displayHeight: 12,
          scaleMode: ScaleMode.fit,
        );
        final epdgz = await processForDeviceInBackground(
          portrait,
          nativeWidth: 12,
          nativeHeight: 6,
          orientation: 'portrait',
          params: const ProcessingParams(compressDynamicRange: false),
        );
        expect(nibbles(epdgz), List.filled(72, 0));
      },
    );

    test(
      'device output with a mask writes the theoretical background',
      () async {
        final fit = prepareFromImage(
          imageOf(8, 2, img.ColorRgb8(255, 0, 0)),
          displayWidth: 8,
          displayHeight: 8,
          scaleMode: ScaleMode.fit,
          backgroundColor: 'blue',
        );
        final epdgz = await processForDeviceInBackground(
          fit,
          nativeWidth: 8,
          nativeHeight: 8,
          backgroundColor: 'blue',
          params: const ProcessingParams(compressDynamicRange: false),
        );
        final n = nibbles(epdgz);
        expect(n.sublist(0, 8), List.filled(8, 5));
        expect(n.sublist(4 * 8, 4 * 8 + 8), List.filled(8, 3));
      },
    );

    test('a large thumbnail is scaled to the max dimension', () async {
      final big = prepareFromImage(
        imageOf(80, 40, img.ColorRgb8(10, 20, 30)),
        displayWidth: 80,
        displayHeight: 40,
      );
      final jpg = await generateThumbnailJpegInBackground(
        big,
        maxDimension: 20,
      );
      final decoded = img.decodeJpg(jpg)!;
      expect((decoded.width, decoded.height), (20, 10));
    });

    test('a small thumbnail keeps its size', () async {
      final jpg = await generateThumbnailJpegInBackground(prepared);
      final decoded = img.decodeJpg(jpg)!;
      expect((decoded.width, decoded.height), (12, 6));
    });
  });

  group('palettes and presets', () {
    test('palette lookup by name, null for unknown', () {
      final p = spectra6.perceived;
      expect(p['black'], same(p.black));
      expect(p['white'], same(p.white));
      expect(p['yellow'], same(p.yellow));
      expect(p['red'], same(p.red));
      expect(p['blue'], same(p.blue));
      expect(p['green'], same(p.green));
      expect(p['magenta'], isNull);
    });

    test('a color palette array has the reserved slot 4', () {
      final a = spectra6.theoretical.toArray();
      expect(a, hasLength(7));
      expect(a[4], [0, 0, 0]);
      expect(a[5], [0, 0, 255]);
    });

    test('grayscale is detected from the theoretical ramp', () {
      expect(isGrayscalePalette(spectra6), isFalse);
      expect(isGrayscalePalette(grayscale16), isTrue);
    });

    test('perceived gray ramps rise from the panel black to its white', () {
      final ramp = makeGrayscale16(blackY: 0.02, whiteY: 0.6).perceived.grays!;
      for (var i = 1; i < ramp.length; i++) {
        expect(ramp[i][0], greaterThanOrEqualTo(ramp[i - 1][0]));
      }
      expect(ramp.first[0], lessThan(40));
      expect(ramp.last[0], lessThan(230)); // the panel white is not 255
    });

    test('gamma 1 gives an even L* ramp', () {
      final ramp = makeGrayscale(levels: 4, gamma: 1.0).perceived.grays!;
      final ls = [
        for (final g in ramp) rgbToLab(g[0] + 0.0, g[1] + 0.0, g[2] + 0.0)[0],
      ];
      final steps = [for (var i = 1; i < ls.length; i++) ls[i] - ls[i - 1]];
      for (final s in steps) {
        expect(s, closeTo(steps.first, 0.6));
      }
    });

    test(
      'presets are keyed by name and copyWith overrides only what is set',
      () {
        expect(presets.keys, [
          'balanced',
          'dynamic',
          'vivid',
          'soft',
          'grayscale',
        ]);
        final p = vivid.copyWith(
          exposure: 2.0,
          ditherAlgorithm: DitherAlgorithm.sierra,
        );
        expect(p.exposure, 2.0);
        expect(p.ditherAlgorithm, DitherAlgorithm.sierra);
        expect(p.saturation, vivid.saturation);
        expect(p.toneMode, vivid.toneMode);
        expect(p.strength, vivid.strength);
        expect(p.shadowBoost, vivid.shadowBoost);
        expect(p.highlightCompress, vivid.highlightCompress);
        expect(p.midpoint, vivid.midpoint);
        expect(p.colorMethod, vivid.colorMethod);
        expect(p.compressDynamicRange, vivid.compressDynamicRange);
        expect(p.contrast, vivid.contrast);
        final all = balanced.copyWith(
          saturation: 0.5,
          toneMode: ToneMode.scurve,
          contrast: 1.2,
          strength: 0.1,
          shadowBoost: 0.2,
          highlightCompress: 2,
          midpoint: 0.4,
          colorMethod: ColorMethod.lab,
          compressDynamicRange: false,
        );
        expect(
          [
            all.saturation,
            all.toneMode,
            all.contrast,
            all.strength,
            all.shadowBoost,
            all.highlightCompress,
            all.midpoint,
            all.colorMethod,
            all.compressDynamicRange,
          ],
          [0.5, ToneMode.scurve, 1.2, 0.1, 0.2, 2, 0.4, ColorMethod.lab, false],
        );
      },
    );
  });
}
