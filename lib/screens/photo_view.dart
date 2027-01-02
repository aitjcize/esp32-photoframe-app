import 'dart:async';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../providers/device_provider.dart';
import '../services/epaper/image_processor.dart' show ScaleMode;
import '../services/epaper/processing_settings.dart';
import '../widgets/frame_picture.dart';
import '../widgets/page_scaffold.dart';

/// One photo, framed, with what can be done with it. Pops with the action
/// chosen. The photo grows out of the thumbnail with the same [heroTag].
class PhotoView<T> extends StatefulWidget {
  const PhotoView({
    super.key,
    required this.heroTag,
    required this.image,
    this.large,
    this.caption = '',
    this.onFrame = true,
    this.keepFaces = false,
    this.enlarge = true,
    this.show,
    this.actions = const [],
    this.page,
    this.onPage,
  });

  final Object heroTag;
  final ImageProvider image;

  /// The same photo in more detail, shown in place of [image] once it is there
  final FutureOr<ImageProvider?> large;
  final String caption;

  /// Whether it is laid out as the open frame would show it, or whole
  final bool onFrame;

  /// Whether it is still to be cropped to the frame, with the faces in view.
  /// A frame doesn't look for them in the pictures it has.
  final bool keepFaces;

  /// Whether it may fill the screen, or is shown no larger than it is
  final bool enlarge;

  /// What the button that puts it on the frame pops with. Null: no button.
  final T? show;
  final List<({IconData icon, String label, T action})> actions;

  /// The page with the photo on it, framed in place of the photo alone
  final Widget? page;

  /// The page of the frame that the photo would be shown on, once drawn with it:
  /// takes the place of the photo alone
  final Stream<({String page, Uint8List jpeg})>? onPage;

  @override
  State<PhotoView<T>> createState() => _PhotoViewState<T>();
}

class _PhotoViewState<T> extends State<PhotoView<T>> {
  late ImageProvider _image = widget.image;
  bool _asked = false;

  /// How large [_image] is, once known
  Size? _size;
  ImageStream? _measured;

  /// Of [PhotoView.onPage]
  ({String name, ImageProvider image})? _page;
  StreamSubscription<void>? _pages;
  late bool _drawing = widget.onPage != null;
  late final _measuring = ImageStreamListener((info, atOnce) {
    final size = Size(info.image.width / 1, info.image.height / 1);
    info.dispose();
    if (size == _size) return;
    _size = size;
    if (!atOnce) setState(() {});
  }, onError: (_, _) {});

  @override
  void initState() {
    super.initState();
    _pages = widget.onPage?.listen(
      (drawn) => setState(
        () => _page = (name: drawn.page, image: MemoryImage(drawn.jpeg)),
      ),
      onError: (Object e) => debugPrint('Photo on the page: $e'),
      onDone: () => setState(() => _drawing = false),
    );
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_asked) return;
    _asked = true;
    _measure();
    if (widget.large != null) unawaited(_sharpen());
  }

  void _measure() {
    if (widget.enlarge) return;
    _measured?.removeListener(_measuring);
    final image = _measured = _image.resolve(
      createLocalImageConfiguration(context),
    );
    image.addListener(_measuring);
  }

  @override
  void dispose() {
    _measured?.removeListener(_measuring);
    unawaited(_pages?.cancel());
    super.dispose();
  }

  Future<void> _sharpen() async {
    final large = await widget.large;
    if (large == null || !mounted) return;
    var failed = false;
    await precacheImage(large, context, onError: (_, _) => failed = true);
    if (!mounted || failed) return;
    setState(() {
      _image = large;
      _measure();
    });
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final frame = widget.onFrame ? context.watch<DeviceProvider>() : null;
    final processing = switch (frame?.processingSettings) {
      final json? => ProcessingSettings.fromJson(json),
      null => null,
    };
    FramePicture picture({required bool keepFaces}) => FramePicture(
      image: _page?.image ?? _image,
      shape: frame?.shape,
      around: _page != null || processing?.scaleMode != ScaleMode.fit
          ? null
          : processing!.background == 'black'
          ? Colors.black
          : Colors.white,
      keepFaces: keepFaces && _page == null,
      semanticLabel: widget.caption,
    );
    return PageScaffold(
      appBar: AppBar(
        leading: const CloseButton(),
        actions: [
          for (final (:icon, :label, :action) in widget.actions)
            IconButton(
              icon: Icon(icon),
              tooltip: label,
              onPressed: () => Navigator.pop(context, action),
            ),
        ],
      ),
      body: SafeArea(
        child: Column(
          children: [
            Expanded(
              child: Padding(
                padding: const EdgeInsets.fromLTRB(24, 8, 24, 24),
                child: Center(
                  child: ConstrainedBox(
                    constraints: switch (_size) {
                      final size? => BoxConstraints(
                        maxWidth: size.width + FramePicture.widestBorder,
                        maxHeight: size.height + FramePicture.widestBorder,
                      ),
                      null => const BoxConstraints.expand(),
                    },
                    child: switch (widget.page) {
                      final page? => FramePicture(child: page),
                      null => Hero(
                        tag: widget.heroTag,
                        // Looks for faces once it is there, not also on the way
                        flightShuttleBuilder: (_, _, way, _, to) =>
                            way == HeroFlightDirection.push
                            ? picture(keepFaces: false)
                            : (to.widget as Hero).child,
                        child: picture(keepFaces: widget.keepFaces),
                      ),
                    },
                  ),
                ),
              ),
            ),
            if (widget.onPage != null)
              Padding(
                padding: const EdgeInsets.fromLTRB(24, 0, 24, 8),
                child: Text(
                  switch (_page) {
                    final page? => 'On its page “${page.name}”',
                    _ when _drawing => 'Drawing the frame’s page…',
                    _ => '',
                  },
                  textAlign: TextAlign.center,
                  style: theme.textTheme.bodySmall,
                ),
              ),
            if (widget.caption.isNotEmpty)
              Padding(
                padding: const EdgeInsets.fromLTRB(24, 0, 24, 16),
                child: Text(
                  widget.caption,
                  maxLines: 3,
                  overflow: TextOverflow.ellipsis,
                  textAlign: TextAlign.center,
                  style: theme.textTheme.bodyMedium?.copyWith(
                    color: theme.colorScheme.onSurfaceVariant,
                  ),
                ),
              ),
            if (widget.show case final show?)
              Padding(
                padding: const EdgeInsets.fromLTRB(24, 0, 24, 16),
                child: SizedBox(
                  width: double.infinity,
                  child: FilledButton(
                    onPressed: () => Navigator.pop(context, show),
                    child: const Text('Show on frame'),
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }
}
