import 'dart:convert';
import 'dart:io';

import 'package:esp32_photoframe_app/services/epaper/image_processor.dart';
import 'package:esp32_photoframe_app/services/epaper/palettes.dart';
import 'package:esp32_photoframe_app/services/epaper/presets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;

/// The Dart port against epaper-image-convert's own output, which
/// scripts/gen_epaper_fixture.mjs writes.
void main() {
  const w = 40, h = 34;
  final palettes = {
    'spectra6': spectra6,
    'gray16': makeGrayscale(levels: 16),
    'gray4': makeGrayscale(levels: 4),
    'bw': makeGrayscale(levels: 2),
  };
  final cases =
      (jsonDecode(File('test/fixtures/epaper_parity.json').readAsStringSync())
              as Map)
          .cast<String, List<dynamic>>();

  test('every preset is compared on every palette', () {
    expect(cases.keys, {
      for (final palette in palettes.keys)
        for (final name in [...presets.keys, 'fit']) '$palette $name',
    });
  });

  for (final MapEntry(:key, value: expected) in cases.entries) {
    test('$key comes out as in epaper-image-convert', () {
      final [palette, name] = key.split(' ');
      final fit = name == 'fit';
      final image = img.Image(width: w, height: fit ? 20 : h);
      for (final p in image) {
        p.setRgb(
          (p.x * 5 + 40) % 256,
          (p.y * 7 + 60) % 256,
          ((p.x + p.y) * 3 + 90) % 256,
        );
      }
      final result = processImage(
        img.encodePng(image),
        nativeWidth: w,
        nativeHeight: h,
        palette: palettes[palette]!,
        params: fit ? balanced : presets[name]!,
        scaleMode: fit ? ScaleMode.fit : ScaleMode.cover,
      );
      final digits = [
        for (final b in gzip.decode(result.epdgz))
          b.toRadixString(16).padLeft(2, '0'),
      ].join();
      expect([
        for (var y = 0; y < h; y++) digits.substring(y * w, (y + 1) * w),
      ], expected);
    });
  }
}
