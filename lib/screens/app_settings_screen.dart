import 'package:flutter/material.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:provider/provider.dart';

import '../providers/server_provider.dart';
import '../services/frame_details.dart';
import '../services/server_client.dart';
import '../widgets/keys_dialog.dart';
import '../widgets/open_in_browser.dart';
import '../widgets/page_scaffold.dart';
import '../widgets/settings_group.dart';
import 'accounts_screen.dart';
import 'server_account_screen.dart';
import 'server_screen.dart';
import 'server_settings_screen.dart';
import 'server_tokens_screen.dart';

/// Where the project is, for all of its parts
final projectUrl = Uri.parse('https://github.com/aitjcize/esp32-photoframe');

/// What isn't of a single frame: the server, and the app itself.
class AppSettingsScreen extends StatefulWidget {
  const AppSettingsScreen({super.key, required this.bottomBar});

  final Widget bottomBar;

  @override
  State<AppSettingsScreen> createState() => _AppSettingsScreenState();
}

class _AppSettingsScreenState extends State<AppSettingsScreen> {
  String _version = '';

  /// The version of the server at [_address]
  String _serverVersion = '';
  Uri? _address;

  @override
  void initState() {
    super.initState();
    _readVersion();
    _readDetails();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final server = context.watch<ServerProvider?>();
    final address = server?.isConnected == true ? server!.address : null;
    if (address == _address) return;
    _address = address;
    _serverVersion = '';
    if (address != null) _askServer(server!, address);
  }

  Future<void> _askServer(ServerProvider server, Uri address) async {
    try {
      final version = await server.use(at: address, (c) => c.version());
      if (mounted && address == _address) {
        setState(() => _serverVersion = version);
      }
    } on ServerException catch (e) {
      debugPrint('Server version: $e');
    }
  }

  Future<void> _readVersion() async {
    try {
      final info = await PackageInfo.fromPlatform();
      if (!mounted) return;
      setState(() => _version = '${info.version} (${info.buildNumber})');
    } catch (e) {
      debugPrint('App version: $e');
    }
  }

  /// Null until read
  Set<FrameDetail>? _details;

  Future<void> _readDetails() async {
    final details = await FrameDetail.shown();
    if (mounted) setState(() => _details = details);
  }

  Widget _detail(FrameDetail detail, String title) => SwitchListTile(
    title: Text(title),
    value: _details!.contains(detail),
    onChanged: (shown) async {
      setState(() => shown ? _details!.add(detail) : _details!.remove(detail));
      await detail.show(shown);
    },
  );

  void _open(Widget page) =>
      Navigator.push(context, MaterialPageRoute<void>(builder: (_) => page));

  Widget _page(String title, String text, Widget page) => ListTile(
    title: Text(title),
    subtitle: Text(text),
    trailing: const Icon(Icons.chevron_right),
    onTap: () => _open(page),
  );

  @override
  Widget build(BuildContext context) {
    final server = context.watch<ServerProvider?>();
    final address = server?.address;
    return PageScaffold(
      appBar: AppBar(
        toolbarHeight: 72,
        title: const Text('Settings'),
        titleTextStyle: Theme.of(context).textTheme.headlineMedium,
      ),
      body: ListView(
        padding: const EdgeInsets.only(top: 4),
        children: [
          if (server != null)
            SettingsGroup(
              title: 'PhotoFrame server',
              children: [
                ListTile(
                  title: Text(
                    address == null ? 'Connect your server' : address.host,
                  ),
                  subtitle: Text(
                    address == null
                        ? 'Shows photos from Immich, Google Photos and more on '
                              'all your frames'
                        : server.isConnected
                        ? 'Connected'
                        : 'Sign in again',
                  ),
                  trailing: const Icon(Icons.chevron_right),
                  onTap: () => _open(const ServerScreen()),
                ),
                if (server.isConnected) ...[
                  _page(
                    'Accounts',
                    'Where it gets photos and calendars',
                    const AccountsScreen(),
                  ),
                  _page(
                    'AI generation',
                    'Its API keys',
                    const ServerSettingsScreen.ai(),
                  ),
                  _page(
                    'Home Assistant',
                    'Shows it on pages, and wakes sleeping frames',
                    const ServerSettingsScreen.homeAssistant(),
                  ),
                  _page(
                    'Telegram',
                    'Send photos to your frames in a chat',
                    const ServerSettingsScreen.telegram(),
                  ),
                  _page(
                    'Server URL for frames',
                    'Where they get their pictures',
                    const ServerSettingsScreen.address(),
                  ),
                  _page(
                    'Username and password',
                    'And where you are signed in',
                    const ServerAccountScreen(),
                  ),
                  _page(
                    'Access tokens',
                    'What frames fetch their pictures with',
                    const ServerTokensScreen(),
                  ),
                ],
              ],
            ),
          if (_details != null)
            SettingsGroup(
              title: 'List of frames',
              children: [
                _detail(FrameDetail.battery, 'Battery level'),
                _detail(FrameDetail.firmware, 'Firmware version'),
              ],
            ),
          SettingsGroup(
            title: 'This phone',
            children: [
              ListTile(
                title: const Text('AI API keys'),
                subtitle: Text(
                  server?.isConnected == true
                      ? 'Used if your server has none'
                      : 'To make pictures with OpenAI or Google Gemini',
                ),
                trailing: const Icon(Icons.chevron_right),
                onTap: () => editPictureKeys(context),
              ),
            ],
          ),
          SettingsGroup(
            title: 'About',
            children: [
              ListTile(
                title: const Text('Version'),
                subtitle: Text(_version.isEmpty ? 'Unknown' : _version),
              ),
              if (_serverVersion.isNotEmpty)
                ListTile(
                  title: const Text('Server version'),
                  subtitle: Text(_serverVersion),
                ),
              ListTile(
                title: const Text('Star on GitHub'),
                subtitle: const Text('Helps others find the project'),
                trailing: const Icon(Icons.open_in_new),
                onTap: () => openInBrowser(context, projectUrl),
              ),
              ListTile(
                title: const Text('Licenses'),
                trailing: const Icon(Icons.chevron_right),
                onTap: () => showLicensePage(
                  context: context,
                  applicationVersion: _version,
                ),
              ),
            ],
          ),
        ],
      ),
      bottomNavigationBar: widget.bottomBar,
    );
  }
}
