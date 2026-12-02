import 'package:esp32_photoframe_app/services/epaper/presets.dart';
import 'package:flutter_test/flutter_test.dart';

// Frames default to epaper-image-convert's balanced preset on a color panel
// and its grayscale preset on a grayscale one. The firmware
// (esp32-photoframe host_tests/fixtures/processing_presets.json) and the
// library (test/frame-defaults.test.js) pin the same values; this port must
// match them, so a frame's preview here and its rendering elsewhere agree.
Map<String, Object> asMap(ProcessingParams p) => {
  'exposure': p.exposure,
  'saturation': p.saturation,
  'toneMode': p.toneMode.name,
  'contrast': p.contrast,
  'strength': p.strength,
  'shadowBoost': p.shadowBoost,
  'highlightCompress': p.highlightCompress,
  'midpoint': p.midpoint,
  'colorMethod': p.colorMethod.name,
  'ditherAlgorithm': p.ditherAlgorithm.name,
  'compressDynamicRange': p.compressDynamicRange,
};

const balancedValues = {
  'exposure': 1.0,
  'saturation': 1.0,
  'toneMode': 'contrast',
  'contrast': 1.0,
  'strength': 0.9,
  'shadowBoost': 0.0,
  'highlightCompress': 1.5,
  'midpoint': 0.5,
  'colorMethod': 'rgb',
  'ditherAlgorithm': 'floydSteinberg',
  'compressDynamicRange': true,
};

final grayscaleValues = {
  ...balancedValues,
  'saturation': 0.0,
  'contrast': 1.1,
  'colorMethod': 'lab',
};

void main() {
  test('balanced is the library\'s balanced preset', () {
    expect(asMap(balanced), balancedValues);
    expect(asMap(presets['balanced']!), balancedValues);
  });

  test('grayscale is the library\'s grayscale preset', () {
    expect(asMap(grayscale), grayscaleValues);
    expect(asMap(presets['grayscale']!), grayscaleValues);
  });

  test('the default parameters are balanced', () {
    expect(asMap(const ProcessingParams()), balancedValues);
  });
}
