import 'dart:math' as math;
import 'dart:typed_data';

import 'api_client.dart';
import 'epaper/decode.dart';
import 'epaper/face_crop.dart';
import 'epaper/image_processor.dart';
import 'epaper/panel.dart';
import 'epaper/processing_settings.dart';

/// A short name for [filename] in an album, unique as two photos may both be
/// IMG_1234.jpg: 32-bit FNV-1a of it and the time, and the end of the time.
/// The web page and the command line make the same.
String albumName(String filename, DateTime at) {
  final ms = at.millisecondsSinceEpoch;
  var fnv = 0x811c9dc5;
  for (final unit in '$filename:$ms'.codeUnits) {
    fnv ^= unit;
    fnv = (fnv * 0x01000193) & 0xffffffff;
  }
  final time = ms.toRadixString(36);
  return fnv.toRadixString(16).padLeft(8, '0') +
      time.substring(math.max(0, time.length - 4));
}

/// A photo as a frame stores it
typedef MadePhoto = ({Uint8List data, Uint8List thumbnail});

/// Makes [photo] for [panel] by the frame's own [settings], or the usual ones
/// if it told none. [nativeWidth] and [nativeHeight] are the panel's as it is
/// built. Throws if it isn't a picture.
Future<MadePhoto> makePhoto(
  Uint8List photo, {
  required Panel panel,
  required Map<String, dynamic>? settings,
  required int nativeWidth,
  required int nativeHeight,
}) async {
  final decoded = await decodePicture(
    photo,
    longSide: math.max(panel.width, panel.height) * 2,
  );
  if (decoded == null) throw const FormatException('Not a picture');
  final how = settings == null
      ? ProcessingSettings.usual(grayscale: panel.grayscale)
      : ProcessingSettings.fromJson(settings);
  // As the editor does for firmware that has no setting for it
  final otherWay =
      (decoded.width > decoded.height) != (panel.width > panel.height);
  final scaleMode = settings?['scaleMode'] == null && otherWay
      ? ScaleMode.fit
      : how.scaleMode;
  final prepared = prepareFromImage(
    decoded,
    displayWidth: panel.width,
    displayHeight: panel.height,
    scaleMode: scaleMode,
    cropAt: await cropFor(scaleMode, decoded, panel.width, panel.height),
    backgroundColor: how.background,
    palette: panel.palette,
  );
  final (data, thumbnail) = await (
    processForDeviceInBackground(
      prepared,
      params: how.params,
      nativeWidth: nativeWidth,
      nativeHeight: nativeHeight,
      orientation: panel.width > panel.height ? 'landscape' : 'portrait',
      backgroundColor: how.background,
      palette: panel.palette,
    ),
    generateThumbnailJpegInBackground(prepared),
  ).wait;
  return (data: data, thumbnail: thumbnail);
}

/// Stores [photo], picked as [filename], in [album].
Future<void> storePhoto(
  ApiClient api,
  String album,
  String filename,
  MadePhoto photo,
) {
  final name = albumName(filename, DateTime.now());
  return api.uploadImage(
    album,
    photo.data,
    '$name.epdgz',
    thumbnailBytes: photo.thumbnail,
    thumbnailFilename: '$name.jpg',
  );
}
