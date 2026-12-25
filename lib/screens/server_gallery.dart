import 'dart:async';

import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/material.dart';
import 'package:image_picker/image_picker.dart';
import 'package:provider/provider.dart';

import '../models/server.dart';
import '../providers/device_provider.dart';
import '../providers/server_provider.dart';
import '../services/server_client.dart';
import 'server_screen.dart';

enum _PhotoAction { show, move, delete }

/// The photos on the PhotoFrame server: browse, upload, file in albums, and
/// show one on the connected frame.
class ServerGallery extends StatefulWidget {
  const ServerGallery({super.key});

  @override
  State<ServerGallery> createState() => _ServerGalleryState();
}

class _ServerGalleryState extends State<ServerGallery> {
  List<ServerAlbum> _albums = const [];

  /// Null shows every photo.
  ServerAlbum? _album;
  List<ServerPhoto> _photos = const [];
  int _total = 0;

  /// How many the server has handed out, those shown twice included
  int _offset = 0;
  bool _loading = true;
  bool _loadingMore = false;
  String? _error;

  /// What an upload is doing
  String? _busy;

  /// Tells answers for the album shown from late ones for the last
  int _view = 0;
  Uri? _address;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    // Also after signing in, here or to another server
    final server = context.watch<ServerProvider>();
    final address = server.isConnected ? server.address : null;
    if (address == _address) return;
    _address = address;
    // Nothing on its way for the last one counts
    _view++;
    _album = null;
    _albums = const [];
    _photos = const [];
    if (address != null) unawaited(_load());
  }

  Future<void> _load() async {
    final view = ++_view;
    final server = context.read<ServerProvider>();
    // It ends this view's earlier pages too
    _loadingMore = false;
    _loading = _photos.isEmpty;
    _error = null;
    try {
      final (albums, page) = await (
        server.use((c) => c.albums()),
        server.use((c) => c.photos(album: _album?.id)),
      ).wait;
      if (!mounted || view != _view) return;
      final album = albums.where((a) => a.id == _album?.id).firstOrNull;
      if (album == null && _album != null) {
        // Gone, so these weren't all the photos
        _album = null;
        _photos = const [];
        return setState(() {
          _load();
        });
      }
      setState(() {
        _albums = albums;
        _album = album;
        _photos = page.photos;
        _offset = page.photos.length;
        _total = page.total;
        _loading = false;
      });
    } on ParallelWaitError catch (e) {
      if (!mounted || view != _view) return;
      final (albums, photos) = e.errors as (AsyncError?, AsyncError?);
      setState(() {
        _loading = false;
        _error = _reason((albums ?? photos)!.error);
      });
    }
  }

  Future<void> _loadMore() async {
    if (_loadingMore || _loading || _offset >= _total) return;
    _loadingMore = true;
    final view = _view, shown = _photos.length;
    try {
      final page = await context.read<ServerProvider>().use(
        (c) => c.photos(album: _album?.id, offset: _offset),
      );
      if (!mounted || view != _view) return;
      setState(() {
        // Photos added meanwhile shift the pages
        final known = {for (final p in _photos) p.id};
        _photos = [..._photos, ...page.photos.where((p) => known.add(p.id))];
        _offset += page.photos.length;
        _total = page.photos.isEmpty ? _offset : page.total;
        _loadingMore = false;
      });
      // Nothing new to scroll to would end it here
      if (_photos.length == shown) unawaited(_loadMore());
    } catch (e) {
      if (!mounted || view != _view) return;
      // Pulling to refresh tries again
      _loadingMore = false;
      _total = _offset;
      _say('Could not load more: ${_reason(e)}');
    }
  }

  static String _reason(Object error) =>
      error is ServerException ? error.message : '$error';

  void _say(String text) {
    if (!mounted) return;
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(text)));
  }

  void _select(ServerAlbum? album) {
    if (album?.id == _album?.id) return;
    setState(() {
      _album = album;
      _photos = const [];
      _load();
    });
  }

  Future<void> _upload() async {
    final source = await showModalBottomSheet<ImageSource>(
      context: context,
      builder: (context) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            ListTile(
              leading: const Icon(Icons.photo_library),
              title: const Text('Choose photos'),
              onTap: () => Navigator.pop(context, ImageSource.gallery),
            ),
            ListTile(
              leading: const Icon(Icons.camera_alt),
              title: const Text('Take a photo'),
              onTap: () => Navigator.pop(context, ImageSource.camera),
            ),
          ],
        ),
      ),
    );
    if (source == null) return;
    final List<XFile> files;
    try {
      final picker = ImagePicker();
      files = source == ImageSource.gallery
          ? await picker.pickMultiImage()
          : [?await picker.pickImage(source: source)];
    } catch (e) {
      return _say('Could not open the photos: $e');
    }
    if (files.isEmpty || !mounted) return;
    final server = context.read<ServerProvider>();
    final album = _album?.isGallery == true ? _album : null;
    String? problem;
    var sent = 0;
    for (final file in files) {
      if (!mounted) return;
      setState(
        () => _busy = files.length == 1
            ? 'Uploading…'
            : 'Uploading ${sent + 1} of ${files.length}…',
      );
      try {
        final bytes = await file.readAsBytes();
        await server.use((c) => c.upload(bytes, file.name, album: album?.id));
        sent++;
      } catch (e) {
        problem = _reason(e);
        break;
      }
    }
    if (!mounted) return;
    setState(() => _busy = null);
    if (sent > 0) await _load();
    if (problem != null) {
      _say(
        files.length == 1
            ? 'Upload failed: $problem'
            : 'Uploaded $sent of ${files.length}: $problem',
      );
    }
  }

  Future<void> _createAlbum() async {
    var name = '';
    final given = await showDialog<String>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('New album on the server'),
        content: TextField(
          autofocus: true,
          onChanged: (text) => name = text,
          onSubmitted: (text) => Navigator.pop(context, text),
          decoration: const InputDecoration(hintText: 'Album name'),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, name),
            child: const Text('Create'),
          ),
        ],
      ),
    );
    if (given == null || given.trim().isEmpty || !mounted) return;
    try {
      final album = await context.read<ServerProvider>().use(
        (c) => c.createAlbum(given.trim()),
      );
      if (mounted) _select(album);
    } on ServerException catch (e) {
      _say('Could not create the album: ${e.message}');
    }
  }

  Future<void> _open(ServerPhoto photo) async {
    final frame = context.read<DeviceProvider>().device;
    final action = await showDialog<_PhotoAction>(
      context: context,
      builder: (context) => AlertDialog(
        scrollable: true,
        content: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            _thumbnail(photo, BoxFit.contain),
            if (photo.caption.isNotEmpty) ...[
              const SizedBox(height: 12),
              Text(photo.caption),
            ],
          ],
        ),
        actions: [
          if (photo.isGallery) ...[
            IconButton(
              onPressed: () => Navigator.pop(context, _PhotoAction.delete),
              tooltip: 'Delete from the server',
              icon: const Icon(Icons.delete_outline),
            ),
            IconButton(
              onPressed: () => Navigator.pop(context, _PhotoAction.move),
              tooltip: 'Move to an album',
              icon: const Icon(Icons.drive_file_move_outline),
            ),
          ],
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('Close'),
          ),
          if (frame != null)
            FilledButton(
              onPressed: () => Navigator.pop(context, _PhotoAction.show),
              child: const Text('Show on frame'),
            ),
        ],
      ),
    );
    if (!mounted) return;
    switch (action) {
      case _PhotoAction.show:
        await _show(photo);
      case _PhotoAction.move:
        await _move(photo);
      case _PhotoAction.delete:
        await _delete(photo);
      case null:
    }
  }

  Future<void> _show(ServerPhoto photo) async {
    final frames = context.read<DeviceProvider>();
    final server = context.read<ServerProvider>();
    final messenger = ScaffoldMessenger.of(context);
    final device = frames.device, api = frames.apiClient;
    final navigator = Navigator.of(context);
    final address = server.address;
    if (device == null || api == null) return;
    // Another frame may be opened, or this one left, during any wait
    bool current() => identical(frames.apiClient, api);
    messenger
      ..clearSnackBars()
      ..removeCurrentSnackBar();
    var busy = true;
    final progress = messenger.showSnackBar(
      const SnackBar(
        content: Text('Updating the frame…'),
        duration: Duration(minutes: 4),
      ),
    );
    unawaited(progress.closed.then((_) => busy = false));
    // Only this one: by then the next frame may show its own
    void done() {
      if (busy && messenger.mounted) progress.close();
    }

    String said;
    SnackBarAction? action;
    try {
      // Wakes the frame if it is asleep, this phone's Bluetooth first
      final info = await api.getSystemInfo(wake: true);
      if (!current()) return done();
      final shown = await server.use(at: address, (client) async {
        final frame = matchServerFrame(
          await client.frames(),
          frameId: info.deviceId,
          host: device.host,
        );
        if (frame == null) return false;
        if (!current()) return true;
        await client.show(frame, photo.id);
        return true;
      });
      said = shown
          ? 'Display updated'
          : '${device.name} is not on your PhotoFrame server yet.';
      if (!shown) {
        action = SnackBarAction(
          label: 'Add it',
          onPressed: () {
            if (navigator.mounted) navigator.push(_serverRoute());
          },
        );
      }
    } catch (e) {
      said = 'Failed: ${_reason(e)}';
    }
    done();
    if (!messenger.mounted || !current()) return;
    messenger.showSnackBar(SnackBar(content: Text(said), action: action));
  }

  static Route<void> _serverRoute() =>
      MaterialPageRoute(builder: (_) => const ServerScreen());

  void _openServer() => Navigator.push(context, _serverRoute());

  Future<void> _move(ServerPhoto photo) async {
    final target = await showModalBottomSheet<({int? id})>(
      context: context,
      builder: (context) => SafeArea(
        child: ListView(
          shrinkWrap: true,
          children: [
            const ListTile(title: Text('Move to')),
            ListTile(
              leading: const Icon(Icons.photo_library_outlined),
              title: const Text('No album'),
              onTap: () => Navigator.pop(context, (id: null)),
            ),
            for (final album in _albums.where((a) => a.isGallery))
              ListTile(
                leading: const Icon(Icons.photo_album_outlined),
                title: Text(album.name),
                onTap: () => Navigator.pop(context, (id: album.id)),
              ),
          ],
        ),
      ),
    );
    if (target == null || !mounted) return;
    await _change((c) => c.movePhoto(photo.id, target.id), 'move');
  }

  Future<void> _delete(ServerPhoto photo) async {
    final sure = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Delete this photo?'),
        content: const Text(
          'It is deleted from your PhotoFrame server, for every frame.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text('Delete'),
          ),
        ],
      ),
    );
    if (sure != true || !mounted) return;
    await _change((c) => c.deletePhoto(photo.id), 'delete');
  }

  Future<void> _change(
    Future<void> Function(ServerClient) change,
    String verb,
  ) async {
    try {
      await context.read<ServerProvider>().use(change);
    } on ServerException catch (e) {
      return _say('Could not $verb the photo: ${e.message}');
    }
    if (mounted) await _load();
  }

  Widget _thumbnail(ServerPhoto photo, BoxFit fit) {
    final blank = ColoredBox(
      color: Theme.of(context).colorScheme.surfaceContainerHighest,
      child: const SizedBox(height: 100),
    );
    // Signed out while it is on its way off screen
    final client = context.read<ServerProvider>().client;
    if (client == null) return blank;
    final url = client.thumbnailUrl(photo.id);
    return CachedNetworkImage(
      imageUrl: url,
      httpHeaders: client.imageHeaders,
      fit: fit,
      placeholder: (_, _) => blank,
      errorWidget: (_, _, _) => const Icon(Icons.broken_image),
    );
  }

  @override
  Widget build(BuildContext context) {
    if (!context.watch<ServerProvider>().isConnected) {
      return Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Text('Your login to the server has ended.'),
            const SizedBox(height: 8),
            FilledButton(onPressed: _openServer, child: const Text('Sign in')),
          ],
        ),
      );
    }
    return Stack(
      children: [
        Column(
          children: [
            const SizedBox(height: 12),
            SizedBox(
              height: 44,
              child: ListView(
                scrollDirection: Axis.horizontal,
                padding: const EdgeInsets.symmetric(horizontal: 16),
                children: [
                  _chip('All photos', null),
                  for (final album in _albums)
                    _chip(
                      album.isGallery || album.connection.isEmpty
                          ? album.name
                          : '${album.name} · ${album.connection}',
                      album,
                    ),
                  ActionChip(
                    avatar: const Icon(Icons.add),
                    label: const Text('New album'),
                    onPressed: _createAlbum,
                  ),
                ],
              ),
            ),
            const SizedBox(height: 8),
            const Divider(height: 1),
            Expanded(child: _grid(context)),
          ],
        ),
        Positioned(
          right: 16,
          bottom: 16,
          child: _busy != null
              ? Card(
                  child: Padding(
                    padding: const EdgeInsets.all(16),
                    child: Text(_busy!),
                  ),
                )
              : FloatingActionButton(
                  heroTag: 'server-upload',
                  onPressed: _upload,
                  tooltip: 'Upload to the server',
                  child: const Icon(Icons.upload),
                ),
        ),
      ],
    );
  }

  Widget _chip(String label, ServerAlbum? album) => Padding(
    padding: const EdgeInsets.only(right: 8),
    child: ChoiceChip(
      label: Text(label),
      selected: album?.id == _album?.id,
      onSelected: (_) => _select(album),
    ),
  );

  Widget _grid(BuildContext context) {
    if (_error case final error?) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(error, textAlign: TextAlign.center),
              const SizedBox(height: 8),
              FilledButton(
                onPressed: () => setState(() {
                  _load();
                }),
                child: const Text('Try again'),
              ),
            ],
          ),
        ),
      );
    }
    if (_loading) return const Center(child: CircularProgressIndicator());
    return RefreshIndicator(
      onRefresh: _load,
      child: CustomScrollView(
        physics: const AlwaysScrollableScrollPhysics(),
        slivers: [
          if (_photos.isEmpty)
            const SliverFillRemaining(
              hasScrollBody: false,
              child: Center(child: Text('No photos here yet')),
            ),
          SliverPadding(
            // Room for the upload button
            padding: const EdgeInsets.fromLTRB(8, 8, 8, 88),
            sliver: SliverGrid.builder(
              gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
                crossAxisCount: 3,
                crossAxisSpacing: 4,
                mainAxisSpacing: 4,
              ),
              itemCount: _photos.length,
              itemBuilder: (context, index) {
                if (index >= _photos.length - 12) {
                  WidgetsBinding.instance.addPostFrameCallback((_) {
                    if (mounted) _loadMore();
                  });
                }
                final photo = _photos[index];
                return GestureDetector(
                  key: ValueKey(photo.id),
                  onTap: () => _open(photo),
                  child: _thumbnail(photo, BoxFit.cover),
                );
              },
            ),
          ),
        ],
      ),
    );
  }
}
