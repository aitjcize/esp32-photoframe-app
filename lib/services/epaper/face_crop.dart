import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/painting.dart' show Alignment;
import 'package:flutter/services.dart';
import 'package:image/image.dart' as img;

import '../background.dart';
import 'face_detector.dart';
import 'image_processor.dart' show CropAt, ScaleMode, centered;

export 'face_detector.dart' show Face;

// Cover crops a photo around its center, unless that would cut the head of
// the person it is of. The server (backend/pkg/faces) has the same rule, and
// the same cases in its tests.

/// Of a photo's shorter side: a smaller face is not what it is of
const _minFaceSize = 0.08;

/// Of the largest face: smaller ones are in the background
const _minFaceShare = 0.5;

/// A face ends at the forehead. Its head reaches this much further, of the
/// face's height, and beside it of its width.
const _hairAbove = 0.4;
const _chinBelow = 0.1;
const _headBeside = 0.3;

/// One turned away is narrower, with the back of its head behind it: up to
/// this much of its height
const _headBehind = 0.5;

/// The turn from which a face is turned away. Others can be as narrow, for
/// example with hair over them.
const _minTurn = 0.1;

/// Left around a head that has to be moved into view, of its size
const _margin = 0.1;

/// A part of a photo, as fractions of its width and height.
typedef Area = ({double x, double y, double w, double h});

/// The area of a photo of [photoW] × [photoH] to keep when it is cropped to
/// the shape [boxW] × [boxH]: the heads of its main faces, or of as many as
/// fit together. Null when no face is large enough. [found] has the largest
/// first.
Area? subjectOf(List<Face> found, num photoW, num photoH, num boxW, num boxH) {
  final least = _minFaceSize * math.min(photoW, photoH);
  final large = [
    for (final f in found)
      if (math.max(f.w * photoW, f.h * photoH) >= least) f,
  ];
  if (large.isEmpty) return null;
  final area = large.first.w * large.first.h * _minFaceShare * _minFaceShare;
  final heads = [
    for (final f in large)
      if (f.w * f.h >= area) (head: _head(f, photoW, photoH), size: f.w * f.h),
  ];
  // Cover cuts one side only. Along it, each group of heads runs from the
  // start of one to the end of another.
  final (seenW, seenH) = _visible(photoW, photoH, boxW, boxH);
  final upright = seenH < 1;
  final seen = upright ? seenH : seenW;
  double start(Area a) => upright ? a.y : a.x;
  double end(Area a) => upright ? a.y + a.h : a.x + a.w;
  // The largest faces count most, by area
  var best = heads.first.head;
  var (most, off) = (0.0, 0.0);
  for (final (head: first, size: _) in heads) {
    for (final (head: last, size: _) in heads) {
      final from = start(first), to = end(last);
      if (to - from > seen || start(last) < from || end(first) > to) continue;
      var size = 0.0;
      var group = first;
      for (final h in heads) {
        if (start(h.head) < from || end(h.head) > to) continue;
        size += h.size;
        group = _around(group, h.head);
      }
      // Of equal ones, that nearest to the center
      final away = ((from + to) / 2 - 0.5).abs();
      if (size > most || size == most && away < off) {
        (best, most, off) = (group, size, away);
      }
    }
  }
  return best;
}

Area _around(Area a, Area b) {
  final x = math.min(a.x, b.x), y = math.min(a.y, b.y);
  return (
    x: x,
    y: y,
    w: math.max(a.x + a.w, b.x + b.w) - x,
    h: math.max(a.y + a.h, b.y + b.h) - y,
  );
}

/// Where the head of a face is, as far as it is in the photo.
Area _head(Face f, num photoW, num photoH) {
  final h = f.h * photoH / photoW; // On the scale of the width
  final beside = _headBeside * f.w;
  final behind = math.max(beside, math.min(_headBehind * h, 1.8 * h - 2 * f.w));
  final left = f.turn >= _minTurn ? behind : beside;
  final right = f.turn <= -_minTurn ? behind : beside;
  final x = math.max(0.0, f.x - left);
  final y = math.max(0.0, f.y - _hairAbove * f.h);
  return (
    x: x,
    y: y,
    w: math.min(1.0, f.x + f.w + right) - x,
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
) => [photoW, photoH, boxW, boxH].any((side) => side <= 0)
    ? centered
    : switch (subjectOf(faces, photoW, photoH, boxW, boxH)) {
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
  return inBackground(() => detectFaces(photo, weights));
}

/// Names the detector on the page of licenses, which knows only packages.
void registerFaceDetectorLicense() => LicenseRegistry.addLicense(() async* {
  yield LicenseEntryWithLineBreaks([
    'YuNet',
  ], await rootBundle.loadString('assets/LICENSE.yunet'));
});
