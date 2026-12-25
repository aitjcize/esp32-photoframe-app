import 'package:flutter/material.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:provider/provider.dart';

import '../providers/server_provider.dart';
import '../widgets/settings_group.dart';
import 'server_screen.dart';

/// What isn't of a single frame: the server, and the app itself.
class AppSettingsScreen extends StatefulWidget {
  const AppSettingsScreen({super.key, required this.bottomBar});

  final Widget bottomBar;

  @override
  State<AppSettingsScreen> createState() => _AppSettingsScreenState();
}

class _AppSettingsScreenState extends State<AppSettingsScreen> {
  String _version = '';

  @override
  void initState() {
    super.initState();
    _readVersion();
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

  @override
  Widget build(BuildContext context) {
    final server = context.watch<ServerProvider?>();
    final address = server?.address;
    return Scaffold(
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
                  leading: const Icon(Icons.dns_outlined),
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
                  onTap: () => Navigator.push(
                    context,
                    MaterialPageRoute<void>(
                      builder: (_) => const ServerScreen(),
                    ),
                  ),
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
