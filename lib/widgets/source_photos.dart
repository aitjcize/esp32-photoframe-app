import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../models/server.dart';
import '../providers/server_provider.dart';
import '../screens/photo_view.dart';
import '../services/server_photo_pages.dart';
import '../services/server_sources.dart';
import 'dialogs.dart';
import 'server_thumbnail.dart';

/// The photos a place on a page can have, as a sliver. One that is opened can
/// be shown there.
class SourcePhotos extends StatefulWidget {
  SourcePhotos({
    required this.photos,
    required this.onPage,
    required this.onShow,
  }) : super(
         // Others are another list
         key: ValueKey(
           '${photos['source']} ${photos['connection_id']} '
           '${photos['album_ids']}',
         ),
       );

  /// Where they are from, as a page has it
  final Map<String, dynamic> photos;

  /// The page with a photo in this place
  final Widget Function(ServerPhoto photo) onPage;
  final ValueChanged<ServerPhoto> onShow;

  /// Whether there are any to see: some are only made when a frame asks.
  static bool has(Map<String, dynamic>? photos) =>
      ServerSources.canBrowse(photos?['source'] as String? ?? '');

  @override
  State<SourcePhotos> createState() => _SourcePhotosState();
}

class _SourcePhotosState extends State<SourcePhotos> {
  late final _pages = ServerPhotoPages(
    source: widget.photos['source'] as String,
    connection: (widget.photos['connection_id'] as num?)?.toInt(),
    albums: [
      for (final id in widget.photos['album_ids'] as List? ?? const [])
        (id as num).toInt(),
    ],
  );
  var _photos = const <ServerPhoto>[];
  bool _loading = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    if (_loading || _error != null || !_pages.more) return;
    _loading = true;
    List<ServerPhoto> more = const [];
    String? error;
    try {
      more = await context.read<ServerProvider>().use(_pages.next);
    } catch (e) {
      error = reasonOf(e);
    }
    if (!mounted) return;
    setState(() {
      _loading = false;
      _error = error;
      _photos = [..._photos, ...more];
    });
  }

  Future<void> _open(ServerPhoto photo) async {
    final client = context.read<ServerProvider>().client;
    if (client == null) return;
    final show = await Navigator.push<bool>(
      context,
      MaterialPageRoute(
        builder: (_) => PhotoView(
          heroTag: ServerThumbnail.tag(photo),
          image: CachedNetworkImageProvider(
            client.thumbnailUrl(photo.id),
            headers: client.imageHeaders,
          ),
          caption: photo.caption,
          page: widget.onPage(photo),
          show: true,
        ),
      ),
    );
    if (show == true && mounted) widget.onShow(photo);
  }

  Widget _below() {
    if (_error case final error?) {
      return Column(
        children: [
          Text(error, textAlign: TextAlign.center),
          TextButton(
            onPressed: () => setState(() {
              _error = null;
              _load();
            }),
            child: const Text('Try again'),
          ),
        ],
      );
    }
    return Center(
      child: _loading
          ? const CircularProgressIndicator()
          : _photos.isEmpty
          ? const Text('No photos here yet')
          : null,
    );
  }

  @override
  Widget build(BuildContext context) => SliverPadding(
    padding: const EdgeInsets.fromLTRB(16, 8, 16, 32),
    sliver: SliverMainAxisGroup(
      slivers: [
        SliverToBoxAdapter(
          child: Padding(
            padding: const EdgeInsets.fromLTRB(4, 0, 4, 12),
            child: Text(
              'Tap a photo to show it here now.',
              style: Theme.of(context).textTheme.bodySmall?.copyWith(
                color: Theme.of(context).colorScheme.onSurfaceVariant,
              ),
            ),
          ),
        ),
        SliverGrid.builder(
          gridDelegate: const SliverGridDelegateWithMaxCrossAxisExtent(
            maxCrossAxisExtent: 150,
            crossAxisSpacing: 6,
            mainAxisSpacing: 6,
          ),
          itemCount: _photos.length,
          itemBuilder: (context, index) {
            if (index >= _photos.length - 12) {
              WidgetsBinding.instance.addPostFrameCallback((_) {
                if (mounted) _load();
              });
            }
            final photo = _photos[index];
            return GestureDetector(
              key: ValueKey(photo.id),
              onTap: () => _open(photo),
              child: ClipRRect(
                borderRadius: BorderRadius.circular(6),
                child: ServerThumbnail(photo),
              ),
            );
          },
        ),
        SliverToBoxAdapter(
          child: Padding(padding: const EdgeInsets.all(16), child: _below()),
        ),
      ],
    ),
  );
}
