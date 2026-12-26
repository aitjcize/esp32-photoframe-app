import 'dart:math' as math;
import 'dart:typed_data';

import 'package:image/image.dart' as img;

// YuNet (face_detection_yunet_2023mar in the OpenCV model zoo, MIT,
// assets/LICENSE.yunet), written out as it is small enough not to need a
// machine learning runtime. The server has the same one in Go
// (backend/pkg/faces), with the same weights: a change here goes there too.

/// Longest side of what the detector is given. At half of it, a face seen from
/// the side is easily missed.
const _inputSize = 640;

/// The last level of the network sees blocks of this many pixels
const _inputStep = 32;
const _minScore = 0.7;

/// Boxes overlapping more than this are the same face
const _maxOverlap = 0.3;

/// Where a face is, as fractions of the photo's width and height. The turn is
/// how far the nose is to the right of between the eyes, of the face's width: a
/// face turned that way in the photo. Negative to the left.
typedef Face = ({
  double x,
  double y,
  double w,
  double h,
  double score,
  double turn,
});

/// Finds the faces in [photo], the largest first, with the [weights] in
/// assets/yunet.bin. It takes a moment: see `facesIn`.
List<Face> detectFaces(img.Image photo, ByteData weights) {
  if (photo.width == 0 || photo.height == 0) return const [];
  final scale = _inputSize / math.max(photo.width, photo.height);
  final w = math.max(1, (photo.width * scale).round());
  final h = math.max(1, (photo.height * scale).round());
  final found = _Network(weights).run(_input(photo, w, h));
  double share(double v, int side) => (v / side).clamp(0.0, 1.0);
  return [
    for (final f in found)
      // In the photo only, not the padding or beyond
      if ((share(f.x, w), share(f.y, h)) case (final x, final y))
        (
          x: x,
          y: y,
          w: share(f.x + f.w, w) - x,
          h: share(f.y + f.h, h) - y,
          score: f.score,
          turn: f.turn,
        ),
  ]..sort((a, b) => (b.w * b.h).compareTo(a.w * a.h));
}

/// [photo] at [w] × [h], in the BGR the network was trained on, with zeros to
/// the right and below up to whole blocks.
_Plane _input(img.Image photo, int w, int h) {
  int up(int n) => (n + _inputStep - 1) ~/ _inputStep * _inputStep;
  final rgba = photo.numChannels == 4 && photo.format == img.Format.uint8
      ? photo
      : photo.convert(format: img.Format.uint8, numChannels: 4);
  final from = rgba.getBytes(order: img.ChannelOrder.rgba);
  final wide = photo.width, high = photo.height;
  final across = _shares(wide, w), down = _shares(high, h);
  final to = _Plane(3, up(h), up(w));
  // First each row to its new width, then the columns
  final rows = Float32List(high * w);
  for (var c = 0; c < 3; c++) {
    for (var y = 0; y < high; y++) {
      for (var x = 0; x < w; x++) {
        final (first, shares) = across[x];
        var sum = 0.0;
        for (var i = 0; i < shares.length; i++) {
          sum += shares[i] * from[(y * wide + first + i) * 4 + 2 - c];
        }
        rows[y * w + x] = sum;
      }
    }
    for (var y = 0; y < h; y++) {
      final (first, shares) = down[y];
      for (var x = 0; x < w; x++) {
        var sum = 0.0;
        for (var i = 0; i < shares.length; i++) {
          sum += shares[i] * rows[(first + i) * w + x];
        }
        to.v[(c * to.h + y) * to.w + x] = sum;
      }
    }
  }
  return to;
}

/// The pixels, from the first one on, that make each of [to] when a side of
/// [from] is scaled to it, and how much of each: bilinear, over all of them.
List<(int, Float64List)> _shares(int from, int to) {
  final step = from / to, reach = math.max(1.0, step);
  return List.generate(to, (i) {
    final center = (i + 0.5) * step - 0.5;
    final first = math.max(0, (center - reach).ceil());
    final last = math.min(from - 1, (center + reach).floor());
    final shares = Float64List(last - first + 1);
    var sum = 0.0;
    for (var j = first; j <= last; j++) {
      sum += shares[j - first] = 1 - (j - center).abs() / reach;
    }
    for (var j = 0; j < shares.length; j++) {
      shares[j] /= sum;
    }
    return (first, shares);
  });
}

/// Channels × height × width numbers.
class _Plane {
  _Plane(this.c, this.h, this.w) : v = Float32List(c * h * w);

  final int c, h, w;
  final Float32List v;

  int get size => h * w;

  Float32List channel(int i) =>
      Float32List.sublistView(v, i * size, (i + 1) * size);
}

typedef _Conv = ({
  int inputs,
  int outputs,
  Float32List weight,
  Float32List bias,
});

/// A 1×1 convolution across the channels, then a 3×3 one on each.
typedef _Block = ({_Conv point, _Conv depth});

class _Network {
  _Network(ByteData weights) {
    final values = Float32List(weights.lengthInBytes ~/ 4);
    for (var i = 0; i < values.length; i++) {
      values[i] = weights.getFloat32(i * 4, Endian.little);
    }
    var at = 0;
    Float32List take(int n) => Float32List.sublistView(values, at, at = at + n);
    _Conv read(int inputs, int outputs, int size) => (
      inputs: inputs,
      outputs: outputs,
      weight: take(inputs * outputs * size),
      bias: take(outputs),
    );
    _Block pair(int inputs, int outputs) =>
        (point: read(inputs, outputs, 1), depth: read(1, outputs, 9));

    stem = read(3, 16, 9);
    const channels = [16, 16, 16, 32, 32, 64, 64, 64, 64, 64, 64, 64];
    backbone = [
      for (var i = 0; i + 1 < channels.length; i++)
        pair(channels[i], channels[i + 1]),
    ];
    neck = [for (var i = 0; i < 3; i++) pair(64, 64)];
    List<_Block> heads(int outputs) => [
      for (var level = 0; level < 3; level++) pair(64, outputs),
    ];
    sure = heads(1);
    where = heads(4);
    there = heads(1);
    marks = heads(6);
  }

  late final _Conv stem;

  /// The stem's own second half first
  late final List<_Block> backbone;

  /// For strides 32, 16 and 8
  late final List<_Block> neck;

  /// For strides 8, 16 and 32: whether it is a face, its box, whether there is
  /// anything, and where the eyes and then the nose are
  late final List<_Block> sure, where, there, marks;

  /// The faces in [input], in its pixels.
  List<Face> run(_Plane input) {
    var x = _relu(_stride2(stem, input));
    final levels = <_Plane>[];
    for (final (i, block) in backbone.indexed) {
      x = _relu(_run(block, x));
      if (i case 6 || 8 || 10) levels.add(x);
      if (i case 0 || 4 || 6 || 8) x = _halve(x);
    }
    for (final (i, block) in neck.indexed) {
      final level = 2 - i;
      if (i > 0) _addDoubled(levels[level], levels[level + 1]);
      levels[level] = _relu(_run(block, levels[level]));
    }

    final found = <Face>[];
    for (final (level, x) in levels.indexed) {
      final stride = 8 << level;
      final face = _run(sure[level], x).v, thing = _run(there[level], x).v;
      final box = _run(where[level], x).v, points = _run(marks[level], x).v;
      for (var i = 0; i < x.size; i++) {
        final score = math.sqrt(_sigmoid(face[i]) * _sigmoid(thing[i]));
        if (score < _minScore) continue;
        double at(int k) => box[k * x.size + i];
        final w = math.exp(at(2)) * stride, h = math.exp(at(3)) * stride;
        double mark(int k) => points[2 * k * x.size + i] * stride;
        found.add((
          x: (i % x.w + at(0)) * stride - w / 2,
          y: (i ~/ x.w + at(1)) * stride - h / 2,
          w: w,
          h: h,
          score: score,
          turn: (mark(2) - (mark(0) + mark(1)) / 2) / w,
        ));
      }
    }
    return _distinct(found);
  }
}

double _sigmoid(double v) => 1 / (1 + math.exp(-v));

/// The surest box of each face.
List<Face> _distinct(List<Face> found) {
  found.sort((a, b) => b.score.compareTo(a.score));
  final kept = <Face>[];
  for (final f in found) {
    final again = kept.any((k) {
      final w = math.min(f.x + f.w, k.x + k.w) - math.max(f.x, k.x);
      final h = math.min(f.y + f.h, k.y + k.h) - math.max(f.y, k.y);
      return w > 0 &&
          h > 0 &&
          w * h > _maxOverlap * (f.w * f.h + k.w * k.h - w * h);
    });
    if (!again) kept.add(f);
  }
  return kept;
}

/// A 3×3 convolution at every other pixel.
_Plane _stride2(_Conv k, _Plane x) {
  final y = _Plane(k.outputs, x.h ~/ 2, x.w ~/ 2);
  for (var o = 0; o < k.outputs; o++) {
    final to = y.channel(o)..fillRange(0, y.size, k.bias[o]);
    for (var c = 0; c < k.inputs; c++) {
      final from = x.channel(c), first = (o * k.inputs + c) * 9;
      for (var r = 0; r < y.h; r++) {
        for (var s = 0; s < y.w; s++) {
          var sum = 0.0;
          for (var j = 0; j < 9; j++) {
            final yy = r * 2 + j ~/ 3 - 1, xx = s * 2 + j % 3 - 1;
            if (yy >= 0 && yy < x.h && xx >= 0 && xx < x.w) {
              sum += k.weight[first + j] * from[yy * x.w + xx];
            }
          }
          to[r * y.w + s] += sum;
        }
      }
    }
  }
  return y;
}

_Plane _run(_Block block, _Plane x) {
  final (:point, :depth) = block;
  final mixed = _Plane(point.outputs, x.h, x.w), size = x.size;
  for (var o = 0; o < point.outputs; o++) {
    final to = mixed.channel(o)..fillRange(0, size, point.bias[o]);
    for (var c = 0; c < point.inputs; c++) {
      final w = point.weight[o * point.inputs + c], from = x.channel(c);
      for (var i = 0; i < size; i++) {
        to[i] += w * from[i];
      }
    }
  }
  final y = _Plane(depth.outputs, x.h, x.w);
  for (var o = 0; o < depth.outputs; o++) {
    final from = mixed.channel(o);
    final to = y.channel(o)..fillRange(0, size, depth.bias[o]);
    for (var j = 0; j < 9; j++) {
      final w = depth.weight[o * 9 + j], dy = j ~/ 3 - 1, dx = j % 3 - 1;
      final last = math.min(x.w, x.w - dx), away = dy * x.w + dx;
      for (var r = math.max(0, -dy); r < math.min(x.h, x.h - dy); r++) {
        for (var s = math.max(0, -dx); s < last; s++) {
          to[r * x.w + s] += w * from[r * x.w + s + away];
        }
      }
    }
  }
  return y;
}

_Plane _relu(_Plane x) {
  final v = x.v;
  for (var i = 0; i < v.length; i++) {
    if (v[i] < 0) v[i] = 0;
  }
  return x;
}

/// The largest of each 2×2 pixels.
_Plane _halve(_Plane x) {
  final y = _Plane(x.c, x.h ~/ 2, x.w ~/ 2);
  for (var c = 0; c < x.c; c++) {
    final from = x.channel(c), to = y.channel(c);
    for (var r = 0; r < y.h; r++) {
      for (var s = 0; s < y.w; s++) {
        final at = (r * x.w + s) * 2;
        to[r * y.w + s] = math.max(
          math.max(from[at], from[at + 1]),
          math.max(from[at + x.w], from[at + x.w + 1]),
        );
      }
    }
  }
  return y;
}

/// Adds [small] to [x], each of its pixels to 2×2 of them.
void _addDoubled(_Plane x, _Plane small) {
  for (var c = 0; c < x.c; c++) {
    final to = x.channel(c), from = small.channel(c);
    for (var r = 0; r < x.h; r++) {
      for (var s = 0; s < x.w; s++) {
        to[r * x.w + s] += from[(r ~/ 2) * small.w + s ~/ 2];
      }
    }
  }
}
