import 'dart:async';

import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../models/server.dart';
import '../providers/server_provider.dart';

/// A small picture of a photo on the server, filling its space.
class ServerThumbnail extends StatelessWidget {
  const ServerThumbnail(this.photo, {super.key});

  final ServerPhoto photo;

  /// For it to grow into the photo opened
  static String tag(ServerPhoto photo) => 'server-photo:${photo.id}';

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final blank = ColoredBox(
      color: scheme.surfaceContainerHighest,
      child: const SizedBox.expand(),
    );
    // Signed out while it is on its way off screen
    final client = context.read<ServerProvider>().client;
    if (client == null) return blank;
    final url = client.thumbnailUrl(photo.id);
    return CachedNetworkImage(
      imageUrl: url,
      httpHeaders: client.imageHeaders,
      fit: BoxFit.cover,
      placeholder: (_, _) => blank,
      errorWidget: (_, _, _) => ColoredBox(
        color: scheme.surfaceContainerHighest,
        child: Icon(Icons.image_not_supported_outlined, color: scheme.outline),
      ),
      // What it couldn't show would be kept, and shown as broken again
      errorListener: (_) =>
          unawaited(CachedNetworkImage.evictFromCache(url).then((_) {})),
    );
  }
}
