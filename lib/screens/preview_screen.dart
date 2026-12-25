import 'dart:async';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../providers/device_provider.dart';
import 'package:image/image.dart' as img;

import '../services/epaper/image_processor.dart' as epaper;
import '../services/epaper/panel.dart';
import '../services/epaper/presets.dart';
import '../services/epaper/processing_settings.dart';
import '../services/epaper/decode.dart';
import '../widgets/processing_controls.dart';
import '../services/epaper/palettes.dart';

/// Full image processing preview screen with adjustable parameters.
class PreviewScreen extends StatefulWidget {
  final Uint8List imageBytes;
  final String filename;
  final String? album;
  final Map<String, dynamic>? initialSettings;

  const PreviewScreen({
    super.key,
    required this.imageBytes,
    required this.filename,
    this.album,
    this.initialSettings,
  });

  @override
  State<PreviewScreen> createState() => _PreviewScreenState();
}

class _PreviewScreenState extends State<PreviewScreen> {
  // Scale mode
  epaper.ScaleMode _scaleMode = epaper.ScaleMode.cover;
  String _backgroundColor = 'white';
  // Whether the firmware supplied a layout default, and whether the user has
  // touched the layout controls this session (their choice must never be
  // silently replaced)
  bool _deviceLayoutApplied = false;
  bool _layoutTouched = false;

  // Watches the device provider when the editor opened before its settings
  // refresh finished, so a late-arriving layout default still applies
  DeviceProvider? _settingsProvider;
  VoidCallback? _settingsListener;

  void _watchForDeviceSettings() {
    final provider = context.read<DeviceProvider>();
    _settingsProvider = provider;
    _settingsListener = () {
      final settings = _settingsProvider?.processingSettings;
      if (settings == null) return;
      _detachSettingsListener();
      if (!mounted || _layoutTouched || _deviceLayoutApplied) return;
      setState(() {
        final mode = settings['scaleMode'] as String?;
        if (mode != null) {
          _scaleMode = mode == 'fit'
              ? epaper.ScaleMode.fit
              : epaper.ScaleMode.cover;
          _deviceLayoutApplied = true;
        }
        final bg = settings['backgroundColor'] as String?;
        if (bg != null && bg.isNotEmpty) {
          _backgroundColor = nearestBackground(bg);
        }
      });
      if (_deviceLayoutApplied) {
        _onLayoutChanged();
      }
    };
    provider.addListener(_settingsListener!);
  }

  void _detachSettingsListener() {
    final listener = _settingsListener;
    if (listener != null) {
      _settingsProvider?.removeListener(listener);
    }
    _settingsListener = null;
    _settingsProvider = null;
  }

  /// Compact color swatch for the background selector segments
  Widget _bgSwatch(String name, Color color) => Semantics(
    label: name,
    child: Tooltip(
      message: name,
      child: Container(
        width: 18,
        height: 18,
        decoration: BoxDecoration(
          color: color,
          shape: BoxShape.circle,
          border: Border.all(color: Colors.black26),
        ),
      ),
    ),
  );

  /// Preview color for the letterbox background: the PERCEIVED palette
  /// color, so the live preview matches the processed preview (which
  /// renders perceived colors) instead of jumping between ideal primaries
  /// and panel colors
  Color get _bgPreviewColor {
    final perceived = _palette.perceived;
    final c = _backgroundColor == 'black' ? perceived.black : perceived.white;
    return Color.fromARGB(255, c.r, c.g, c.b);
  }

  double _zoom = 1.0;
  double _panX = 0;
  double _panY = 0;

  ProcessingParams _params = balanced;

  // Source image (decoded once natively via dart:ui)
  int _srcWidth = 0;
  int _srcHeight = 0;
  Uint8List? _orientedSourceBytes; // Original bytes for live preview
  img.Image? _decodedSource; // Natively decoded, cached for reuse

  // Cached prepared (resized to display dims) image — reused across param changes
  epaper.PreparedImage? _prepared;

  // State
  bool _initializing = true; // true until settings loaded and image decoded
  bool _processing = false;
  bool _uploading = false;
  int _processGeneration =
      0; // increments each processImage call to ignore stale results
  bool _isTouching = false; // true while finger is down in custom mode
  bool _isDragging =
      false; // true from first touch until dithered result arrives
  Uint8List? _previewBytes;
  Timer? _debounce;

  @override
  void initState() {
    super.initState();
    _loadDeviceSettings();
  }

  Future<void> _loadDeviceSettings() async {
    // Apply the device's configured layout before the editor becomes
    // interactive; the user's per-image override never writes back to the
    // device settings. Firmware that predates these settings reports
    // neither key (see the post-decode aspect fallback). When the editor
    // opened before the provider's settings refresh finished, watch for the
    // late arrival instead of mistaking the cache miss for legacy firmware.
    if (widget.initialSettings == null) {
      _watchForDeviceSettings();
    }
    final deviceMode = widget.initialSettings?['scaleMode'] as String?;
    if (deviceMode != null) {
      _scaleMode = deviceMode == 'fit'
          ? epaper.ScaleMode.fit
          : epaper.ScaleMode.cover;
      _deviceLayoutApplied = true;
    }
    final deviceBg = widget.initialSettings?['backgroundColor'] as String?;
    if (deviceBg != null && deviceBg.isNotEmpty) {
      _backgroundColor = nearestBackground(deviceBg);
    }

    // Apply pre-fetched settings if available
    if (widget.initialSettings != null) {
      _params = paramsFromJson(widget.initialSettings!);
    } else if (_isGrayscale) {
      // New grayscale frame with no saved settings: default to the grayscale
      // preset (tuned for monochrome) rather than the color default.
      _params = presets['grayscale']!;
    }

    // Use original bytes for live preview — Flutter handles EXIF natively
    _orientedSourceBytes = widget.imageBytes;

    // Show editor immediately, decode dimensions in background
    if (mounted) setState(() => _initializing = false);

    // Decode image natively via dart:ui at ~2x display resolution.
    // This uses the platform's native JPEG decoder (libjpeg-turbo/ImageIO)
    // which is orders of magnitude faster than the pure Dart image package.
    final (fw, fh) = _displayDims;
    final targetDim = math.max(fw, fh) * 2;

    final decoded = await decodePicture(widget.imageBytes, longSide: targetDim);
    if (decoded != null) {
      _srcWidth = decoded.width;
      _srcHeight = decoded.height;
      _decodedSource = decoded;
    }

    // The pre-fetched settings may have been null (background refresh not
    // done yet at open); by decode time the provider may hold them -- a
    // cache miss must not be mistaken for legacy firmware
    if (!_deviceLayoutApplied && !_layoutTouched && mounted) {
      final providerSettings = context
          .read<DeviceProvider>()
          .processingSettings;
      final lateMode = providerSettings?['scaleMode'] as String?;
      if (lateMode != null) {
        _scaleMode = lateMode == 'fit'
            ? epaper.ScaleMode.fit
            : epaper.ScaleMode.cover;
        _deviceLayoutApplied = true;
      }
      final lateBg = providerSettings?['backgroundColor'] as String?;
      if (lateBg != null && lateBg.isNotEmpty) {
        _backgroundColor = nearestBackground(lateBg);
      }
    }

    // Firmware that predates the scaleMode setting supplied no layout
    // default: keep the old aspect-based auto-select, but never replace a
    // choice the user already made in the editor
    if (!_deviceLayoutApplied &&
        !_layoutTouched &&
        _srcWidth > 0 &&
        _srcHeight > 0) {
      final imageIsLandscape = _srcWidth > _srcHeight;
      final displayIsLandscape = fw > fh;
      if (imageIsLandscape != displayIsLandscape) {
        _scaleMode = epaper.ScaleMode.fit;
      }
    }

    // The user may have entered Custom mode while dimensions were still
    // decoding; _initCustomZoomPan bailed out then, so give it its
    // fit-and-center starting state now
    if (_scaleMode == epaper.ScaleMode.custom && _zoom == 1.0) {
      _initCustomZoomPan();
    }

    if (mounted) setState(() {});

    // Prepare and start dithering
    _prepareAndProcess();
  }

  // The picture as decoded, turned clockwise by quarters and then mirrored
  int _turns = 0;
  bool _mirrored = false;

  /// Turns the picture clockwise, [quarters] being 1 or 3.
  void _turn(int quarters) {
    // Turned after it was mirrored is the other way round before it
    _turns = (_turns + (_mirrored ? 4 - quarters : quarters)) % 4;
    _decodedSource = img.copyRotate(_decodedSource!, angle: 90 * quarters);
    _srcWidth = _decodedSource!.width;
    _srcHeight = _decodedSource!.height;
    if (_scaleMode == epaper.ScaleMode.custom) _initCustomZoomPan();
    _reorient();
  }

  void _mirror() {
    _mirrored = !_mirrored;
    _decodedSource = img.flipHorizontal(_decodedSource!);
    _panX = _displayDims.$1 - (_panX + _srcWidth * _zoom);
    _reorient();
  }

  void _reorient() {
    setState(() {
      // Of the old one, until the new is made
      _previewBytes = null;
      _isDragging = _scaleMode == epaper.ScaleMode.custom;
    });
    _debounce?.cancel();
    _prepareAndProcess();
  }

  /// The photo as it is turned and mirrored
  Widget _source(BoxFit fit) => Transform.flip(
    flipX: _mirrored,
    child: RotatedBox(
      quarterTurns: _turns,
      child: Image.memory(_orientedSourceBytes ?? widget.imageBytes, fit: fit),
    ),
  );

  Panel get _panel => context.read<DeviceProvider>().panel;
  bool get _isGrayscale => _panel.grayscale;
  PalettePair get _palette => _panel.palette;

  /// The panel's size as it hangs
  (int, int) get _displayDims {
    final panel = _panel;
    return (panel.width, panel.height);
  }

  /// Initialize zoom/pan for custom mode: fit-inside-frame, centered.
  void _initCustomZoomPan() {
    if (_srcWidth == 0 || _srcHeight == 0) return;
    final (fw, fh) = _displayDims;
    final fitScale = math.min(fw / _srcWidth, fh / _srcHeight).toDouble();
    _zoom = fitScale;
    _panX = (fw - _srcWidth * fitScale) / 2;
    _panY = (fh - _srcHeight * fitScale) / 2;
  }

  double _lastScale = 1.0;

  /// Build the dithered preview with fixed container matching display aspect ratio.
  Widget _buildDitheredPreview() {
    final (fw, fh) = _displayDims;
    final containerWidth = MediaQuery.of(context).size.width - 32;
    final containerHeight = containerWidth * fh / fw;

    return SizedBox(
      width: containerWidth,
      height: containerHeight,
      child: Image.memory(
        _previewBytes!,
        fit: BoxFit.fill,
        filterQuality: FilterQuality.none,
      ),
    );
  }

  /// Build a live source preview for cover/fit modes while processing.
  /// Shows the original image fitted to the display aspect ratio.
  Widget _buildLiveSourcePreview() {
    final (fw, fh) = _displayDims;
    final containerWidth = MediaQuery.of(context).size.width - 32;
    final containerHeight = containerWidth * fh / fw;

    final bgColor = _bgPreviewColor;

    return SizedBox(
      width: containerWidth,
      height: containerHeight,
      child: ColoredBox(
        color: bgColor,
        child: _source(
          _scaleMode == epaper.ScaleMode.cover ? BoxFit.cover : BoxFit.contain,
        ),
      ),
    );
  }

  /// Build a live preview showing the original image at current zoom/pan.
  /// Used during custom mode dragging for instant visual feedback.
  ///
  /// The processor places the image at (panX, panY) with size
  /// (srcW * zoom, srcH * zoom) in a (displayW x displayH) frame.
  /// We map this to screen coordinates proportionally.
  Widget _buildLiveCustomPreview() {
    final (fw, fh) = _displayDims;
    // Container fills available width, height follows aspect ratio
    final containerWidth = MediaQuery.of(context).size.width - 32;
    final containerHeight = containerWidth * fh / fw;
    // display-to-screen ratio
    final s = containerWidth / fw;

    final bgColor = _bgPreviewColor;

    // Image size and position in screen coords
    final imgW = _srcWidth * _zoom * s;
    final imgH = _srcHeight * _zoom * s;
    final imgX = _panX * s;
    final imgY = _panY * s;

    return SizedBox(
      width: containerWidth,
      height: containerHeight,
      child: ClipRect(
        child: ColoredBox(
          color: bgColor,
          child: Stack(
            clipBehavior: Clip.none,
            children: [
              Positioned(
                left: imgX,
                top: imgY,
                width: imgW,
                height: imgH,
                child: _source(BoxFit.fill),
              ),
            ],
          ),
        ),
      ),
    );
  }

  void _onCustomScaleUpdate(ScaleUpdateDetails details) {
    final (fw, fh) = _displayDims;
    final screenWidth = MediaQuery.of(context).size.width - 32;
    // Screen-to-display ratio
    final ratio = fw / screenWidth;

    setState(() {
      _isDragging = true;

      // Pan: convert screen delta to display coords
      _panX += details.focalPointDelta.dx * ratio;
      _panY += details.focalPointDelta.dy * ratio;

      // Pinch zoom around focal point
      if (details.scale != 1.0) {
        final zoomFactor = details.scale / _lastScale;
        final fitScale = math.min(fw / _srcWidth, fh / _srcHeight).toDouble();
        final maxZoom =
            math.max(fw / _srcWidth, fh / _srcHeight).toDouble() * 5;
        final newZoom = (_zoom * zoomFactor).clamp(fitScale * 0.25, maxZoom);

        // Adjust pan to keep the focal point fixed
        // Focal point in display coords
        final focalX = details.localFocalPoint.dx * ratio;
        final focalY = details.localFocalPoint.dy * ratio;

        // The focal point maps to (focalX - panX) / (srcW * zoom) in image space
        // After zoom change, we want this ratio preserved:
        // (focalX - newPanX) / (srcW * newZoom) = (focalX - panX) / (srcW * zoom)
        // => newPanX = focalX - (focalX - panX) * newZoom / zoom
        _panX = focalX - (focalX - _panX) * newZoom / _zoom;
        _panY = focalY - (focalY - _panY) * newZoom / _zoom;
        _zoom = newZoom;
      }
      _lastScale = details.scale;
    });
    // No debounce — only process on finger lift (onScaleEnd)
  }

  @override
  void dispose() {
    _detachSettingsListener();
    _debounce?.cancel();
    super.dispose();
  }

  void _onParamsChanged(ProcessingParams params) {
    setState(() => _params = params);
    _debounce?.cancel();
    // A preset is a tap, a slider moves on
    _debounce = Timer(
      Duration(milliseconds: presetOf(params) == null ? 400 : 0),
      _processPreview,
    );
  }

  /// Trigger full re-prepare + process (for layout/scale/background changes).
  void _onLayoutChanged() {
    _debounce?.cancel();
    _debounce = Timer(const Duration(milliseconds: 400), _prepareAndProcess);
  }

  /// Prepare (resize/crop) then process preview.
  /// Called on initial load and layout changes (scale mode, zoom, pan, bg color).
  Future<void> _prepareAndProcess({bool force = false}) async {
    if (_isTouching && !force) return;
    if (_decodedSource == null) return;

    final generation = ++_processGeneration;
    setState(() => _processing = true);

    final (fw, fh) = _displayDims;

    try {
      // Resize/crop the cached decoded image (no JPEG decode, synchronous)
      final prepared = epaper.prepareFromImage(
        _decodedSource!,
        displayWidth: fw,
        displayHeight: fh,
        scaleMode: _scaleMode,
        backgroundColor: _backgroundColor,
        zoom: _zoom,
        panX: _panX,
        panY: _panY,
        palette: _palette,
      );

      if (!mounted || generation != _processGeneration) return;

      _prepared = prepared;

      // Process preview (preprocess + dither, synchronous)
      await _processPreviewWith(prepared, generation);
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _processing = false;
        if (!_isTouching) _isDragging = false;
      });
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text('Processing failed: $e')));
    }
  }

  /// Process preview only, reusing the cached prepared image.
  /// Called on processing parameter changes (exposure, saturation, etc.).
  Future<void> _processPreview() async {
    if (_prepared == null) {
      // No cached image yet, do full prepare + process
      return _prepareAndProcess();
    }

    final generation = ++_processGeneration;
    setState(() => _processing = true);

    try {
      await _processPreviewWith(_prepared!, generation);
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _processing = false;
        if (!_isTouching) _isDragging = false;
      });
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text('Processing failed: $e')));
    }
  }

  /// Run preview processing on a prepared image.
  Future<void> _processPreviewWith(
    epaper.PreparedImage prepared,
    int generation,
  ) async {
    final previewPng = epaper.processPreview(
      prepared,
      params: _params,
      backgroundColor: _backgroundColor,
      palette: _palette,
    );

    if (!mounted || generation != _processGeneration) return;

    setState(() {
      _previewBytes = previewPng;
      _processing = false;
      if (!_isTouching) _isDragging = false;
    });
  }

  void _showSendingDialog(String message) {
    showDialog(
      context: context,
      barrierDismissible: false,
      builder: (_) => PopScope(
        canPop: false,
        child: Center(
          child: Card(
            child: Padding(
              padding: const EdgeInsets.all(32),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  const CircularProgressIndicator(),
                  const SizedBox(height: 16),
                  Text(message),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  /// Process for device output on demand.
  Future<Uint8List?> _processForDevice() async {
    if (_prepared == null) return null;

    final provider = context.read<DeviceProvider>();
    final sysInfo = provider.systemInfo;
    final config = provider.config;

    return epaper.processForDeviceInBackground(
      _prepared!,
      params: _params,
      nativeWidth: sysInfo?.displayWidth ?? 800,
      nativeHeight: sysInfo?.displayHeight ?? 480,
      orientation: config?.displayOrientation,
      backgroundColor: _backgroundColor,
      palette: _palette,
    );
  }

  /// Made after the layout, so that it is cropped and zoomed as the picture on
  /// the frame is.
  Future<Uint8List> _thumbnail() => epaper.generateThumbnailJpegInBackground(
    _prepared!,
    maxDimension: 400,
    quality: 85,
  );

  /// Display on frame — stays in editor after completion.
  Future<void> _displayImage() async {
    if (_prepared == null) return;
    final provider = context.read<DeviceProvider>();
    final api = provider.apiClient;
    if (api == null) return;

    setState(() => _uploading = true);
    _showSendingDialog('Sending it to the frame…');

    try {
      final [epdgz, thumbnail] = await Future.wait([
        _processForDevice(),
        _thumbnail(),
      ]);
      if (epdgz == null || !mounted) return;

      // The panel's data can't be shown elsewhere: without a thumbnail the
      // frame has no picture to tell of
      await api.displayImage(
        epdgz,
        '${widget.filename}.epdgz',
        thumbnailBytes: thumbnail,
        thumbnailFilename: '${widget.filename}.jpg',
      );
      if (identical(provider.apiClient, api)) await provider.refreshPicture();
      if (!mounted) return;
      Navigator.pop(context); // dismiss spinner
      setState(() => _uploading = false);
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('The frame shows the new picture')),
      );
    } catch (e) {
      if (!mounted) return;
      Navigator.pop(context); // dismiss spinner
      setState(() => _uploading = false);
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text('The frame was not updated: $e')));
    }
  }

  /// Upload to album — closes editor after completion.
  Future<void> _uploadToAlbum() async {
    if (_prepared == null) return;
    final api = context.read<DeviceProvider>().apiClient;
    if (api == null) return;

    final album = widget.album ?? 'Default';

    setState(() => _uploading = true);
    _showSendingDialog('Saving it on the frame…');

    try {
      if (_prepared == null) return;
      final results = await Future.wait([_processForDevice(), _thumbnail()]);

      final epdgz = results[0];
      final thumbnailJpg = results[1]!;
      if (epdgz == null || !mounted) return;

      // Derive a short, unique basename from (filename + upload timestamp)
      // so two photos that share a name (e.g. "IMG_1234.jpg") don't collide
      // in the device album. 32-bit FNV-1a over the payload, padded with a
      // base-36 millisecond suffix for 12 chars total. Matches the webapp
      // and CLI algorithms so the scheme stays consistent across clients.
      final uploadTs = DateTime.now().millisecondsSinceEpoch;
      final payload = '${widget.filename}:$uploadTs';
      var fnv = 0x811c9dc5;
      for (var i = 0; i < payload.length; i++) {
        fnv ^= payload.codeUnitAt(i);
        fnv = (fnv * 0x01000193) & 0xffffffff;
      }
      final tsSuffix = uploadTs
          .toRadixString(36)
          .substring(math.max(0, uploadTs.toRadixString(36).length - 4));
      final baseName = fnv.toRadixString(16).padLeft(8, '0') + tsSuffix;

      await api.uploadImage(
        album,
        epdgz,
        '$baseName.epdgz',
        thumbnailBytes: thumbnailJpg,
        thumbnailFilename: '$baseName.jpg',
      );
      if (!mounted) return;
      Navigator.pop(context); // dismiss spinner
      Navigator.pop(context, true); // close editor
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(const SnackBar(content: Text('Saved on the frame')));
    } catch (e) {
      if (!mounted) return;
      Navigator.pop(context); // dismiss spinner
      setState(() => _uploading = false);
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text('Could not save the photo: $e')));
    }
  }

  @override
  Widget build(BuildContext context) {
    if (_initializing) {
      return Scaffold(
        appBar: AppBar(title: const Text('Edit photo')),
        body: const Center(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              CircularProgressIndicator(),
              SizedBox(height: 16),
              Text('Opening the photo…'),
            ],
          ),
        ),
      );
    }

    final ready = _prepared != null && !_uploading && !_processing;
    return Scaffold(
      appBar: AppBar(title: const Text('Edit photo')),
      bottomNavigationBar: SafeArea(
        minimum: const EdgeInsets.fromLTRB(16, 8, 16, 12),
        child: Row(
          children: [
            Expanded(
              child: OutlinedButton(
                onPressed: ready ? _displayImage : null,
                child: const Text('Show now'),
              ),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: FilledButton(
                onPressed: ready ? _uploadToAlbum : null,
                child: Text(
                  'Save to ${widget.album ?? 'Default'}',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
              ),
            ),
          ],
        ),
      ),
      body: ListView(
        physics: _isTouching ? const NeverScrollableScrollPhysics() : null,
        padding: const EdgeInsets.all(16),
        children: [
          ...[
            Stack(
              alignment: Alignment.topRight,
              children: [
                GestureDetector(
                  onScaleStart: _scaleMode == epaper.ScaleMode.custom
                      ? (_) {
                          _debounce?.cancel();
                          setState(() {
                            _isTouching = true;
                            _isDragging = true;
                            _lastScale = 1.0;
                          });
                        }
                      : null,
                  onScaleUpdate: _scaleMode == epaper.ScaleMode.custom
                      ? _onCustomScaleUpdate
                      : null,
                  onScaleEnd: _scaleMode == epaper.ScaleMode.custom
                      ? (_) {
                          _debounce?.cancel();
                          setState(() => _isTouching = false);
                          _prepareAndProcess(force: true);
                        }
                      : null,
                  child: ClipRRect(
                    borderRadius: BorderRadius.circular(4),
                    child: () {
                      // Custom mode drag: show live pan/zoom preview
                      if (_isDragging &&
                          _scaleMode == epaper.ScaleMode.custom &&
                          _srcWidth > 0) {
                        return _buildLiveCustomPreview();
                      }
                      // Show previous/current dithered result (spinner overlays during processing)
                      if (_previewBytes != null) {
                        return _buildDitheredPreview();
                      }
                      // No dithered result yet (initial load): show live source preview
                      if (_srcWidth > 0) {
                        if (_scaleMode == epaper.ScaleMode.custom) {
                          return _buildLiveCustomPreview();
                        }
                        return _buildLiveSourcePreview();
                      }
                      // Nothing decoded yet: show raw image at display aspect ratio
                      final (fw, fh) = _displayDims;
                      final cw = MediaQuery.of(context).size.width - 32;
                      return SizedBox(
                        width: cw,
                        height: cw * fh / fw,
                        child: Image.memory(
                          widget.imageBytes,
                          fit: BoxFit.cover,
                        ),
                      );
                    }(),
                  ),
                ),
                if (_processing && !_isTouching)
                  Padding(
                    padding: const EdgeInsets.all(8),
                    child: Container(
                      width: 32,
                      height: 32,
                      decoration: BoxDecoration(
                        color: Colors.black54,
                        borderRadius: BorderRadius.circular(16),
                      ),
                      padding: const EdgeInsets.all(6),
                      child: const CircularProgressIndicator(
                        strokeWidth: 2,
                        color: Colors.white,
                      ),
                    ),
                  ),
              ],
            ),
            const SizedBox(height: 16),
          ],

          // Scale mode
          Row(
            children: [
              Expanded(
                child: Text(
                  'Layout',
                  style: Theme.of(context).textTheme.titleSmall,
                ),
              ),
              for (final (icon, tooltip, change) in [
                (Icons.rotate_left, 'Turn left', () => _turn(3)),
                (Icons.rotate_right, 'Turn right', () => _turn(1)),
                (Icons.flip, 'Mirror', _mirror),
              ])
                IconButton(
                  icon: Icon(icon),
                  tooltip: tooltip,
                  onPressed: _decodedSource == null || _uploading
                      ? null
                      : change,
                ),
            ],
          ),
          SegmentedButton<epaper.ScaleMode>(
            segments: const [
              ButtonSegment(
                value: epaper.ScaleMode.cover,
                label: Text('Cover'),
                icon: Icon(Icons.crop),
              ),
              ButtonSegment(
                value: epaper.ScaleMode.fit,
                label: Text('Fit'),
                icon: Icon(Icons.fit_screen),
              ),
              ButtonSegment(
                value: epaper.ScaleMode.custom,
                label: Text('Custom'),
                icon: Icon(Icons.pan_tool),
              ),
            ],
            selected: {_scaleMode},
            onSelectionChanged: (v) {
              _debounce?.cancel();
              final mode = v.first;
              _layoutTouched = true;
              setState(() {
                _scaleMode = mode;
                if (mode == epaper.ScaleMode.custom) {
                  _initCustomZoomPan();
                  _isDragging = true; // show live preview immediately
                  _processGeneration++; // invalidate any in-flight processing
                }
              });
              // For cover/fit, prepare + dither immediately. For custom, wait for finger lift.
              if (mode != epaper.ScaleMode.custom) {
                _prepareAndProcess();
              }
            },
          ),
          // Custom mode: drag & pinch instructions
          if (_scaleMode == epaper.ScaleMode.custom)
            Padding(
              padding: const EdgeInsets.only(top: 8),
              child: Text(
                'Drag the picture to move it, pinch to zoom',
                style: Theme.of(context).textTheme.bodySmall?.copyWith(
                  color: Theme.of(context).colorScheme.onSurfaceVariant,
                ),
              ),
            ),
          // Background color (only for fit/custom)
          if (_scaleMode != epaper.ScaleMode.cover) ...[
            const SizedBox(height: 8),
            Text('Background', style: Theme.of(context).textTheme.bodyMedium),
            const SizedBox(height: 8),
            // Compact swatches on their own scrollable line: six labelled
            // segments overflow typical phone widths inside a Row
            SingleChildScrollView(
              scrollDirection: Axis.horizontal,
              child: SegmentedButton<String>(
                // Only white and black letterbox backgrounds are supported
                segments: [
                  ButtonSegment(
                    value: 'white',
                    label: _bgSwatch('White', Colors.white),
                  ),
                  ButtonSegment(
                    value: 'black',
                    label: _bgSwatch('Black', Colors.black),
                  ),
                ],
                selected: {_backgroundColor},
                onSelectionChanged: (v) {
                  _layoutTouched = true;
                  setState(() => _backgroundColor = v.first);
                  _onLayoutChanged();
                },
              ),
            ),
          ],
          const SizedBox(height: 16),

          ProcessingControls(
            params: _params,
            grayscale: _isGrayscale,
            onChanged: _onParamsChanged,
          ),

          const SizedBox(height: 32),
        ],
      ),
    );
  }
}
