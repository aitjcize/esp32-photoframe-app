import 'dart:async';

import 'package:flutter/material.dart';

import '../../models/device.dart';
import '../../providers/device_provider.dart';

/// Tells a driver board which panel is on it, and waits for it to restart.
class PanelDialog extends StatefulWidget {
  const PanelDialog(this.provider, {super.key});

  final DeviceProvider provider;

  /// How long it may take to come back, and how often to ask
  static const patience = Duration(seconds: 90);
  static const interval = Duration(seconds: 3);

  @override
  State<PanelDialog> createState() => _PanelDialogState();
}

class _PanelDialogState extends State<PanelDialog> {
  late final List<PanelChoice> _panels = widget.provider.systemInfo!.panels;
  late final String _current = widget.provider.systemInfo!.panel;
  late String _choice = _current;
  bool _busy = false;
  String? _said;
  bool _failed = false;

  void _say(String? text, {bool busy = false, bool failed = false}) {
    if (!mounted) return;
    setState(() {
      _said = text;
      _busy = busy;
      _failed = failed;
    });
  }

  Future<void> _finish() async {
    // Colors and defaults go with the panel
    await widget.provider.refreshSystemInfo().onError((_, _) {});
    await widget.provider.refreshSettings();
    if (mounted) Navigator.pop(context);
  }

  Future<void> _apply() async {
    final provider = widget.provider, id = _choice;
    final api = provider.apiClient!;
    _say(null, busy: true);
    try {
      // It has that one already if it was changed elsewhere
      if (!await api.setPanel(id)) return await _finish();
    } catch (e) {
      return _say('Not changed: $e', failed: true);
    }
    _say('The frame is restarting…', busy: true);
    for (
      var waited = Duration.zero;
      waited < PanelDialog.patience;
      waited += PanelDialog.interval
    ) {
      await Future<void>.delayed(PanelDialog.interval);
      if (!mounted || !identical(provider.apiClient, api)) return;
      try {
        final info = await api.getSystemInfo(timeout: PanelDialog.interval);
        if (info.panel != id) continue;
      } catch (_) {
        continue; // Still restarting
      }
      return _finish();
    }
    _say(
      'The frame has not come back yet. Look at it, and open it again once it '
      'shows a picture.',
      failed: true,
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final changed = _choice != _current;
    return AlertDialog(
      title: const Text('Panel'),
      contentPadding: const EdgeInsets.fromLTRB(0, 16, 0, 8),
      content: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Padding(
              padding: EdgeInsets.symmetric(horizontal: 24),
              child: Text(
                'The one connected to this board. The frame restarts to use '
                'another.',
              ),
            ),
            const SizedBox(height: 8),
            RadioGroup<String>(
              groupValue: _choice,
              onChanged: (id) => setState(() => _choice = id ?? _choice),
              child: Column(
                children: [
                  for (final panel in _panels)
                    RadioListTile(
                      value: panel.id,
                      enabled: !_busy,
                      title: Text(panel.label),
                      subtitle: switch (panel.connector) {
                        final connector? => Text(connector),
                        null => null,
                      },
                    ),
                ],
              ),
            ),
            for (final (text, style) in [
              if (changed && _panels.any((p) => p.connector != null))
                (
                  "Set the board's jumper to the panel's connector first.",
                  theme.textTheme.bodyMedium,
                ),
              if (_said case final said?)
                (
                  said,
                  theme.textTheme.bodyMedium?.copyWith(
                    color: _failed ? theme.colorScheme.error : null,
                  ),
                ),
            ])
              Padding(
                padding: const EdgeInsets.fromLTRB(24, 8, 24, 0),
                child: Text(text, style: style),
              ),
            if (_busy)
              const Padding(
                padding: EdgeInsets.fromLTRB(24, 12, 24, 0),
                child: LinearProgressIndicator(),
              ),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: Text(_busy || _failed ? 'Close' : 'Cancel'),
        ),
        FilledButton(
          onPressed: changed && !_busy ? _apply : null,
          child: const Text('Restart'),
        ),
      ],
    );
  }
}
