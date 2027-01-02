import 'dart:async';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:image/image.dart' as img;
import 'package:image_picker/image_picker.dart';
import 'package:provider/provider.dart';

import '../../providers/device_provider.dart';
import '../../services/epaper/decode.dart';
import '../../services/epaper/face_crop.dart';
import '../../services/epaper/image_processor.dart';
import '../../services/epaper/panel.dart';
import '../../services/epaper/processing_settings.dart';
import '../../services/stored_settings.dart';
import '../../widgets/dialogs.dart';
import '../../widgets/page_scaffold.dart';
import '../../widgets/processing_controls.dart';

/// Says what became of a change to how the open frame makes its pictures.
void sayIfSaved(
  BuildContext context,
  DeviceProvider provider,
  Object? problem,
) => say(
  context,
  problem is KeptOnServerException
      ? '$problem'
      : problem != null
      ? 'Not saved: ${reasonOf(problem)}'
      : provider.stored?.state == StoredState.onServer
      ? 'Saved on your server, for the frame to get later'
      : 'Saved, for pictures from now on',
);

/// Changes how the open frame's pictures are made to suit its panel, and shows
/// what that does to a photo.
class ProcessingPage extends StatefulWidget {
  const ProcessingPage({super.key});

  @override
  State<ProcessingPage> createState() => _ProcessingPageState();
}

class _ProcessingPageState extends State<ProcessingPage> {
  late final DeviceProvider _provider = context.read<DeviceProvider>();

  /// The frame may still be telling about it
  Panel get _panel => _provider.panel;

  /// As the frame has them, null until it told
  ProcessingSettings? _saved;
  late ProcessingSettings _settings;
  String? _error;
  bool _saving = false;

  /// The photo tried on, and what the panel makes of it
  Uint8List? _photo;
  int _tried = 0;
  img.Image? _decoded;
  Uint8List? _preview;

  /// The sample is for its colors, so it is shown lying down on any frame. One
  /// of theirs is cropped as the frame hangs.
  bool _own = false;
  Panel get _previewed => _own ? _panel : _panel.landscape;

  /// The shape of [_preview], which a new photo can change
  double? _shape;
  bool _original = false;

  /// Where the photo was cropped for [_preview]
  CropAt _cropAt = centered;

  Timer? _soon;

  /// Whether a preview is being made, and the settings changed since
  bool _making = false;
  bool _again = false;

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void dispose() {
    _soon?.cancel();
    super.dispose();
  }

  Future<void> _load() async {
    if (_provider.processingSettings == null) {
      setState(() => _error = null);
      if (_provider.stored == null) await _provider.refreshSettings();
      if (!mounted) return;
    }
    final json = _provider.processingSettings;
    if (json == null) {
      return setState(
        () => _error = _provider.stored == null
            ? 'The frame did not say how it makes its pictures.'
            : 'Your server does not know yet how this frame makes its '
                  'pictures. Wake the frame to change it.',
      );
    }
    setState(() => _saved = _settings = ProcessingSettings.fromJson(json));
    if (_photo == null) await _useSample();
  }

  Future<void> _useSample() async {
    final data = await rootBundle.load('assets/sample.jpg');
    await _try(Uint8List.sublistView(data), own: false);
  }

  Future<void> _pick() async {
    final photo = await ImagePicker().pickImage(source: ImageSource.gallery);
    if (photo != null) await _try(await photo.readAsBytes());
  }

  Future<void> _try(Uint8List photo, {bool own = true}) async {
    final attempt = ++_tried;
    try {
      final decoded = await decodePicture(photo, longSide: 1200);
      if (!mounted || attempt != _tried || decoded == null) return;
      _decoded = decoded;
      _own = own;
      setState(() => _photo = photo);
      _show();
    } catch (e) {
      if (mounted) say(context, 'This photo can not be opened: $e');
    }
  }

  void _change(ProcessingSettings settings) {
    setState(() => _settings = settings);
    // A slider calls this for each step
    _soon?.cancel();
    _soon = Timer(const Duration(milliseconds: 150), _show);
  }

  /// Makes the preview, one at a time.
  Future<void> _show() async {
    final photo = _decoded;
    if (!mounted || photo == null || _saved == null) return;
    if (_making) {
      _again = true;
      return;
    }
    _making = true;
    do {
      _again = false;
      final settings = _settings, source = _decoded!, panel = _previewed;
      try {
        // Large panels take seconds, for detail a phone doesn't show
        final scale = math.min(1.0, 800 / math.max(panel.width, panel.height));
        final cropAt = await cropFor(
          settings.scaleMode,
          source,
          panel.width,
          panel.height,
        );
        final preview = await processPreviewInBackground(
          prepareFromImage(
            source,
            displayWidth: (panel.width * scale).round(),
            displayHeight: (panel.height * scale).round(),
            scaleMode: settings.scaleMode,
            backgroundColor: settings.background,
            cropAt: cropAt,
            palette: panel.palette,
          ),
          params: settings.params,
          backgroundColor: settings.background,
          palette: panel.palette,
        );
        if (!mounted) return;
        setState(() {
          _preview = preview;
          _cropAt = cropAt;
          _shape = panel.aspectRatio;
        });
      } catch (e) {
        if (!mounted) return;
        say(context, 'No preview: $e');
      }
    } while (_again);
    _making = false;
  }

  Future<void> _save() async {
    final settings = _settings;
    setState(() => _saving = true);
    final problem = await _provider.updateProcessing(settings.toJson());
    if (!mounted) return;
    setState(() {
      _saving = false;
      if (problem == null || problem is KeptOnServerException) {
        _saved = settings;
      }
    });
    sayIfSaved(context, _provider, problem);
  }

  Future<void> _leave() async {
    final leave = await confirm(
      context,
      title: 'Discard your changes?',
      text: 'What you changed here has not been saved.',
      yes: 'Discard',
    );
    if (leave && mounted) Navigator.pop(context);
  }

  @override
  Widget build(BuildContext context) {
    final saved = _saved;
    final changed = saved != null && !_settings.sameAs(saved);
    return PopScope(
      canPop: !changed && !_saving,
      onPopInvokedWithResult: (popped, _) {
        if (!popped && !_saving) _leave();
      },
      child: PageScaffold(
        appBar: AppBar(
          title: const Text('Image processing'),
          actions: [
            if (saved != null)
              TextButton(
                onPressed: _saving
                    ? null
                    : () => _change(
                        ProcessingSettings.usual(grayscale: _panel.grayscale),
                      ),
                child: const Text('Reset'),
              ),
          ],
        ),
        body: _error != null
            ? LoadProblem(_error!, onRetry: _load)
            : saved == null
            ? const Center(child: CircularProgressIndicator())
            : Column(
                children: [
                  _picture(),
                  Expanded(
                    child: AbsorbPointer(
                      absorbing: _saving,
                      child: ListView(
                        padding: const EdgeInsets.all(16),
                        children: [
                          ProcessingControls(
                            params: _settings.params,
                            grayscale: _panel.grayscale,
                            onChanged: (p) =>
                                _change(_settings.copyWith(params: p)),
                          ),
                          const SizedBox(height: 16),
                          ..._layout(),
                        ],
                      ),
                    ),
                  ),
                ],
              ),
        bottomNavigationBar: saved == null
            ? null
            : SafeArea(
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(16, 8, 16, 8),
                  child: FilledButton(
                    onPressed: changed && !_saving ? _save : null,
                    child: Text(_saving ? 'Saving…' : 'Save'),
                  ),
                ),
              ),
      ),
    );
  }

  /// Stays in sight while the settings scroll.
  Widget _picture() {
    final theme = Theme.of(context);
    final photo = _photo, preview = _preview;
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 16),
      child: Column(
        children: [
          ConstrainedBox(
            constraints: BoxConstraints(
              maxHeight: MediaQuery.sizeOf(context).height * 0.34,
            ),
            child: AspectRatio(
              aspectRatio: _shape ?? _previewed.aspectRatio,
              child: GestureDetector(
                onLongPressStart: (_) => setState(() => _original = true),
                onLongPressEnd: (_) => setState(() => _original = false),
                child: ClipRRect(
                  borderRadius: BorderRadius.circular(6),
                  child: ColoredBox(
                    color: _original && _settings.background == 'black'
                        ? Colors.black
                        : theme.colorScheme.surfaceContainerHighest,
                    child: _original && photo != null
                        ? Image.memory(
                            photo,
                            fit: _settings.scaleMode == ScaleMode.fit
                                ? BoxFit.contain
                                : BoxFit.cover,
                            alignment: _cropAt.alignment,
                          )
                        : preview == null
                        ? const Center(child: CircularProgressIndicator())
                        : Image.memory(
                            preview,
                            fit: BoxFit.fill,
                            gaplessPlayback: true,
                            semanticLabel: 'What the frame would show',
                          ),
                  ),
                ),
              ),
            ),
          ),
          Row(
            children: [
              Expanded(
                child: Text(
                  'Hold the picture to see the original',
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: theme.colorScheme.onSurfaceVariant,
                  ),
                ),
              ),
              TextButton(
                onPressed: _pick,
                child: const Text('Try another photo'),
              ),
            ],
          ),
        ],
      ),
    );
  }

  List<Widget> _layout() => [
    Text('Scale mode', style: Theme.of(context).textTheme.titleSmall),
    const SizedBox(height: 8),
    SegmentedButton<ScaleMode>(
      segments: const [
        ButtonSegment(value: ScaleMode.cover, label: Text('Cover')),
        ButtonSegment(value: ScaleMode.fit, label: Text('Fit')),
      ],
      selected: {_settings.scaleMode},
      onSelectionChanged: (v) =>
          _change(_settings.copyWith(scaleMode: v.first)),
    ),
    if (_settings.scaleMode == ScaleMode.fit) ...[
      const SizedBox(height: 16),
      Text('Background', style: Theme.of(context).textTheme.titleSmall),
      const SizedBox(height: 8),
      SegmentedButton<String>(
        segments: const [
          ButtonSegment(value: 'white', label: Text('White')),
          ButtonSegment(value: 'black', label: Text('Black')),
        ],
        selected: {_settings.background},
        onSelectionChanged: (v) =>
            _change(_settings.copyWith(background: v.first)),
      ),
    ],
  ];
}
