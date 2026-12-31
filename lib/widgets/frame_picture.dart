import 'dart:typed_data';

import 'package:flutter/material.dart';

import 'face_alignment.dart';

/// A picture as it hangs on the wall: a moulding, a white mat, the picture.
/// It takes the [shape] of the panel, or else of [image], within the space it
/// is given, so a portrait frame looks like one. Without an image the panel is
/// blank, but for [note].
class FramePicture extends StatelessWidget {
  const FramePicture({
    super.key,
    this.image,
    this.shape,
    this.around,
    this.keepFaces = false,
    this.note,
    this.shrinkWrap = false,
    this.semanticLabel,
    this.child,
  });

  FramePicture.bytes(
    Uint8List? bytes, {
    super.key,
    this.shape,
    this.note,
    this.shrinkWrap = false,
    this.semanticLabel,
  }) : image = bytes == null ? null : MemoryImage(bytes),
       around = null,
       keepFaces = false,
       child = null;

  static const _widestMat = 18.0, _widestMoulding = 6.0;

  /// What the mat and moulding of a large one add to its width and height
  static const widestBorder = 2 * (_widestMat + _widestMoulding);

  final ImageProvider? image;

  /// Width over height of the panel as it hangs. A frame shown a photo from
  /// elsewhere hands back all of it, and not only what fits its panel.
  final double? shape;

  /// The color around a picture shown whole on a panel of another [shape].
  /// Null: it fills the panel.
  final Color? around;

  /// Whether a picture that fills the panel is cropped with its faces in view,
  /// or around its center
  final bool keepFaces;
  final String? note;

  /// Whether it is only as high as the picture, rather than centered in the
  /// height it is given
  final bool shrinkWrap;
  final String? semanticLabel;

  /// Drawn on the panel in place of an image
  final Widget? child;

  Widget _covering(ImageProvider image, Widget Function(Alignment) builder) =>
      switch (shape) {
        final shape? when keepFaces && around == null => FaceAlignment(
          image: image,
          shape: shape,
          // As it flew here
          fromCenter: true,
          builder: builder,
        ),
        _ => builder(Alignment.center),
      };

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, box) {
      final dark = Theme.of(context).brightness == Brightness.dark;
      final short = box.biggest.shortestSide;
      final mat = (short * 0.07).clamp(3.0, _widestMat);
      final moulding = (short * 0.025).clamp(1.5, _widestMoulding);
      Widget blank([String? note]) => AspectRatio(
        aspectRatio: shape ?? 5 / 3,
        child: ColoredBox(
          color: const Color(0xFFD9DCDA),
          child: note == null
              ? null
              : FittedBox(
                  fit: BoxFit.scaleDown,
                  child: Text(
                    note,
                    textAlign: TextAlign.center,
                    // In full: it also flies between screens, outside a page
                    style: const TextStyle(
                      color: Color(0xFF5F6663),
                      fontSize: 12,
                      fontWeight: FontWeight.w400,
                      decoration: TextDecoration.none,
                    ),
                  ),
                ),
        ),
      );
      return Center(
        heightFactor: shrinkWrap ? 1 : null,
        child: Container(
          padding: EdgeInsets.all(moulding),
          decoration: BoxDecoration(
            // On a dark wall it is the moulding that catches the light
            color: dark ? const Color(0xFF6B5442) : const Color(0xFF2A2420),
            borderRadius: BorderRadius.circular(2),
            boxShadow: [
              BoxShadow(
                color: const Color(0x40000000),
                blurRadius: short * 0.08,
                offset: Offset(0, short * 0.035),
              ),
            ],
          ),
          child: Container(
            padding: EdgeInsets.all(mat),
            color: dark ? const Color(0xFFCFD1CE) : const Color(0xFFFBFBF9),
            child: switch (image) {
              _ when child != null => child,
              null => blank(note),
              final image => _covering(
                image,
                (alignment) => Image(
                  image: image,
                  fit: shape == null || around != null
                      ? BoxFit.contain
                      : BoxFit.cover,
                  alignment: alignment,
                  gaplessPlayback: true,
                  semanticLabel: semanticLabel,
                  // The panel stays blank rather than shrink to nothing
                  frameBuilder: (_, child, frame, _) => frame == null
                      ? blank()
                      : shape == null
                      ? child
                      : AspectRatio(
                          aspectRatio: shape!,
                          child: around == null
                              ? child
                              : ColoredBox(color: around!, child: child),
                        ),
                  errorBuilder: (_, _, _) => blank(note),
                ),
              ),
            },
          ),
        ),
      );
    },
  );
}
