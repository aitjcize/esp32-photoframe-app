import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:provider/provider.dart';

import '../../providers/device_provider.dart';
import '../../services/api_client.dart';
import '../../services/settings_file.dart';

/// Copies the connected frame's settings, for [importSettings] or the frame's
/// web page.
Future<void> exportSettings(BuildContext context) async {
  final api = context.read<DeviceProvider>().apiClient!;
  final messenger = ScaffoldMessenger.of(context);
  String said;
  try {
    // Wakes the frame for the rest
    final config = await api.getRawConfig();
    final [processing, palette, info] = await Future.wait([
      api.getProcessingSettings(),
      api.getPaletteSettings(),
      api.getRawSystemInfo(),
    ]);
    await Clipboard.setData(
      ClipboardData(
        text: SettingsFile(
          config: config,
          processing: processing,
          palette: palette,
          info: info,
        ).encode(),
      ),
    );
    said =
        'Settings copied, without passwords and keys. Paste them somewhere '
        'safe.';
  } catch (e) {
    said = 'Export failed: $e';
  }
  if (messenger.mounted) {
    messenger.showSnackBar(SnackBar(content: Text(said)));
  }
}

/// Asks for exported settings, puts them on the connected frame and says
/// what it did not take.
Future<void> importSettings(BuildContext context) async {
  final provider = context.read<DeviceProvider>();
  final file = await showDialog<SettingsFile>(
    context: context,
    builder: (_) => const _ImportDialog(),
  );
  if (file == null || !context.mounted) return;
  final messenger = ScaffoldMessenger.of(context);

  String? refused;
  var missing = <String>[];
  try {
    await provider.writeToFrame((api) async {
      // The config last: one that sets a password shuts out what follows
      if (file.processing case final processing?) {
        await api.setProcessingSettings(processing);
      }
      if (file.palette case final palette?)
        await api.setPaletteSettings(palette);
      if (file.config case final config?) {
        final before = await api.getRawConfig();
        // Without its password the frame can't join another network
        if (config['wifi_password'] == null &&
            config['wifi_ssid'] != before['wifi_ssid']) {
          config.remove('wifi_ssid');
        }
        try {
          await api.setRawConfig(config);
        } on ApiException catch (e) {
          if (e.statusCode != 400) rethrow;
          refused = e.message; // The rest of the settings still applied
        }
        Map<String, dynamic> now;
        try {
          now = await api.getRawConfig();
        } on ApiException catch (e) {
          final password = config['http_password'];
          if (!e.isUnauthorized || password is! String) rethrow;
          // It took the file's password along with the rest
          await provider.setPassword(password);
          now = await provider.apiClient!.getRawConfig();
        }
        missing = SettingsFile.notTaken(config, now);
      }
    });
    await provider.refreshSettings();
  } catch (e) {
    if (messenger.mounted) {
      messenger.showSnackBar(SnackBar(content: Text('Import failed: $e')));
    }
    return;
  }
  if (!context.mounted) return;
  if (refused == null && missing.isEmpty) {
    messenger.showSnackBar(const SnackBar(content: Text('Settings imported')));
    return;
  }
  await showDialog<void>(
    context: context,
    builder: (context) => AlertDialog(
      title: const Text('Not all settings were imported'),
      content: SingleChildScrollView(
        child: Text(
          [
            if (refused != null) 'The frame says: $refused.',
            if (missing.isNotEmpty)
              'It did not take: '
                  '${missing.map((k) => k.replaceAll('_', ' ')).join(', ')}.',
            'It has the other settings.',
          ].join('\n\n'),
        ),
      ),
      actions: [
        FilledButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('OK'),
        ),
      ],
    ),
  );
}

class _ImportDialog extends StatefulWidget {
  const _ImportDialog();

  @override
  State<_ImportDialog> createState() => _ImportDialogState();
}

class _ImportDialogState extends State<_ImportDialog> {
  final _text = TextEditingController();
  String? _error;

  @override
  void dispose() {
    _text.dispose();
    super.dispose();
  }

  Future<void> _paste() async {
    final data = await Clipboard.getData(Clipboard.kTextPlain);
    if (!mounted || data?.text == null) return;
    setState(() {
      _text.text = data!.text!;
      _error = null;
    });
  }

  void _import() {
    try {
      Navigator.pop(context, SettingsFile.parse(_text.text));
    } on FormatException catch (e) {
      setState(() => _error = e.message);
    }
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
    title: const Text('Import settings'),
    content: SingleChildScrollView(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Text(
            "Paste settings exported here or from the frame's web page. They "
            "replace this frame's own.",
          ),
          const SizedBox(height: 12),
          TextField(
            controller: _text,
            maxLines: 5,
            autocorrect: false,
            onChanged: (_) {
              if (_error != null) setState(() => _error = null);
            },
            decoration: InputDecoration(
              border: const OutlineInputBorder(),
              errorText: _error,
              errorMaxLines: 4,
            ),
          ),
          TextButton.icon(
            onPressed: _paste,
            icon: const Icon(Icons.content_paste),
            label: const Text('Paste'),
          ),
        ],
      ),
    ),
    actions: [
      TextButton(
        onPressed: () => Navigator.pop(context),
        child: const Text('Cancel'),
      ),
      FilledButton(onPressed: _import, child: const Text('Import')),
    ],
  );
}
