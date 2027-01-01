import 'panel.dart';

/// The values of a panel's calibration, by where they are in the JSON the
/// frame has for it: `red.r` for a color, `white_y` for a gray panel.
typedef Calibration = Map<String, num>;

const _inks = ['black', 'white', 'yellow', 'red', 'blue', 'green'];

/// The inks of a color panel, those it can be calibrated for.
List<String> inksOf(String displayType) =>
    displayType == 'bwry' ? _inks.sublist(0, 4) : _inks;

/// Whether a frame's pictures are made by what its panel was measured to show.
/// Some panels are sent full color and dither it themselves.
bool canCalibrate(String displayType) => displayType != 'skip-dithering';

/// What each value of a gray panel can be.
const grayLimits = {
  'black_y': (min: 0.0, max: 1.0),
  'white_y': (min: 0.0, max: 1.0),
  'gamma': (min: 0.2, max: 4.0),
};

const _usualGrays = {'black_y': 0.009, 'white_y': 0.65, 'gamma': 1.42};
// main/color_palette.c in the firmware
const _usualColors = {
  'black': (2, 2, 2),
  'white': (190, 200, 200),
  'yellow': (205, 202, 0),
  'red': (135, 19, 0),
  'blue': (5, 64, 158),
  'green': (39, 102, 60),
};
const _usualFourColors = {
  'black': (18, 20, 18),
  'white': (205, 206, 198),
  'yellow': (202, 174, 62),
  'red': (164, 63, 55),
};

/// What a frame starts with.
Calibration usualCalibration(String displayType) {
  if (grayLevelsOf(displayType) != null) return {..._usualGrays};
  final usual = displayType == 'bwry' ? _usualFourColors : _usualColors;
  return {
    for (final MapEntry(key: ink, value: (r, g, b)) in usual.entries) ...{
      '$ink.r': r,
      '$ink.g': g,
      '$ink.b': b,
    },
  };
}

/// What the frame has, each value it doesn't tell as usual.
Calibration calibrationFrom(Map<String, dynamic>? json, String displayType) =>
    usualCalibration(displayType).map((key, usual) {
      final [name, ...part] = key.split('.');
      final value = json?[name];
      return MapEntry(key, switch (part.isEmpty || value is! Map
          ? value
          : value[part.single]) {
        final num told => told,
        _ => usual,
      });
    });

/// As the frame takes it, all at once: it resets what is left out.
Map<String, dynamic> calibrationJson(
  Calibration calibration,
  String displayType,
) {
  if (grayLevelsOf(displayType) != null) return {...calibration};
  Map<String, num> color(String ink) => {
    for (final part in ['r', 'g', 'b']) part: calibration['$ink.$part']!,
  };
  final has = inksOf(displayType);
  return {
    // An ink the panel lacks is as black, so that it is never picked
    for (final ink in _inks) ink: color(has.contains(ink) ? ink : 'black'),
  };
}
