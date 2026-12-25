import 'palettes.dart';

/// The number of gray levels of a frame's `display_type`, null for a color
/// panel. Mirrors the firmware's display type table.
int? grayLevelsOf(String displayType) => switch (displayType) {
  'gc16' => 16,
  'gc4' => 4,
  'bw' => 2,
  _ => null,
};

/// A frame's panel, as its pictures are made for it.
class Panel {
  /// Of [width] by [height] pixels in either order, hung [portrait] or not.
  /// [measured] is what the frame says its colors or grays look like.
  factory Panel({
    int width = 0,
    int height = 0,
    bool portrait = false,
    int? grayLevels,
    Map<String, dynamic>? measured,
  }) {
    var w = width > 0 ? width : 800, h = height > 0 ? height : 480;
    if (portrait == (w > h)) (w, h) = (h, w);
    double? number(String key) => (measured?[key] as num?)?.toDouble();
    return Panel._(
      w,
      h,
      grayLevels != null,
      grayLevels == null
          ? _measured(measured)
          : makeGrayscale(
              levels: grayLevels,
              // Each falls back to the usual one by itself
              blackY: number('black_y'),
              whiteY: number('white_y'),
              gamma: number('gamma'),
            ),
    );
  }

  const Panel._(this.width, this.height, this.grayscale, this.palette);

  /// As it hangs
  final int width;
  final int height;
  final bool grayscale;
  final PalettePair palette;

  double get aspectRatio => width / height;

  /// The same panel lying down, however it hangs
  Panel get landscape =>
      width < height ? Panel._(height, width, grayscale, palette) : this;

  /// The colors calibrated on the frame, if it has them all.
  static PalettePair _measured(Map<String, dynamic>? json) {
    PaletteColor? color(String name) => switch (json?[name]) {
      {'r': final num r, 'g': final num g, 'b': final num b} => PaletteColor(
        r.toInt(),
        g.toInt(),
        b.toInt(),
      ),
      _ => null,
    };
    if ((
          color('black'),
          color('white'),
          color('yellow'),
          color('red'),
          color('blue'),
          color('green'),
        )
        case (
          final black?,
          final white?,
          final yellow?,
          final red?,
          final blue?,
          final green?,
        )) {
      return PalettePair(
        theoretical: defaultPalette.theoretical,
        perceived: Palette(
          black: black,
          white: white,
          yellow: yellow,
          red: red,
          blue: blue,
          green: green,
        ),
      );
    }
    return defaultPalette;
  }
}
