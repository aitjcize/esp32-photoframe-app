import 'image_processor.dart' show ScaleMode;
import 'presets.dart';

const _dithers = {
  'floyd-steinberg': DitherAlgorithm.floydSteinberg,
  'stucki': DitherAlgorithm.stucki,
  'burkes': DitherAlgorithm.burkes,
  'sierra': DitherAlgorithm.sierra,
};

/// How a frame's pictures are made to suit its panel, as the frame keeps it.
class ProcessingSettings {
  const ProcessingSettings({
    this.params = balanced,
    this.scaleMode = ScaleMode.cover,
    this.background = 'white',
  });

  /// What a frame starts with (processing_settings.c).
  factory ProcessingSettings.usual({required bool grayscale}) =>
      ProcessingSettings(
        params: presets[grayscale ? 'grayscale' : 'balanced']!,
      );

  final ProcessingParams params;
  final ScaleMode scaleMode;

  /// `white` or `black`, around a picture that doesn't fill the frame
  final String background;

  ProcessingSettings copyWith({
    ProcessingParams? params,
    ScaleMode? scaleMode,
    String? background,
  }) => ProcessingSettings(
    params: params ?? this.params,
    scaleMode: scaleMode ?? this.scaleMode,
    background: background ?? this.background,
  );

  factory ProcessingSettings.fromJson(Map<String, dynamic> json) =>
      ProcessingSettings(
        params: paramsFromJson(json),
        scaleMode: json['scaleMode'] == 'fit' ? ScaleMode.fit : ScaleMode.cover,
        background: nearestBackground(json['backgroundColor'] as String? ?? ''),
      );

  /// All of them: a frame takes one left out for its default.
  Map<String, dynamic> toJson() => {
    'exposure': params.exposure,
    'saturation': params.saturation,
    'toneMode': params.toneMode.name,
    'contrast': params.contrast,
    'strength': params.strength,
    'shadowBoost': params.shadowBoost,
    'highlightCompress': params.highlightCompress,
    'midpoint': params.midpoint,
    'colorMethod': params.colorMethod.name,
    'ditherAlgorithm': _dithers.entries
        .firstWhere((e) => e.value == params.ditherAlgorithm)
        .key,
    'compressDynamicRange': params.compressDynamicRange,
    'scaleMode': scaleMode == ScaleMode.fit ? 'fit' : 'cover',
    'backgroundColor': background,
  };

  /// Whether pictures come out the same with [other].
  bool sameAs(ProcessingSettings other) =>
      sameParams(params, other.params) &&
      scaleMode == other.scaleMode &&
      background == other.background;
}

ProcessingParams paramsFromJson(Map<String, dynamic> json) {
  double number(String key, double usual) =>
      (json[key] as num?)?.toDouble() ?? usual;
  return ProcessingParams(
    exposure: number('exposure', balanced.exposure),
    saturation: number('saturation', balanced.saturation),
    toneMode: json['toneMode'] == 'scurve'
        ? ToneMode.scurve
        : ToneMode.contrast,
    contrast: number('contrast', balanced.contrast),
    strength: number('strength', balanced.strength),
    shadowBoost: number('shadowBoost', balanced.shadowBoost),
    highlightCompress: number('highlightCompress', balanced.highlightCompress),
    midpoint: number('midpoint', balanced.midpoint),
    colorMethod: json['colorMethod'] == 'lab'
        ? ColorMethod.lab
        : ColorMethod.rgb,
    ditherAlgorithm:
        _dithers[json['ditherAlgorithm']] ?? DitherAlgorithm.floydSteinberg,
    compressDynamicRange: json['compressDynamicRange'] as bool? ?? true,
  );
}

/// Only white and black are left of the backgrounds there were.
String nearestBackground(String name) => switch (name) {
  '' || 'white' || 'yellow' || 'green' => 'white',
  _ => 'black',
};

/// Whether [a] and [b] do the same: what the tone mode doesn't use may differ.
/// Frames keep 32 bits of a number, so 1.4 comes back as 1.39999998.
bool sameParams(ProcessingParams a, ProcessingParams b) {
  bool near(double a, double b) => (a - b).abs() < 1e-3;
  return near(a.exposure, b.exposure) &&
      near(a.saturation, b.saturation) &&
      a.toneMode == b.toneMode &&
      (a.toneMode == ToneMode.contrast
          ? near(a.contrast, b.contrast)
          : near(a.strength, b.strength) &&
                near(a.shadowBoost, b.shadowBoost) &&
                near(a.highlightCompress, b.highlightCompress) &&
                near(a.midpoint, b.midpoint)) &&
      a.colorMethod == b.colorMethod &&
      a.ditherAlgorithm == b.ditherAlgorithm &&
      a.compressDynamicRange == b.compressDynamicRange;
}

/// The preset [params] are of, null if none.
String? presetOf(ProcessingParams params) =>
    presets.entries.where((e) => sameParams(e.value, params)).firstOrNull?.key;
