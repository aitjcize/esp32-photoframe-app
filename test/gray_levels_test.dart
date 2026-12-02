import 'package:flutter_test/flutter_test.dart';
import 'package:esp32_photoframe_app/models/device.dart';
import 'package:esp32_photoframe_app/services/epaper/image_processor.dart';
import 'package:esp32_photoframe_app/services/epaper/palettes.dart';

// 4-gray panels ("gc4", reTerminal E1001) next to the 16-level GC16 ones;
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

  test('a level count off the 4-bit grid is refused', () {
    expect(() => makeGrayscale(levels: 8), throwsArgumentError);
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
    expect(info('spectra6').isGrayscale, isFalse);
  });
}
