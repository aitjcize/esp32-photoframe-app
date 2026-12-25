import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import 'package:url_launcher/url_launcher.dart';

import '../models/device.dart';
import '../models/server.dart';
import '../providers/server_provider.dart';
import '../services/saved_devices.dart';
import '../widgets/settings_group.dart';
import '../services/server_client.dart';

final serverProjectUrl = Uri.parse(
  'https://github.com/aitjcize/esp32-photoframe-server#readme',
);

const _whatItDoes =
    'A PhotoFrame server runs at home, for example on Home Assistant or a NAS. '
    'It shows photos from Immich, Google Photos and other sources, and can '
    'wake your frames when your phone is not near them.';

Future<void> openServerProject(BuildContext context) async {
  final messenger = ScaffoldMessenger.of(context);
  var opened = false;
  try {
    opened = await launchUrl(
      serverProjectUrl,
      mode: LaunchMode.externalApplication,
    );
  } catch (e) {
    debugPrint('Could not open the browser: $e');
  }
  if (!opened) {
    messenger.showSnackBar(SnackBar(content: Text('See $serverProjectUrl')));
  }
}

/// Asked once, after setup. Pops true to connect to a server.
class ServerQuestionDialog extends StatelessWidget {
  const ServerQuestionDialog({super.key});

  @override
  Widget build(BuildContext context) => AlertDialog(
    title: const Text('Do you have a PhotoFrame server?'),
    scrollable: true,
    content: const Text(
      '$_whatItDoes\n\nIt is optional but recommended. You can connect to one '
      'later with the server button on the Devices screen.',
    ),
    actionsOverflowButtonSpacing: 4,
    actions: [
      TextButton(
        onPressed: () => Navigator.pop(context, false),
        child: const Text('Not now'),
      ),
      TextButton(
        onPressed: () => openServerProject(context),
        child: const Text('How to install one'),
      ),
      FilledButton(
        onPressed: () => Navigator.pop(context, true),
        child: const Text('Connect'),
      ),
    ],
  );
}

/// Signs in to a PhotoFrame server, then shows which of the app's frames it
/// knows.
class ServerScreen extends StatelessWidget {
  const ServerScreen({super.key});

  @override
  Widget build(BuildContext context) {
    final server = context.watch<ServerProvider>();
    return Scaffold(
      appBar: AppBar(title: const Text('PhotoFrame Server')),
      body: SafeArea(
        child: server.isConnected
            ? _ServerFrames(key: ValueKey(server.address))
            : const _SignIn(),
      ),
    );
  }
}

class _SignIn extends StatefulWidget {
  const _SignIn();

  @override
  State<_SignIn> createState() => _SignInState();
}

class _SignInState extends State<_SignIn> {
  final _address = TextEditingController();
  final _username = TextEditingController();
  final _password = TextEditingController();
  bool _busy = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    _prefill();
  }

  Future<void> _prefill() async {
    final server = context.read<ServerProvider>();
    await server.ready;
    if (!mounted) return;
    if (server.address case final address?) {
      _address.text = '$address';
      _username.text = server.username;
      return;
    }
    final found = await server.find();
    if (mounted && found != null && _address.text.isEmpty) {
      _address.text = found;
    }
  }

  @override
  void dispose() {
    _address.dispose();
    _username.dispose();
    _password.dispose();
    super.dispose();
  }

  Future<void> _connect() async {
    if (_busy) return;
    setState(() {
      _busy = true;
      _error = null;
    });
    String? error;
    try {
      await context.read<ServerProvider>().connect(
        _address.text,
        _username.text.trim(),
        _password.text,
      );
    } on ServerException catch (e) {
      error = e.message;
    } catch (e) {
      debugPrint('Saving the server login: $e');
      error = 'Could not save the login on this phone.';
    }
    if (!mounted) return;
    setState(() {
      _busy = false;
      _error = error;
    });
  }

  @override
  Widget build(BuildContext context) {
    final again = context.select<ServerProvider, bool>((s) => s.needsSignIn);
    return ListView(
      padding: const EdgeInsets.all(16),
      children: [
        Text(
          again
              ? 'Your login to the server has ended. Sign in again to keep '
                    'using it.'
              : '$_whatItDoes The app works without one too.',
        ),
        if (!again)
          Align(
            alignment: AlignmentDirectional.centerStart,
            child: TextButton.icon(
              icon: const Icon(Icons.open_in_new),
              onPressed: () => openServerProject(context),
              label: const Text('How to install one'),
            ),
          ),
        const SizedBox(height: 16),
        TextField(
          controller: _address,
          enabled: !_busy,
          keyboardType: TextInputType.url,
          autocorrect: false,
          textInputAction: TextInputAction.next,
          decoration: const InputDecoration(
            labelText: 'Server address',
            hintText: ServerProvider.usualAddress,
            border: OutlineInputBorder(),
          ),
        ),
        const SizedBox(height: 12),
        AutofillGroup(
          child: Column(
            children: [
              TextField(
                controller: _username,
                enabled: !_busy,
                autocorrect: false,
                autofillHints: const [AutofillHints.username],
                textInputAction: TextInputAction.next,
                decoration: const InputDecoration(
                  labelText: 'Username',
                  border: OutlineInputBorder(),
                ),
              ),
              const SizedBox(height: 12),
              TextField(
                controller: _password,
                enabled: !_busy,
                obscureText: true,
                autofillHints: const [AutofillHints.password],
                onSubmitted: (_) => _connect(),
                decoration: const InputDecoration(
                  labelText: 'Password',
                  border: OutlineInputBorder(),
                ),
              ),
            ],
          ),
        ),
        if (_error case final error?)
          Padding(
            padding: const EdgeInsets.only(top: 16),
            child: Text(
              error,
              style: TextStyle(color: Theme.of(context).colorScheme.error),
            ),
          ),
        const SizedBox(height: 24),
        FilledButton(
          onPressed: _busy ? null : _connect,
          child: Text(_busy ? 'Connecting…' : 'Sign in'),
        ),
        if (again)
          TextButton(
            onPressed: _busy
                ? null
                : () => context.read<ServerProvider>().disconnect(),
            child: const Text('Forget this server'),
          ),
      ],
    );
  }
}

class _ServerFrames extends StatefulWidget {
  const _ServerFrames({super.key});

  @override
  State<_ServerFrames> createState() => _ServerFramesState();
}

class _ServerFramesState extends State<_ServerFrames> {
  List<Device>? _devices;
  List<ServerFrame> _frames = const [];
  Device? _adding;
  String? _error;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    final server = context.read<ServerProvider>();
    try {
      final devices = await SavedDevices.load();
      final frames = await server.frames();
      if (!mounted) return;
      setState(() {
        // A frame in hotspot mode is on no network the server could reach
        _devices = devices.where((d) => !d.isHotspot).toList();
        _frames = frames;
        _error = null;
      });
    } on ServerException catch (e) {
      if (mounted) setState(() => _error = e.message);
    }
  }

  Future<void> _add(Device device) async {
    setState(() => _adding = device);
    final messenger = ScaffoldMessenger.of(context);
    String? problem;
    try {
      final added = await context.read<ServerProvider>().addFrame(
        device.host,
        password: device.password,
      );
      // The server lists a frame it couldn't reach too, without its details
      if (added.frameId.isEmpty) {
        problem =
            'The server added ${device.name} but could not reach it. Wake it, '
            "then use Sync from Device on the server's web page.";
      }
    } on ServerException catch (e) {
      problem = e.message;
    }
    if (mounted) await _load();
    if (mounted) setState(() => _adding = null);
    if (problem != null) {
      messenger.showSnackBar(SnackBar(content: Text(problem)));
    }
  }

  @override
  Widget build(BuildContext context) {
    final server = context.watch<ServerProvider>();
    return ListView(
      padding: const EdgeInsets.only(top: 8),
      children: [
        SettingsGroup(
          title: 'Account',
          children: [
            ListTile(
              title: Text('${server.address}'),
              subtitle: Text('Signed in as ${server.username}'),
              trailing: TextButton(
                onPressed: server.disconnect,
                child: const Text('Sign out'),
              ),
            ),
          ],
        ),
        SettingsGroup(
          title: 'Your frames',
          children: [
            if (_error case final error?)
              ListTile(
                title: Text(
                  error,
                  style: TextStyle(color: Theme.of(context).colorScheme.error),
                ),
                trailing: TextButton(
                  onPressed: _load,
                  child: const Text('Try again'),
                ),
              )
            else if (_devices == null)
              const Padding(
                padding: EdgeInsets.all(24),
                child: Center(child: CircularProgressIndicator()),
              )
            else if (_devices!.isEmpty)
              const ListTile(
                title: Text('No frames on your WiFi are saved in the app yet.'),
              ),
            for (final device in _devices ?? const <Device>[])
              _tile(
                device,
                matchServerFrame(
                  _frames,
                  frameId: device.id,
                  host: device.host,
                ),
              ),
          ],
        ),
      ],
    );
  }

  Widget _tile(Device device, ServerFrame? frame) => ListTile(
    title: Text(device.name),
    subtitle: Text(
      frame == null
          ? 'Not on this server'
          : frame.canWake
          ? 'On this server, which can wake it'
          : 'On this server',
    ),
    trailing: frame != null
        ? const Icon(Icons.check)
        : _adding == device
        ? const SizedBox.square(
            dimension: 24,
            child: CircularProgressIndicator(strokeWidth: 3),
          )
        : TextButton(
            onPressed: _adding == null ? () => _add(device) : null,
            child: const Text('Add'),
          ),
  );
}
