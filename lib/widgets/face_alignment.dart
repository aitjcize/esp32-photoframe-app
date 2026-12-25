import 'package:flutter/material.dart';

import '../services/epaper/decode.dart';
import '../services/epaper/face_crop.dart';

/// Tells [builder] where to align [image] so that it covers a box of [shape]
/// with the face it is of in view, as cover does on a frame. That is the
/// center until the face is found, which takes a moment.
class FaceAlignment extends StatefulWidget {
  const FaceAlignment({
    super.key,
    required this.image,
    required this.shape,
    this.fromCenter = false,
    required this.builder,
  });

  final ImageProvider image;

  /// Width over height
  final double shape;

  /// Whether it was shown centered before, so that it moves from there even if
  /// the faces are known by now
  final bool fromCenter;
  final Widget Function(Alignment at) builder;

  @override
  State<FaceAlignment> createState() => _FaceAlignmentState();
}

/// A photo's size and the faces in it
typedef _Seen = ({int width, int height, List<Face> faces});

class _FaceAlignmentState extends State<FaceAlignment> {
  /// Kept as long as the picture is loaded, for the next to show it
  static final _known = Expando<_Seen>();

  _Seen? _seen;
  Alignment _at = Alignment.center;

  ImageStream? _loading;
  late final _listener = ImageStreamListener(
    _look,
    // The picture itself says that it can't be shown
    onError: (_, _) {},
  );

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_loading == null) _load();
  }

  @override
  void didUpdateWidget(FaceAlignment old) {
    super.didUpdateWidget(old);
    if (widget.image == old.image) return;
    // Cropped as before until the faces in this one are known: it may be the
    // same photo in more detail
    _load();
  }

  void _load() {
    _loading?.removeListener(_listener);
    // Set first: a picture already loaded is told of at once
    final loading = _loading = widget.image.resolve(
      createLocalImageConfiguration(context),
    );
    loading.addListener(_listener);
  }

  @override
  void dispose() {
    _loading?.removeListener(_listener);
    super.dispose();
  }

  Future<void> _look(ImageInfo info, bool atOnce) async {
    final image = widget.image, picture = _loading?.completer;
    try {
      if (picture != null && _known[picture] != null) {
        _seen = _known[picture];
        // Else it is about to build
        if (!atOnce) setState(() {});
        return;
      }
      final photo = await pixelsOf(info.image);
      if (photo == null) return;
      final seen = (
        width: photo.width,
        height: photo.height,
        faces: await facesIn(photo),
      );
      if (picture != null) _known[picture] = seen;
      if (mounted && widget.image == image) setState(() => _seen = seen);
    } finally {
      info.dispose();
    }
  }

  @override
  Widget build(BuildContext context) {
    // Not while a hero flies in its place: it would jump on landing
    if (TickerMode.valuesOf(context).enabled) {
      _at = switch (_seen) {
        (:final width, :final height, :final faces) => cropAround(
          faces,
          width,
          height,
          widget.shape,
          1,
        ).alignment,
        null => Alignment.center,
      };
    }
    return TweenAnimationBuilder(
      tween: AlignmentTween(
        begin: widget.fromCenter ? Alignment.center : null,
        end: _at,
      ),
      duration: MediaQuery.disableAnimationsOf(context)
          ? Duration.zero
          : const Duration(milliseconds: 250),
      curve: Curves.easeInOut,
      builder: (_, at, _) => widget.builder(at),
    );
  }
}
