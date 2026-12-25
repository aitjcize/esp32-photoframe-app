import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:image/image.dart' as img;

/// Decodes [bytes] with the platform's codecs, orders of magnitude faster than
/// the image package, to [longSide] pixels at the longer side.
Future<img.Image?> decodePicture(
  Uint8List bytes, {
  required int longSide,
}) async {
  // Once for its size as it is shown: a codec tells it before any EXIF
  // rotation on some platforms
  final whole = await ui.instantiateImageCodec(bytes);
  final first = (await whole.getNextFrame()).image;
  final wide = first.width > first.height;
  first.dispose();
  whole.dispose();
  final codec = await ui.instantiateImageCodec(
    bytes,
    targetWidth: wide ? longSide : null,
    targetHeight: wide ? null : longSide,
  );
  final image = (await codec.getNextFrame()).image;
  final pixels = await pixelsOf(image);
  image.dispose();
  codec.dispose();
  return pixels;
}

/// The pixels of a picture on the screen, for work on them.
Future<img.Image?> pixelsOf(ui.Image image) async {
  final width = image.width, height = image.height;
  final pixels = await image.toByteData(format: ui.ImageByteFormat.rawRgba);
  return pixels == null
      ? null
      : img.Image.fromBytes(
          width: width,
          height: height,
          bytes: pixels.buffer,
          numChannels: 4,
        );
}
