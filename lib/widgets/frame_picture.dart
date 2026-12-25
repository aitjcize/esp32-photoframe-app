import 'dart:typed_data';

import 'package:flutter/material.dart';

/// A picture as it hangs on the wall: a moulding, a white mat, the picture.
/// It takes the shape of [image] within the space it is given, so a portrait
/// frame looks like one. Without an image the panel is blank.
class FramePicture extends StatelessWidget {
  const FramePicture({super.key, this.image, this.semanticLabel});

  FramePicture.bytes(Uint8List? bytes, {super.key, this.semanticLabel})
    : image = bytes == null ? null : MemoryImage(bytes);

  final ImageProvider? image;
  final String? semanticLabel;

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, box) {
      final dark = Theme.of(context).brightness == Brightness.dark;
      final short = box.biggest.shortestSide;
      final mat = (short * 0.07).clamp(3.0, 18.0);
      final moulding = (short * 0.025).clamp(1.5, 6.0);
      final blank = AspectRatio(
        aspectRatio: 5 / 3,
        child: ColoredBox(
          color: const Color(0xFFD9DCDA),
          child: Icon(
            Icons.image_outlined,
            size: (short * 0.22).clamp(16, 44),
            color: const Color(0xFF9AA19E),
          ),
        ),
      );
      return Center(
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
              null => blank,
              final image => Image(
                image: image,
                fit: BoxFit.contain,
                gaplessPlayback: true,
                semanticLabel: semanticLabel,
                // The panel stays blank rather than shrink to nothing
                frameBuilder: (_, child, frame, _) =>
                    frame == null ? blank : child,
                errorBuilder: (_, _, _) => blank,
              ),
            },
          ),
        ),
      );
    },
  );
}
