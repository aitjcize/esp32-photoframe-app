import 'dart:async';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:http/http.dart' as http;
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../models/device.dart';
import '../models/server.dart';
import '../providers/server_provider.dart';
import '../services/frame_panel.dart';
import '../services/picture_services.dart';
import '../services/saved_devices.dart';
import '../services/server_client.dart';
import '../widgets/keys_dialog.dart';
import '../widgets/page_scaffold.dart';
import '../widgets/picture_form.dart';

/// Makes pictures with AI, for any frame or the server's gallery. The server's
/// API keys are used if it has any, else those on this phone.
class CreateScreen extends StatefulWidget {
  const CreateScreen({
    super.key,
    required this.onShow,
    this.active = true,
    this.bottomBar,
  });

  /// Opens a frame with a picture to put on it.
  final void Function(Device frame, Uint8List picture) onShow;

  /// Whether it is on screen, rather than behind another tab
  final bool active;
  final Widget? bottomBar;

  @override
  State<CreateScreen> createState() => _CreateScreenState();
}

class _CreateScreenState extends State<CreateScreen> {
  final _client = http.Client();

  /// By service. Null until read
  Map<String, String>? _keys;

  /// The services the server has a key for
  Set<String> _served = const {};
  Uri? _address;

  /// Counts [_look]s: only the last says what there is
  int _round = 0;

  /// Whether a picture is being made or shown. It was paid for, and stays when
  /// what made it is gone.
  bool _held = false;
  bool _made = false;
  Set<String> _lastMakers = const {};
  Uint8List? _added;

  static const _frameKey = 'create_frame';
  static String _nameOf(Device? frame) =>
      frame == null ? '' : '${frame.onlineKey}:${frame.port}';
  List<Device> _frames = const [];

  /// The one the picture is for. Null: any
  Device? _frame;
  FramePanel? _framePanel;

  /// Known of some whose panel isn't
  bool? _framePortrait;

  /// Whether that is still being found out
  bool _learning = false;

  /// Count [_choose]s and [_learn]s: what began before the last is too late
  int _choice = 0, _lesson = 0;
  bool _adding = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final server = context.watch<ServerProvider?>();
    final address = server?.isConnected == true ? server!.address : null;
    if (_keys != null && address == _address) return;
    _address = address;
    _served = const {};
    _added = null;
    unawaited(_look());
  }

  @override
  void didUpdateWidget(CreateScreen oldWidget) {
    super.didUpdateWidget(oldWidget);
    // A key may have been added on the server meanwhile
    if (widget.active && !oldWidget.active) unawaited(_look());
  }

  @override
  void dispose() {
    _client.close();
    super.dispose();
  }

  Future<void> _look() async {
    final address = _address, round = ++_round;
    final server = context.read<ServerProvider?>();
    try {
      await _findFrames();
    } catch (e) {
      debugPrint('Reading the frames: $e');
    }
    if (!mounted || round != _round) return;
    var served = const <String>{};
    var keys = const <String, String>{};
    try {
      keys = await PictureKeys.load();
    } catch (e) {
      debugPrint('Reading the API keys: $e');
    }
    if (address != null) {
      try {
        served = await server!.use(at: address, (c) => c.pictureMakers());
      } on ServerException catch (e) {
        debugPrint('Which pictures the server makes: $e');
        // As before: nothing yet, if it is another server
        if (round == _round) served = _served;
      }
    }
    if (!mounted || round != _round) return;
    setState(() {
      _keys = keys;
      _served = served;
    });
  }

  Future<void> _findFrames() async {
    final choice = _choice;
    final frames = await SavedDevices.load();
    final prefs = await SharedPreferences.getInstance();
    if (!mounted) return;
    final chosen = prefs.getString(_frameKey);
    final frame = choice != _choice
        ? frames.where((f) => f == _frame).firstOrNull
        : chosen == null && frames.length == 1
        ? frames.single
        : frames.where((f) => _nameOf(f) == chosen).firstOrNull;
    setState(() {
      _frames = frames;
      if (frame != _frame) _framePanel = _framePortrait = null;
      _frame = frame;
    });
    unawaited(_learn());
  }

  Future<void> _choose(Device? frame) async {
    _choice++;
    setState(() {
      _frame = frame;
      _framePanel = _framePortrait = null;
    });
    unawaited(_learn());
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_frameKey, _nameOf(frame));
  }

  /// Finds out what the frame chosen has for a panel.
  Future<void> _learn() async {
    final frame = _frame, lesson = ++_lesson;
    setState(() => _learning = frame != null);
    if (frame == null) return;
    final prefs = await SharedPreferences.getInstance();
    if (!mounted || lesson != _lesson) return;
    final shape = SavedDevices.shape(prefs, frame);
    final panel =
        SavedDevices.panel(prefs, frame) ?? await _askServer(prefs, frame);
    if (!mounted || lesson != _lesson) return;
    setState(() {
      _learning = false;
      _framePanel = panel;
      _framePortrait = panel?.portrait ?? (shape == null ? null : shape < 1);
    });
  }

  /// Of a frame this phone hasn't opened yet.
  Future<FramePanel?> _askServer(SharedPreferences prefs, Device frame) async {
    final address = _address;
    if (address == null) return null;
    try {
      return await context.read<ServerProvider>().use(at: address, (c) async {
        final there = serverFrameOf(
          await c.frames(),
          frame,
          all: _frames,
          wakeId: SavedDevices.wakeTarget(prefs, frame)?.frameId,
        );
        if (there == null || there.width <= 0) return null;
        return FramePanel(
          width: there.width,
          height: there.height,
          portrait: there.portrait,
          displayType: there.displayType,
        );
      });
    } catch (e) {
      debugPrint('The panel of ${frame.name}: $e');
      return null;
    }
  }

  Future<Uint8List> _make(PictureRequest request) async {
    setState(() => _held = true);
    try {
      final picture = await _makeNow(request);
      _made = true;
      return picture;
    } catch (_) {
      if (mounted) setState(() => _held = _made);
      rethrow;
    }
  }

  Future<Uint8List> _makeNow(PictureRequest request) async {
    if (_served.isEmpty) {
      final key = _keys?[request.maker];
      if (key == null) throw const ServerException('add an API key first.');
      return makePicture(
        _client,
        request,
        key: key,
        longSide: switch (_framePanel) {
          final panel? => math.max(panel.width, panel.height),
          // Enough for the largest
          null => 1600,
        },
      );
    }
    try {
      return await context.read<ServerProvider>().use(
        at: _address,
        (c) => c.makePicture(
          maker: request.maker,
          model: request.model,
          prompt: request.prompt,
          portrait: request.portrait,
        ),
      );
    } on ServerException catch (e) {
      if (e.status != 404 && e.status != 405) rethrow;
      throw const ServerException(
        'your PhotoFrame server needs an update to create pictures.',
      );
    }
  }

  void _say(String text) {
    if (!mounted) return;
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(text)));
  }

  Future<void> _show(Uint8List picture) async {
    final frames = await SavedDevices.load();
    if (!mounted) return;
    if (frames.isEmpty) return _say('Set up a frame first, under Frames.');
    final chosen = frames.where((f) => f == _frame).firstOrNull;
    final frame = chosen != null || frames.length == 1
        ? chosen ?? frames.single
        : await showModalBottomSheet<Device>(
            context: context,
            isScrollControlled: true,
            useSafeArea: true,
            builder: (context) => SafeArea(
              child: ListView(
                shrinkWrap: true,
                children: [
                  ListTile(
                    title: Text(
                      'Show it on',
                      style: Theme.of(context).textTheme.titleLarge,
                    ),
                  ),
                  for (final frame in frames)
                    ListTile(
                      title: Text(frame.name),
                      onTap: () => Navigator.pop(context, frame),
                    ),
                ],
              ),
            ),
          );
    if (frame != null && mounted) widget.onShow(frame, picture);
  }

  Future<void> _add(Uint8List picture) async {
    final png = picture.length > 1 && picture[0] == 0x89 && picture[1] == 0x50;
    final name =
        'ai-generated-${DateTime.now().millisecondsSinceEpoch}'
        '.${png ? 'png' : 'jpg'}';
    final address = _address;
    setState(() => _adding = true);
    try {
      await context.read<ServerProvider>().use(
        at: address,
        (c) => c.uploadTo('AI', picture, name),
      );
      if (address == _address) _added = picture;
    } catch (e) {
      _say('Not added: $e');
    }
    if (mounted) setState(() => _adding = false);
  }

  Future<void> _editKeys() async {
    if (await editPictureKeys(context) && mounted) await _look();
  }

  Widget _actions(Uint8List picture) => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    spacing: 8,
    children: [
      FilledButton(
        onPressed: () => _show(picture),
        child: Text('Show on ${_frame?.name ?? 'a frame'}'),
      ),
      if (_address != null)
        OutlinedButton(
          onPressed: _adding || identical(_added, picture)
              ? null
              : () => _add(picture),
          child: Text(
            _adding
                ? 'Adding…'
                : identical(_added, picture)
                ? 'Added to your server'
                : 'Add to your server',
          ),
        ),
    ],
  );

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context), keys = _keys;
    final makers = _served.isNotEmpty ? _served : {...?keys?.keys};
    if (makers.isNotEmpty) _lastMakers = makers;
    return PageScaffold(
      appBar: AppBar(
        toolbarHeight: 72,
        title: const Text('Create'),
        titleTextStyle: theme.textTheme.headlineMedium,
        actions: [
          if (_served.isEmpty && (makers.isNotEmpty || _held))
            IconButton(
              icon: const Icon(Icons.key_outlined),
              tooltip: 'API keys',
              onPressed: _editKeys,
            ),
          const SizedBox(width: 4),
        ],
      ),
      body: keys == null && !_held
          ? const Center(child: CircularProgressIndicator())
          : makers.isEmpty && !_held
          ? _noKeys(theme)
          : PictureForm(
              makers: makers.isEmpty ? _lastMakers : makers,
              make: _make,
              actions: _actions,
              portrait: _framePortrait,
              waiting: _learning && _framePanel == null,
              grayscale: _framePanel?.grayscale ?? false,
              frameField: _frames.isEmpty ? null : _frameField(),
              note: _served.isEmpty
                  ? ''
                  : 'Made with the API key on your PhotoFrame server.',
            ),
      bottomNavigationBar: widget.bottomBar,
    );
  }

  Widget _frameField() => DropdownButtonFormField<Device?>(
    key: ValueKey(_frame),
    initialValue: _frame,
    isExpanded: true,
    decoration: const InputDecoration(
      labelText: 'For',
      border: OutlineInputBorder(),
    ),
    items: [
      for (final frame in _frames)
        DropdownMenuItem(
          value: frame,
          child: Text(frame.name, overflow: TextOverflow.ellipsis),
        ),
      const DropdownMenuItem(child: Text('Any frame')),
    ],
    onChanged: _choose,
  );

  Widget _noKeys(ThemeData theme) => Center(
    child: SingleChildScrollView(
      padding: const EdgeInsets.all(32),
      child: Column(
        children: [
          Text(
            'Describe a picture for your frame',
            textAlign: TextAlign.center,
            style: theme.textTheme.titleLarge,
          ),
          const SizedBox(height: 8),
          Text(
            'OpenAI or Google Gemini makes it, with an API key of yours. '
            '${_address == null ? '' : "Add one here or in your PhotoFrame server's settings. "}'
            'They may charge you for each picture.',
            textAlign: TextAlign.center,
            style: theme.textTheme.bodyMedium?.copyWith(
              color: theme.colorScheme.onSurfaceVariant,
            ),
          ),
          const SizedBox(height: 20),
          FilledButton(
            onPressed: _editKeys,
            child: const Text('Add an API key'),
          ),
        ],
      ),
    ),
  );
}
