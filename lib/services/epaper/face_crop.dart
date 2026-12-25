import 'dart:isolate';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/painting.dart' show Alignment;
import 'package:flutter/services.dart';
import 'package:image/image.dart' as img;

import 'face_detector.dart';
import 'image_processor.dart' show CropAt, ScaleMode, centered;

export 'face_detector.dart' show Face;

// Cover crops a photo around its center, unless that would cut the head of
// the person it is of. The server (backend/pkg/faces) has the same rule, and
// the same cases in its tests.

/// Of a photo's shorter side: a smaller face is not what it is of
const _minFaceSize = 0.12;

/// Of the largest face: smaller ones are in the background
const _minFaceShare = 0.5;

/// A face ends at the forehead. Its head reaches this much further, of the
/// face's height and width.
const _hairAbove = 0.4;
const _chinBelow = 0.1;
const _headBeside = 0.3;

/// Left around a head that has to be moved into view, of its size
const _margin = 0.1;

/// A part of a photo, as fractions of its width and height.
typedef Area = ({double x, double y, double w, double h});

/// The area of a photo of [photoW] × [photoH] to keep when it is cropped to
/// the shape [boxW] × [boxH]: the heads of its main faces, or of the
/// largest when they don't all fit. Null when no face is large enough. [found] has the largest first.
Area? subjectOf(List<Face> found, num photoW, num photoH, num boxW, num boxH) {
  final least = _minFaceSize * math.min(photoW, photoH);
  final large = [
    for (final f in found)
      if (math.max(f.w * photoW, f.h * photoH) >= least) f,
  ];
  if (large.isEmpty) return null;
  final area = large.first.w * large.first.h * _minFaceShare * _minFaceShare;
  final first = _head(large.first);
  var (x1, y1) = (first.x, first.y);
  var (x2, y2) = (x1 + first.w, y1 + first.h);
  for (final f in large.skip(1)) {
    if (f.w * f.h < area) continue;
    final head = _head(f);
    x1 = math.min(x1, head.x);
    y1 = math.min(y1, head.y);
    x2 = math.max(x2, head.x + head.w);
    y2 = math.max(y2, head.y + head.h);
  }
  final (seenW, seenH) = _visible(photoW, photoH, boxW, boxH);
  return x2 - x1 > seenW || y2 - y1 > seenH
      ? first
      : (x: x1, y: y1, w: x2 - x1, h: y2 - y1);
}

/// Where the head of a face is, as far as it is in the photo.
Area _head(Face f) {
  final x = math.max(0.0, f.x - _headBeside * f.w);
  final y = math.max(0.0, f.y - _hairAbove * f.h);
  return (
    x: x,
    y: y,
    w: math.min(1.0, f.x + (1 + _headBeside) * f.w) - x,
    h: math.min(1.0, f.y + (1 + _chinBelow) * f.h) - y,
  );
}

/// How much of a photo's width and height cover shows in a box.
(double, double) _visible(num photoW, num photoH, num boxW, num boxH) {
  final photo = photoW * boxH, box = boxW * photoH;
  return (math.min(1, box / photo), math.min(1, photo / box));
}

/// Where to crop a photo to a box and have [keep] in view.
CropAt positionOf(Area keep, num photoW, num photoH, num boxW, num boxH) {
  final (w, h) = _visible(photoW, photoH, boxW, boxH);
  return (
    x: _position(keep.x, keep.x + keep.w, w),
    y: _position(keep.y, keep.y + keep.h, h),
  );
}

/// Of the [seen] part of one side, for what is from [a] to [b] on it.
double _position(double a, double b, double seen) {
  const slack = 1e-9;
  final cut = 1 - seen;
  if (cut < slack) return 0.5;
  var start = cut / 2;
  if (a >= start - slack && b <= start + seen + slack) return 0.5;
  final room = _margin * (b - a);
  final from = math.max(0.0, a - room), to = math.min(1.0, b + room);
  if (to - from > seen) {
    start = (a + b - seen) / 2;
  } else if (from < start) {
    start = from;
  } else {
    start = to - seen;
  }
  return (start / cut).clamp(0.0, 1.0);
}

/// Where a photo with [faces] is cropped to a box.
CropAt cropAround(
  List<Face> faces,
  num photoW,
  num photoH,
  num boxW,
  num boxH,
) => switch (subjectOf(faces, photoW, photoH, boxW, boxH)) {
  final keep? => positionOf(keep, photoW, photoH, boxW, boxH),
  null => centered,
};

/// Where [mode] crops [photo] to fill [width] × [height].
Future<CropAt> cropFor(
  ScaleMode mode,
  img.Image photo,
  num width,
  num height,
) async => mode == ScaleMode.cover
    ? cropAround(await facesIn(photo), photo.width, photo.height, width, height)
    : centered;

extension CropAlignment on CropAt {
  /// The same for an image widget that covers its box
  Alignment get alignment => Alignment(2 * x - 1, 2 * y - 1);
}

/// Kept with the photo, which is made anew with each change of a setting
final _known = Expando<Future<List<Face>>>();

/// The faces in [photo], looked for once and off the UI thread. None if that
/// fails: a photo is then cropped around its center.
Future<List<Face>> facesIn(img.Image photo) =>
    _known[photo] ??= _look(photo).catchError((Object e) {
      debugPrint('Could not look for faces: $e');
      return const <Face>[];
    });

Future<List<Face>> _look(img.Image photo) async {
  final weights = await rootBundle.load('assets/yunet.bin');
  return Isolate.run(() => detectFaces(photo, weights));
}

/// Names the detector on the page of licenses, which knows only packages.
void registerFaceDetectorLicense() => LicenseRegistry.addLicense(() async* {
  yield LicenseEntryWithLineBreaks([
    'YuNet',
  ], await rootBundle.loadString('assets/LICENSE.yunet'));
});
