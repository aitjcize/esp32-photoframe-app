import 'package:flutter/material.dart';

import '../../models/device.dart';
import '../../providers/device_provider.dart';
import '../../services/api_client.dart';
import '../../services/data_size.dart';
import '../../widgets/settings_group.dart';
import 'settings_page.dart';

/// What the frame keeps its pictures on.
class StoragePage extends StatelessWidget {
  const StoragePage({super.key});

  @override
  Widget build(BuildContext context) => SettingsPage(
    title: 'Storage',
    children: (context, provider, config) {
      final info = provider.systemInfo;
      if (info == null) return const [];
      return [
        SettingsGroup(
          children: [
            switch (info.storage) {
              FrameStorage.missingCard => const ListTile(
                leading: Icon(Icons.sd_card_alert_outlined),
                title: Text('No SD card'),
                subtitle: Text(
                  'To keep pictures and albums on the frame, put a card in '
                  'and restart it.',
                ),
              ),
              FrameStorage.none => const ListTile(
                leading: Icon(Icons.cloud_outlined),
                title: Text('No storage'),
                subtitle: Text(
                  'This frame keeps no pictures. It can show those you send '
                  'it and those from a web address.',
                ),
              ),
              _ => _meter(context, info),
            },
          ],
        ),
        if (info.storage == FrameStorage.sdCard ||
            info.storage == FrameStorage.flash)
          SettingsGroup(
            children: [
              ListTile(
                leading: Icon(
                  Icons.delete_forever_outlined,
                  color: Theme.of(context).colorScheme.error,
                ),
                title: Text(
                  'Erase all pictures',
                  style: TextStyle(color: Theme.of(context).colorScheme.error),
                ),
                subtitle: Text(
                  'Formats the ${storageName(info).toLowerCase()}'.replaceFirst(
                    'sd card',
                    'SD card',
                  ),
                ),
                onTap: () => showDialog<void>(
                  context: context,
                  barrierDismissible: false,
                  builder: (_) => _EraseDialog(provider, info),
                ),
              ),
            ],
          ),
      ];
    },
  );

  static Widget _meter(BuildContext context, SystemInfo info) => ListTile(
    leading: Icon(
      info.storage == FrameStorage.sdCard
          ? Icons.sd_card_outlined
          : Icons.memory,
    ),
    title: Text(storageName(info)),
    subtitle: info.storageTotal == 0
        ? null
        : Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            spacing: 8,
            children: [
              Text(
                '${dataSize(info.storageUsed)} of '
                '${dataSize(info.storageTotal)} used',
              ),
              LinearProgressIndicator(
                value: info.storageUsedPercent.clamp(0, 1),
                minHeight: 6,
                borderRadius: BorderRadius.circular(3),
                // A track that shows on the card
                backgroundColor: Theme.of(context).colorScheme.outlineVariant,
                semanticsLabel: 'Storage used',
              ),
              const SizedBox(height: 2),
            ],
          ),
  );
}

String storageName(SystemInfo info) => switch (info.storage) {
  FrameStorage.sdCard => 'SD card',
  FrameStorage.flash => 'Built-in storage',
  FrameStorage.missingCard => 'No SD card',
  FrameStorage.none => 'No storage',
  null => 'Storage',
};

/// Has the user tick what is lost before it is.
class _EraseDialog extends StatefulWidget {
  const _EraseDialog(this.provider, this.info);

  final DeviceProvider provider;
  final SystemInfo info;

  @override
  State<_EraseDialog> createState() => _EraseDialogState();
}

class _EraseDialogState extends State<_EraseDialog> {
  bool _sure = false;
  bool _erasing = false;
  String? _error;

  Future<void> _erase() async {
    setState(() {
      _erasing = true;
      _error = null;
    });
    final provider = widget.provider;
    try {
      await provider.apiClient!.formatStorage();
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _erasing = false;
        _error = e is ApiException || e is FrameAsleepException
            ? 'Not erased: $e'
            : 'The frame did not confirm it. Its albums show whether it is '
                  'done.';
      });
      return;
    }
    // Erased, whether or not these can be read
    await provider.refreshAlbums();
    await provider.refreshSystemInfo().onError((_, _) {});
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      const SnackBar(content: Text('All pictures on the frame are erased')),
    );
    Navigator.pop(context);
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return PopScope(
      canPop: !_erasing,
      child: AlertDialog(
        title: const Text('Erase all pictures?'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          spacing: 12,
          children: [
            Text(
              widget.info.storage == FrameStorage.sdCard
                  ? 'The SD card is formatted: every picture, album and other '
                        'file on it is gone for good. Settings stay.'
                  : 'Every picture and album on the frame is gone for good. '
                        'Settings stay.',
            ),
            CheckboxListTile(
              value: _sure,
              contentPadding: EdgeInsets.zero,
              controlAffinity: ListTileControlAffinity.leading,
              title: const Text('I have copies, or need none'),
              onChanged: _erasing
                  ? null
                  : (v) => setState(() => _sure = v ?? false),
            ),
            if (_erasing) const LinearProgressIndicator(),
            if (_error case final error?)
              Text(error, style: TextStyle(color: scheme.error)),
          ],
        ),
        actions: [
          TextButton(
            onPressed: _erasing ? null : () => Navigator.pop(context),
            child: const Text('Cancel'),
          ),
          FilledButton(
            style: FilledButton.styleFrom(
              backgroundColor: scheme.error,
              foregroundColor: scheme.onError,
            ),
            onPressed: _sure && !_erasing ? _erase : null,
            child: const Text('Erase'),
          ),
        ],
      ),
    );
  }
}
