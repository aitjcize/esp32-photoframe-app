import 'dart:async';

import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:image_picker/image_picker.dart';
import 'package:provider/provider.dart';

import '../models/album.dart' show Album, PhotoInfo;
import '../models/device.dart' show FrameStorage;
import '../providers/device_provider.dart';
import '../providers/server_provider.dart';
import '../services/api_client.dart' show ApiException, FrameAsleepException;
import '../services/saved_devices.dart';
import '../services/server_sources.dart';
import '../widgets/add_sheet.dart';
import '../widgets/now_showing.dart';
import '../widgets/page_scaffold.dart';
import '../widgets/selectable_photo.dart';
import 'ai_generation_screen.dart';
import 'frame_screen.dart';
import 'photo_view.dart';
import 'preview_screen.dart';
import 'server_gallery.dart';
import 'upload_photos.dart';

class GalleryScreen extends StatefulWidget {
  const GalleryScreen({
    super.key,
    this.bottomBar,
    this.active = true,
    this.picture,
  });

  final Widget? bottomBar;

  /// Whether it is on screen, rather than behind the settings
  final bool active;

  /// One to put on the frame, once it is open
  final Uint8List? picture;

  @override
  State<GalleryScreen> createState() => _GalleryScreenState();
}

class _GalleryScreenState extends State<GalleryScreen> {
  String? _selectedAlbum;
  List<PhotoInfo> _images = [];
  bool _loadingImages = false;
  final Set<String> _selectedImages = {}; // filepaths of selected images
  bool get _isSelecting => _selectedImages.isNotEmpty;
  bool _navigatingAway = false;
  bool _lockoutNoticed = false;
  bool _asleepNoticed = false;
  // Of a frame that doesn't answer, the server has all there is. Stays so
  // while the screen slides away, disconnected
  late final _offline = context.read<DeviceProvider>().stored != null;
  late bool _onServer = _offline;
  // Then it stays on the side they are on
  bool _touched = false;

  @override
  void initState() {
    super.initState();
    Future.microtask(() async {
      if (!mounted || _offline) return;
      final provider = context.read<DeviceProvider>();
      // As it was last time, until the frame says
      _showSide(await provider.loadRotatesFromServer());
      await provider.refreshAll();
      unawaited(_findSide());
      // Re-save device with real name from system-info
      if (provider.device != null) {
        await SavedDevices.addDevice(provider.device!);
      }
      if (provider.albums.isNotEmpty) {
        _selectAlbum(provider.albums.first.name);
      }
      if (widget.picture case final picture? when mounted) {
        await _editPicture(picture, provider.albums.firstOrNull?.name);
      }
    });
  }

  /// Shows the server's photos first for a frame that gets its pictures there.
  Future<void> _findSide() async {
    if (!mounted) return;
    final provider = context.read<DeviceProvider>();
    final server = context.read<ServerProvider?>();
    final device = provider.device, config = provider.config;
    if (server?.address == null || device == null || config == null) return;
    if (device.isHotspot) return;
    try {
      final answer = await server!.use(
        (client) => rotatesFromServer(
          client,
          config,
          frameId: provider.systemInfo?.deviceId ?? device.id,
          host: device.address,
        ),
      );
      // Another frame is open by now
      if (!mounted || provider.device?.onlineKey != device.onlineKey) return;
      _showSide(answer);
      await provider.saveRotatesFromServer(answer);
    } catch (e) {
      debugPrint('Could not tell if the frame uses the server: $e');
    }
  }

  void _showSide(bool server) {
    if (!mounted || _touched || server == _onServer) return;
    setState(() => _onServer = server);
  }

  /// [refresh]: the user asked for the frame's own list. [tapped]: they asked
  /// for the album, which only needs the frame when none of it is cached.
  Future<void> _selectAlbum(
    String album, {
    bool refresh = false,
    bool tapped = false,
  }) async {
    final provider = context.read<DeviceProvider>();

    // Show cached images immediately
    final cached = await provider.loadCachedImages(album);
    if (mounted) {
      setState(() {
        _selectedAlbum = album;
        _images = cached;
        _loadingImages = cached.isEmpty;
      });
    }

    // Refresh from device in background
    try {
      final api = provider.apiClient;
      if (api == null) {
        if (mounted) setState(() => _loadingImages = false);
        return;
      }
      final images = await api.getImages(
        album,
        wake: refresh || (tapped && cached.isEmpty),
      );
      if (mounted && _selectedAlbum == album) {
        setState(() {
          _images = images;
          _loadingImages = false;
        });
      }
      provider.saveCachedImages(album, images);
    } catch (e) {
      if (mounted) {
        setState(() => _loadingImages = false);
        if (_images.isEmpty) {
          ScaffoldMessenger.of(
            context,
          ).showSnackBar(SnackBar(content: Text('Failed to load images: $e')));
        }
      }
    }
  }

  bool _updating = false;

  /// Has the frame redraw its panel by [change], and says how that went.
  Future<void> _update(Future<void> Function(DeviceProvider) change) async {
    final provider = context.read<DeviceProvider>();
    final messenger = ScaffoldMessenger.of(context);
    setState(() => _updating = true);
    String? problem;
    try {
      await change(provider);
      await provider.refreshPicture();
    } catch (e) {
      problem = '$e';
    }
    if (!mounted) return;
    setState(() => _updating = false);
    messenger
      ..hideCurrentSnackBar()
      ..showSnackBar(
        SnackBar(
          content: Text(
            problem == null
                ? 'The frame shows the new picture'
                : 'The frame was not updated: $problem',
          ),
        ),
      );
  }

  Future<void> _nextPicture() => _update((provider) => provider.rotateImage());

  Future<void> _openAiGeneration() async {
    final imageBytes = await Navigator.push<Uint8List>(
      context,
      MaterialPageRoute(builder: (_) => const AiGenerationScreen()),
    );
    if (imageBytes == null || !mounted) return;
    await _editPicture(imageBytes, _selectedAlbum);
  }

  /// Opens a generated picture in the editor.
  Future<void> _editPicture(Uint8List imageBytes, String? album) async {
    final processingSettings = context
        .read<DeviceProvider>()
        .processingSettings;

    final uploaded = await Navigator.push<bool>(
      context,
      MaterialPageRoute(
        builder: (_) => PreviewScreen(
          imageBytes: imageBytes,
          filename: 'ai-generated-${DateTime.now().millisecondsSinceEpoch}.png',
          album: album,
          initialSettings: processingSettings,
        ),
      ),
    );

    if (uploaded == true && _selectedAlbum != null && mounted) {
      _selectAlbum(_selectedAlbum!);
    }
  }

  Future<void> _add() async {
    // Several are saved: a frame without storage shows one
    final several =
        context.read<DeviceProvider>().systemInfo?.keepsPictures ?? true;
    final source = await showAddSheet(context, several: several, ai: true);
    if (!mounted) return;
    switch (source) {
      case PhotoSource.library when several:
        final photos = await ImagePicker().pickMultiImage();
        if (photos.isEmpty || !mounted) return;
        if (photos.length == 1) return _process(photos.single);
        final album = await uploadPhotos(
          context,
          photos,
          album: _selectedAlbum,
        );
        if (album != null && mounted) await _selectAlbum(album);
      case PhotoSource.library:
        await _pickAndProcess(ImageSource.gallery);
      case PhotoSource.camera:
        await _pickAndProcess(ImageSource.camera);
      case PhotoSource.ai:
        await _openAiGeneration();
      case null:
    }
  }

  Future<void> _pickAndProcess(ImageSource source) async {
    final picker = ImagePicker();
    final picked = await picker.pickImage(source: source);
    if (picked == null || !mounted) return;
    await _process(picked);
  }

  /// Opens a photo of the phone's in the editor.
  Future<void> _process(XFile picked) async {
    final bytes = await picked.readAsBytes();
    if (!mounted) return;

    // Use cached processing settings from background refresh
    final processingSettings = context
        .read<DeviceProvider>()
        .processingSettings;

    final uploaded = await Navigator.push<bool>(
      context,
      MaterialPageRoute(
        builder: (_) => PreviewScreen(
          imageBytes: bytes,
          filename: picked.name,
          album: _selectedAlbum,
          initialSettings: processingSettings,
        ),
      ),
    );

    // Refresh album if image was uploaded
    if (uploaded == true && _selectedAlbum != null && mounted) {
      _selectAlbum(_selectedAlbum!);
    }
  }

  CachedNetworkImageProvider? _thumbnail(PhotoInfo image) {
    final provider = context.read<DeviceProvider>();
    final client = provider.apiClient;
    if (client == null) return null;
    final url = client.getImageUrl(
      image.thumbnail != null
          ? '${image.album}/${image.thumbnail}'
          : image.filepath,
    );
    return CachedNetworkImageProvider(
      url,
      headers: client.imageHeaders,
      cacheKey: provider.imageCacheKey(url),
    );
  }

  Future<void> _onImageTap(PhotoInfo image) async {
    final thumbnail = _thumbnail(image);
    if (thumbnail == null) return;
    final action = await Navigator.push<_PhotoAction>(
      context,
      MaterialPageRoute(
        builder: (_) => PhotoView(
          heroTag: image.filepath,
          image: thumbnail,
          show: _PhotoAction.show,
          actions: [
            if (context.read<DeviceProvider>().albums.length > 1)
              (
                icon: Icons.drive_file_move_outline,
                label: 'Move to an album',
                action: _PhotoAction.move,
              ),
            (
              icon: Icons.delete_outline,
              label: 'Delete from the frame',
              action: _PhotoAction.delete,
            ),
          ],
        ),
      ),
    );
    if (!mounted || action == null) return;
    switch (action) {
      case _PhotoAction.show:
        await _update(
          (provider) => provider.apiClient!.displayByPath(image.filepath),
        );
      case _PhotoAction.move:
        await _moveImages({image.filepath});
      case _PhotoAction.delete:
        await _deleteImages({image.filepath});
    }
  }

  Future<void> _createAlbum() async {
    final nameController = TextEditingController();
    final name = await showDialog<String>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('New album'),
        content: TextField(
          controller: nameController,
          decoration: const InputDecoration(
            hintText: 'Album name',
            border: OutlineInputBorder(),
          ),
          autofocus: true,
          onSubmitted: (v) => Navigator.pop(context, v),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, nameController.text),
            child: const Text('Create'),
          ),
        ],
      ),
    );

    if (name == null || name.trim().isEmpty) return;
    if (!mounted) return;

    try {
      final provider = context.read<DeviceProvider>();
      await provider.apiClient!.createAlbum(name.trim());
      await provider.refreshAlbums();
      _selectAlbum(name.trim());
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(SnackBar(content: Text('Failed to create album: $e')));
      }
    }
  }

  Future<void> _toggleAlbumEnabled(Album album, bool enabled) async {
    try {
      await context.read<DeviceProvider>().setAlbumEnabled(album.name, enabled);
      if (mounted) {
        ScaffoldMessenger.of(context)
          ..hideCurrentSnackBar()
          ..showSnackBar(
            SnackBar(
              content: Text(
                enabled
                    ? 'Auto-rotation enabled for "${album.name}"'
                    : 'Auto-rotation disabled for "${album.name}"',
              ),
              duration: const Duration(seconds: 2),
            ),
          );
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(SnackBar(content: Text('Failed to update album: $e')));
      }
    }
  }

  Future<void> _deleteAlbum(String albumName) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Delete album'),
        content: Text('Delete album "$albumName" and all its images?'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            style: FilledButton.styleFrom(
              backgroundColor: Theme.of(context).colorScheme.error,
            ),
            onPressed: () => Navigator.pop(context, true),
            child: const Text('Delete'),
          ),
        ],
      ),
    );

    if (confirmed != true) return;
    if (!mounted) return;

    try {
      final provider = context.read<DeviceProvider>();
      await provider.apiClient!.deleteAlbum(albumName);
      await provider.refreshAlbums();
      if (mounted) {
        if (_selectedAlbum == albumName) {
          setState(() {
            _selectedAlbum = null;
            _images = [];
          });
          if (provider.albums.isNotEmpty) {
            _selectAlbum(provider.albums.first.name);
          }
        }
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(SnackBar(content: Text('Failed to delete album: $e')));
      }
    }
  }

  Future<void> _moveImages(Set<String> images) async {
    final provider = context.read<DeviceProvider>();
    // A selection outlives switching albums: leave out only an album that
    // holds all of it
    final targets = provider.albums
        .map((a) => a.name)
        .where((name) => !images.every((p) => p.startsWith('$name/')))
        .toList();
    final target = await showDialog<String>(
      context: context,
      builder: (context) => SimpleDialog(
        title: const Text('Move to album'),
        children: [
          for (final name in targets)
            SimpleDialogOption(
              onPressed: () => Navigator.pop(context, name),
              child: Text(name),
            ),
        ],
      ),
    );
    if (target == null || !mounted) return;

    final api = provider.apiClient;
    if (api == null) return;

    // Those already there stay put
    final toMove = images.where((p) => !p.startsWith('$target/')).toList();
    final count = toMove.length;
    int moved = 0;
    var asleep = false;
    String? reason;
    for (final filepath in toMove) {
      try {
        await api.moveImage(filepath, target);
        moved++;
      } catch (e) {
        reason ??= describeMoveFailure(e);
        // Don't ask again for each of the rest
        asleep = e is FrameAsleepException;
        if (asleep) break;
      }
    }

    if (mounted) {
      if (!asleep) setState(() => _selectedImages.clear());
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            reason == null
                ? 'Moved ${_photos(moved)} to $target'
                : 'Moved $moved of ${_photos(count)} to $target: $reason',
          ),
        ),
      );
      if (_selectedAlbum != null) _selectAlbum(_selectedAlbum!);
    }
  }

  Future<void> _deleteImages(Set<String> images) async {
    final count = images.length;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(
          count == 1 ? 'Delete this photo?' : 'Delete $count photos?',
        ),
        content: Text(
          '${count == 1 ? 'It is' : 'They are'} deleted from the frame.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            style: FilledButton.styleFrom(
              backgroundColor: Theme.of(context).colorScheme.error,
            ),
            onPressed: () => Navigator.pop(context, true),
            child: const Text('Delete'),
          ),
        ],
      ),
    );

    if (confirmed != true) return;
    if (!mounted) return;

    final api = context.read<DeviceProvider>().apiClient;
    if (api == null) return;

    int deleted = 0;
    FrameAsleepException? asleep;
    for (final filepath in images.toList()) {
      try {
        await api.deleteImage(filepath);
        deleted++;
      } on FrameAsleepException catch (e) {
        asleep = e;
        break;
      } catch (_) {}
    }

    if (mounted) {
      if (asleep == null) setState(() => _selectedImages.clear());
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            'Deleted ${_photos(deleted)}${asleep == null ? '' : ': $asleep'}',
          ),
        ),
      );
      if (_selectedAlbum != null) _selectAlbum(_selectedAlbum!);
    }
  }

  @override
  Widget build(BuildContext context) {
    final provider = context.watch<DeviceProvider>();
    final albums = provider.albums;

    // Navigate back if device goes offline (once only), which also closes an
    // editor open above. One that can be woken needs neither.
    if (provider.deviceOffline &&
        !provider.asleep &&
        widget.active &&
        !_navigatingAway) {
      _navigatingAway = true;
      // Read before disconnect(), which clears it. A frame that started asking
      // for a password is not offline, and saying so would send the owner
      // chasing the wrong fault.
      final needsPassword = provider.needsPassword;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) {
          provider.disconnect();
          leaveFrame(context);
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(
              content: Text(
                needsPassword
                    ? 'This frame needs a password \u2014 tap it to enter one'
                    : 'The frame went offline',
              ),
            ),
          );
        }
      });
    }

    // A lockout (too many wrong passwords from this phone's address) is not
    // offline: the frame is up, the keep-alive goes on and clears it once the
    // lockout ends. So stay, and say so once per lockout.
    if (provider.lockedOut && !_lockoutNoticed) {
      _lockoutNoticed = true;
      final message = describeLockout(provider.lockoutWait);
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) {
          ScaffoldMessenger.of(
            context,
          ).showSnackBar(SnackBar(content: Text(message)));
        }
      });
    } else if (!provider.lockedOut) {
      _lockoutNoticed = false;
    }

    if (provider.asleep && !_asleepNoticed) {
      _asleepNoticed = true;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            const SnackBar(
              content: Text('The frame is asleep. Using it wakes it.'),
            ),
          );
        }
      });
    } else if (!provider.asleep) {
      _asleepNoticed = false;
    }

    // On the frame's own hotspot, the phone and the frame are both out of the
    // server's reach
    final hasServer =
        context.watch<ServerProvider?>()?.address != null &&
        provider.device?.isHotspot != true;
    final onServer = _onServer && hasServer;

    final album = albums.where((a) => a.name == _selectedAlbum).firstOrNull;
    return PopScope(
      canPop: !_isSelecting || !widget.active,
      onPopInvokedWithResult: (popped, _) {
        if (!popped) setState(_selectedImages.clear);
      },
      child: Listener(
        onPointerDown: (_) => _touched = true,
        child: PageScaffold(
          appBar: _isSelecting ? _selectionBar(albums) : _frameBar(provider),
          // The picture makes room for the photos on the way down
          body: NestedScrollView(
            headerSliverBuilder: (_, _) => [
              SliverToBoxAdapter(
                child: NowShowing(
                  onNext: _offline ? null : _nextPicture,
                  busy: _updating,
                ),
              ),
            ],
            body: Column(
              children: [
                if (hasServer) _placeSwitch(onServer),
                if (onServer)
                  Expanded(
                    child: ServerGallery(forFrame: true, active: widget.active),
                  )
                else if (_offline)
                  const Expanded(
                    child: _Note(
                      icon: Icons.bedtime_outlined,
                      title: 'This frame is offline',
                      text:
                          'The photos stored on it can only be seen while it is '
                          'awake. Go back and open it again then.',
                    ),
                  )
                else if (provider.systemInfo?.keepsPictures == false)
                  Expanded(
                    child:
                        provider.systemInfo?.storage == FrameStorage.missingCard
                        ? const _Note(
                            icon: Icons.sd_card_alert_outlined,
                            title: 'No SD card',
                            text:
                                'You can show a photo now. To keep photos and '
                                'albums on the frame, put a card in and restart '
                                'it.',
                          )
                        : const _Note(
                            icon: Icons.photo_outlined,
                            title: 'No storage',
                            text:
                                'This frame keeps no photos, but you can show '
                                'one now.',
                          ),
                  )
                else ...[
                  _albumChips(albums),
                  if (album != null) _albumLine(album),
                  Expanded(child: _grid(provider)),
                ],
              ],
            ),
          ),
          // The server's photos have their own
          floatingActionButton: onServer || _offline || _isSelecting
              ? null
              : FloatingActionButton.extended(
                  onPressed: _add,
                  icon: const Icon(Icons.add),
                  label: const Text('Add photo'),
                ),
          bottomNavigationBar: widget.bottomBar,
        ),
      ),
    );
  }

  // Leaving clears the frame while its screen still slides away
  String _name = '';

  AppBar _frameBar(DeviceProvider provider) {
    _name =
        provider.systemInfo?.deviceName ??
        (_offline ? provider.device?.name : null) ??
        _name;
    final battery = provider.batteryInfo;
    return AppBar(
      title: Text(_name.isEmpty ? 'Frame' : _name),
      leading: BackButton(onPressed: () => leaveFrame(context)),
      actions: [
        if (battery != null && battery.batteryConnected)
          Padding(
            padding: const EdgeInsets.only(right: 16),
            child: Tooltip(
              message:
                  '${battery.level}%${battery.charging ? ' (charging)' : ''}',
              child: Icon(
                battery.charging
                    ? Icons.battery_charging_full
                    : battery.level > 75
                    ? Icons.battery_full
                    : battery.level > 50
                    ? Icons.battery_5_bar
                    : battery.level > 25
                    ? Icons.battery_3_bar
                    : Icons.battery_1_bar,
                color: battery.level <= 20
                    ? Theme.of(context).colorScheme.error
                    : Theme.of(context).colorScheme.onSurfaceVariant,
              ),
            ),
          ),
      ],
    );
  }

  AppBar _selectionBar(List<Album> albums) => AppBar(
    title: Text('${_selectedImages.length} selected'),
    leading: IconButton(
      icon: const Icon(Icons.close),
      tooltip: 'Stop selecting',
      onPressed: () => setState(_selectedImages.clear),
    ),
    actions: [
      IconButton(
        icon: const Icon(Icons.select_all),
        onPressed: () => setState(() {
          // The selection may hold some of another album
          if (_images.every((i) => _selectedImages.contains(i.filepath))) {
            _selectedImages.removeAll(_images.map((i) => i.filepath));
          } else {
            _selectedImages.addAll(_images.map((i) => i.filepath));
          }
        }),
        tooltip: 'Select all',
      ),
      if (albums.length > 1)
        IconButton(
          icon: const Icon(Icons.drive_file_move_outline),
          onPressed: () => _moveImages(_selectedImages),
          tooltip: 'Move selected',
        ),
      IconButton(
        icon: const Icon(Icons.delete_outline),
        onPressed: () => _deleteImages(_selectedImages),
        tooltip: 'Delete selected',
      ),
    ],
  );

  Widget _placeSwitch(bool onServer) => Padding(
    padding: const EdgeInsets.fromLTRB(16, 4, 16, 4),
    child: SizedBox(
      width: double.infinity,
      child: SegmentedButton<bool>(
        showSelectedIcon: false,
        segments: const [
          ButtonSegment(value: false, label: Text('On frame')),
          ButtonSegment(value: true, label: Text('Server')),
        ],
        selected: {onServer},
        onSelectionChanged: (choice) => setState(() {
          _onServer = choice.single;
          // Not by a touch with a screen reader or a keyboard
          _touched = true;
          _selectedImages.clear();
        }),
      ),
    ),
  );

  Widget _albumChips(List<Album> albums) => SizedBox(
    height: 52,
    child: ListView(
      scrollDirection: Axis.horizontal,
      padding: const EdgeInsets.symmetric(horizontal: 16),
      children: [
        for (final album in albums)
          Padding(
            padding: const EdgeInsets.only(right: 8),
            child: ChoiceChip(
              avatar: album.enabled
                  ? null
                  : const Icon(Icons.pause, semanticLabel: 'Not in rotation'),
              label: Text(album.name),
              selected: album.name == _selectedAlbum,
              onSelected: (_) => _selectAlbum(album.name, tapped: true),
            ),
          ),
        ActionChip(
          avatar: const Icon(Icons.add),
          label: const Text('New album'),
          onPressed: _createAlbum,
        ),
      ],
    ),
  );

  /// The open album: how much is in it, whether the frame picks from it.
  Widget _albumLine(Album album) {
    final theme = Theme.of(context);
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 0, 4, 0),
      child: Row(
        children: [
          Expanded(
            child: Text(
              _loadingImages ? '' : _photos(_images.length),
              style: theme.textTheme.bodyMedium?.copyWith(
                color: theme.colorScheme.onSurfaceVariant,
              ),
            ),
          ),
          MergeSemantics(
            child: Row(
              children: [
                Text('In rotation', style: theme.textTheme.bodyMedium),
                Transform.scale(
                  scale: 0.8,
                  child: Switch(
                    value: album.enabled,
                    onChanged: (v) => _toggleAlbumEnabled(album, v),
                  ),
                ),
              ],
            ),
          ),
          if (album.name == 'Default')
            const SizedBox(width: 12)
          else
            IconButton(
              icon: const Icon(Icons.delete_outline),
              tooltip: 'Delete this album',
              onPressed: () => _deleteAlbum(album.name),
            ),
        ],
      ),
    );
  }

  Widget _grid(DeviceProvider provider) {
    final scheme = Theme.of(context).colorScheme;
    if (_loadingImages) {
      return const Center(child: CircularProgressIndicator());
    }
    return RefreshIndicator(
      onRefresh: () async {
        if (_selectedAlbum case final album?) {
          await _selectAlbum(album, refresh: true);
        }
      },
      child: CustomScrollView(
        physics: const AlwaysScrollableScrollPhysics(),
        slivers: [
          if (_images.isEmpty)
            SliverFillRemaining(
              hasScrollBody: false,
              child: Center(
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(32, 0, 32, 88),
                  child: Text(
                    'No photos in this album yet',
                    style: TextStyle(color: scheme.onSurfaceVariant),
                  ),
                ),
              ),
            ),
          SliverPadding(
            // Room for the button
            padding: const EdgeInsets.fromLTRB(16, 4, 16, 88),
            sliver: SliverGrid.builder(
              gridDelegate: const SliverGridDelegateWithMaxCrossAxisExtent(
                maxCrossAxisExtent: 150,
                crossAxisSpacing: 6,
                mainAxisSpacing: 6,
              ),
              itemCount: _images.length,
              itemBuilder: (context, index) => _tile(_images[index]),
            ),
          ),
        ],
      ),
    );
  }

  static String _photos(int count) => count == 1 ? '1 photo' : '$count photos';

  void _toggleSelected(PhotoInfo image) => setState(() {
    if (!_selectedImages.remove(image.filepath)) {
      _selectedImages.add(image.filepath);
    }
  });

  Widget _tile(PhotoInfo image) {
    final scheme = Theme.of(context).colorScheme;
    final blank = ColoredBox(color: scheme.surfaceContainerHighest);
    // Leaving disconnects first, and the grid can still rebuild on its way
    // off screen
    final thumbnail = _thumbnail(image);
    if (thumbnail == null) return blank;
    final selected = _selectedImages.contains(image.filepath);
    return GestureDetector(
      key: ValueKey(image.filepath),
      onTap: () => _isSelecting ? _toggleSelected(image) : _onImageTap(image),
      onLongPress: () {
        if (_isSelecting) return;
        HapticFeedback.selectionClick();
        _toggleSelected(image);
      },
      child: SelectablePhoto(
        selecting: _isSelecting,
        selected: selected,
        child: Hero(
          tag: image.filepath,
          child: ClipRRect(
            borderRadius: BorderRadius.circular(6),
            child: CachedNetworkImage(
              imageUrl: thumbnail.url,
              httpHeaders: thumbnail.headers,
              cacheKey: thumbnail.cacheKey,
              fit: BoxFit.cover,
              placeholder: (_, _) => blank,
              errorWidget: (_, _, _) => ColoredBox(
                color: scheme.surfaceContainerHighest,
                child: Icon(Icons.broken_image, color: scheme.outline),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

enum _PhotoAction { show, move, delete }

/// Why the frame would not move an image, for the owner. Firmware older
/// than the move route answers 404 (or, in hotspot mode, a redirect).
String describeMoveFailure(Object error) {
  if (error is! ApiException) return '$error';
  const own404s = {'Image not found', 'Album not found', 'Storage not found'};
  final status = error.statusCode;
  if ((status == 404 && !own404s.contains(error.body)) ||
      (status >= 300 && status < 400) ||
      status == 405) {
    return "update the frame's firmware to move images";
  }
  return error.message;
}

/// In place of the frame's own photos, when there are none to see.
class _Note extends StatelessWidget {
  const _Note({required this.icon, required this.title, required this.text});

  final IconData icon;
  final String title;
  final String text;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context), quiet = theme.colorScheme.onSurfaceVariant;
    return Center(
      child: SingleChildScrollView(
        padding: const EdgeInsets.all(32),
        child: Column(
          spacing: 12,
          children: [
            Icon(icon, size: 32, color: quiet),
            Text(title, style: theme.textTheme.titleMedium),
            Text(
              text,
              textAlign: TextAlign.center,
              style: theme.textTheme.bodyMedium?.copyWith(color: quiet),
            ),
          ],
        ),
      ),
    );
  }
}
