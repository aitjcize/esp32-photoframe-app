import 'package:esp32_photoframe_app/services/epaper/image_processor.dart';
import 'package:esp32_photoframe_app/services/epaper/palettes.dart';
import 'package:esp32_photoframe_app/services/epaper/panel.dart';
import 'package:esp32_photoframe_app/services/epaper/presets.dart';
import 'package:esp32_photoframe_app/services/epaper/processing_settings.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/fake_frame.dart';

void main() {
  group('ProcessingSettings', () {
    test('has every field of the frame, and what it starts with', () {
      const start = FakeFrame.defaultProcessing;
      final read = ProcessingSettings.fromJson(start);
      expect(read.toJson(), start);
      expect(read.sameAs(ProcessingSettings.usual(grayscale: false)), isTrue);
      expect(
        presetOf(ProcessingSettings.usual(grayscale: true).params),
        'grayscale',
      );
    });

    test('keeps changes on the way to the frame and back', () {
      const changed = ProcessingSettings(
        params: ProcessingParams(
          exposure: 1.2,
          toneMode: ToneMode.scurve,
          shadowBoost: -0.4,
          colorMethod: ColorMethod.lab,
          ditherAlgorithm: DitherAlgorithm.sierra,
          compressDynamicRange: false,
        ),
        scaleMode: ScaleMode.fit,
        background: 'black',
      );
      final back = ProcessingSettings.fromJson(changed.toJson());
      expect(back.toJson(), changed.toJson());
      expect(back.sameAs(changed), isTrue);
    });

    test('a value the tone mode does not use makes no difference', () {
      expect(presetOf(balanced.copyWith(strength: 0.2)), 'balanced');
      expect(presetOf(vivid.copyWith(strength: 0.2)), isNull);
      expect(presetOf(vivid.copyWith(contrast: 1.5)), 'vivid');
    });
  });

  group('Panel', () {
    test('turns with the frame', () {
      final upright = Panel(width: 1600, height: 1200, portrait: true);
      expect((upright.width, upright.height), (1200, 1600));
      final wide = Panel(width: 1200, height: 1600);
      expect((wide.width, wide.height), (1600, 1200));
      expect((Panel().width, Panel().height), (800, 480));
    });

    test('has the colors measured on the frame, if all are there', () {
      Map<String, int> gray(int v) => {'r': v, 'g': v, 'b': v};
      final measured = {
        for (final (i, name) in [
          'black',
          'white',
          'yellow',
          'red',
          'blue',
          'green',
        ].indexed)
          name: gray(10 + i),
      };
      final panel = Panel(measured: measured);
      expect(panel.grayscale, isFalse);
      expect(panel.palette.perceived.green.g, 15);
      expect(panel.palette.theoretical, same(defaultPalette.theoretical));
      expect(
        Panel(measured: {...measured}..remove('red')).palette,
        same(defaultPalette),
      );
    });

    test('has the measured grays, each by itself', () {
      final usual = Panel(grayLevels: 16);
      final brighter = Panel(grayLevels: 16, measured: {'white_y': 0.8});
      expect(brighter.grayscale, isTrue);
      expect(brighter.palette.perceived.grays, hasLength(16));
      expect(
        brighter.palette.perceived.white.r,
        greaterThan(usual.palette.perceived.white.r),
      );
      expect(
        brighter.palette.perceived.black.r,
        usual.palette.perceived.black.r,
      );
      expect(grayLevelsOf('gc4'), 4);
      expect(grayLevelsOf('bw'), 2);
      expect(grayLevelsOf('6color'), isNull);
    });
  });
}
