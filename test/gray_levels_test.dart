import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:esp32_photoframe_app/models/device.dart';
import 'package:esp32_photoframe_app/services/epaper/image_processor.dart';
import 'package:esp32_photoframe_app/services/epaper/palettes.dart';

// 4-gray panels ("gc4", reTerminal E1001) and plain black and white ones
// ("bw", 7.5" panels on the XIAO EE03/EE04) next to the 16-level GC16 ones;
// mirrors epaper-image-convert's makeGrayscale().
void main() {
  test('a 4-level palette is the nibbles 0, 5, 10, 15', () {
    final p = makeGrayscale(levels: 4);
    expect(p.theoretical.grays, [
      [0, 0, 0],
      [85, 85, 85],
      [170, 170, 170],
      [255, 255, 255],
    ]);
    expect(p.perceived.grays, hasLength(4));
    for (final g in p.theoretical.grays!) {
      expect(
        rgbToPaletteIndex(g[0], g[1], g[2], grayscale: true),
        anyOf(0, 5, 10, 15),
      );
    }
  });

  test('4 levels are every fifth level of the same calibration', () {
    final g4 = makeGrayscale(levels: 4, blackY: 0.02, whiteY: 0.6, gamma: 1.3);
    final g16 = makeGrayscale16(blackY: 0.02, whiteY: 0.6, gamma: 1.3);
    final every5 = [for (var i = 0; i < 16; i += 5) g16.perceived.grays![i]];
    expect(g4.perceived.grays, every5);
  });

  test('16 levels are unchanged', () {
    expect(makeGrayscale16().theoretical.grays, hasLength(16));
    expect(grayscale16.theoretical.grays![1], [17, 17, 17]);
  });

  test('a 2-level palette is black and white', () {
    final p = makeGrayscale(levels: 2);
    expect(p.theoretical.grays, [
      [0, 0, 0],
      [255, 255, 255],
    ]);
    // The perceived ramp is the two ends of the 16-level calibration.
    final g16 = makeGrayscale16(blackY: 0.02, whiteY: 0.6, gamma: 1.3);
    final g2 = makeGrayscale(levels: 2, blackY: 0.02, whiteY: 0.6, gamma: 1.3);
    expect(g2.perceived.grays, [
      g16.perceived.grays!.first,
      g16.perceived.grays!.last,
    ]);
    expect(isGrayscalePalette(p), isTrue);
  });

  test('a 2-level palette dithers a gradient to black and white only', () {
    final source = img.Image(width: 32, height: 8);
    for (var y = 0; y < 8; y++) {
      for (var x = 0; x < 32; x++) {
        final v = x * 255 ~/ 31;
        source.setPixelRgb(x, y, v, v, v);
      }
    }
    final prepared = prepareFromImage(
      source,
      displayWidth: 32,
      displayHeight: 8,
    );
    final pair = makeGrayscale(levels: 2);

    // The preview shows only the panel's perceived black and white, and both.
    final preview = img.decodePng(processPreview(prepared, palette: pair))!;
    final black = pair.perceived.grays!.first;
    final white = pair.perceived.grays!.last;
    final seen = <String>{};
    for (final p in preview) {
      seen.add('${p.r.toInt()},${p.g.toInt()},${p.b.toInt()}');
    }
    expect(seen, {black.join(','), white.join(',')});

    // What goes to the frame is nibbles 0 and 15 only.
    final r = processImage(
      Uint8List.fromList(img.encodePng(source)),
      nativeWidth: 32,
      nativeHeight: 8,
      palette: pair,
    );
    final nibbles = [
      for (final b in gzip.decode(r.epdgz)) ...[b >> 4, b & 0x0f],
    ];
    expect(nibbles.toSet(), {0, 15});
  });

  test('a level count off the 4-bit grid is refused', () {
    expect(() => makeGrayscale(levels: 8), throwsArgumentError);
    expect(() => makeGrayscale(levels: 1), throwsArgumentError);
  });

  test('gray levels come from the display type', () {
    SystemInfo info(String type) => SystemInfo(
      deviceName: 'f',
      deviceId: 'd',
      firmwareVersion: 'v',
      board: 'b',
      displayWidth: 800,
      displayHeight: 480,
      storageTotal: 0,
      storageUsed: 0,
      displayType: type,
    );
    expect(info('gc4').grayLevels, 4);
    expect(info('gc4').isGrayscale, isTrue);
    expect(info('gc16').grayLevels, 16);
    expect(info('gc16').isGrayscale, isTrue);
    expect(info('bw').grayLevels, 2);
    expect(info('bw').isGrayscale, isTrue);
    // Only the types the firmware names are grayscale; anything else,
    // including a bare "gc" or legacy firmware's "", is a color panel.
    for (final type in ['spectra6', '', 'gc', 'gc8', 'BW', 'mono']) {
      expect(info(type).isGrayscale, isFalse, reason: type);
      expect(info(type).grayLevels, isNull, reason: type);
    }
  });
}
