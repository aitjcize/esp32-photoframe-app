import 'dart:async';

import 'package:flutter/material.dart';

import '../../models/config.dart';
import '../../providers/device_provider.dart';
import '../../services/api_client.dart';
import '../../services/cron.dart';
import '../../widgets/settings_group.dart';

/// The last picture that failed to come, and the servers whose certificates
/// the frame checks. Null without either.
Widget? webSources(
  BuildContext context,
  DeviceProvider provider,
  DeviceConfig config,
) {
  final urls = _secureUrls(config);
  final trusted = config.certServers?.map(serverOf).toSet();
  final here = provider.stored == null;
  // The server's copy of it may be long over
  final error = here ? config.lastFetchError : '';
  if (error.isEmpty && (urls.isEmpty || trusted == null)) {
    return null;
  }
  final scheme = Theme.of(context).colorScheme;
  return SettingsGroup(
    title: 'From the web',
    children: [
      if (error.isNotEmpty)
        ListTile(
          leading: Icon(Icons.error_outline, color: scheme.error),
          title: const Text('The last picture did not come'),
          subtitle: SelectableText(error),
        ),
      // Firmware that can't be told to trust one reports none
      if (trusted != null)
        for (final MapEntry(key: server, value: url) in urls.entries)
          ListTile(
            leading: const Icon(Icons.verified_user_outlined),
            title: Text(Uri.parse(url).authority),
            subtitle: Text(
              trusted.contains(server)
                  ? "The frame trusts this server's own certificate"
                  : 'Its certificate is checked as for any website',
            ),
            trailing: Icon(here ? Icons.chevron_right : Icons.bedtime_outlined),
            enabled: here,
            onTap: () => showDialog<void>(
              context: context,
              builder: (_) => _TrustDialog(provider, url),
            ),
          ),
    ],
  );
}

/// Whether [webSources] shows certificates, which only the frame can trust
bool showsCertificates(DeviceConfig? config) =>
    config?.certServers != null && _secureUrls(config!).isNotEmpty;

/// One address of each server the frame reaches over HTTPS, by its server
Map<String, String> _secureUrls(DeviceConfig config) {
  final urls = <String, String>{};
  for (final url in _urls(config)) {
    if (url.toLowerCase().startsWith('https://')) {
      urls.putIfAbsent(serverOf(url), () => url);
    }
  }
  return urls;
}

/// The addresses the frame fetches pictures from
Iterable<String> _urls(DeviceConfig config) => switch (config.rotateSchedules) {
  final schedules? =>
    schedules
        .where((s) => s['source'] == 'url')
        .map((s) => '${s['url'] ?? ''}'.trim()),
  null => [if (config.rotationMode == 'url') config.imageUrl.trim()],
}.where((url) => url.isNotEmpty);

class _TrustDialog extends StatefulWidget {
  const _TrustDialog(this.provider, this.url);

  final DeviceProvider provider;
  final String url;

  @override
  State<_TrustDialog> createState() => _TrustDialogState();
}

class _TrustDialogState extends State<_TrustDialog> {
  bool _asking = false;
  String? _error;

  /// Whether it has one of its own, once the frame has looked
  bool? _own;

  Future<void> _trust() async {
    setState(() {
      _asking = true;
      _error = null;
    });
    try {
      final own = await widget.provider.apiClient!.trustCertificate(widget.url);
      await widget.provider.refreshConfig();
      if (mounted) setState(() => _own = own);
    } catch (e) {
      final said = e is ApiException || e is FrameAsleepException;
      if (mounted) {
        setState(
          () => _error = said
              ? '$e'
              : 'The frame did not answer. Try again in a moment.',
        );
      }
    }
    if (mounted) setState(() => _asking = false);
  }

  @override
  Widget build(BuildContext context) {
    final host = Uri.parse(widget.url).authority;
    return AlertDialog(
      title: const Text('Trust the certificate?'),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        spacing: 12,
        children: [
          Text(switch (_own) {
            true => 'The frame now trusts the certificate $host shows.',
            false =>
              'The certificate of $host is a public one, which the frame '
                  'accepts by itself.',
            null =>
              'A server at home often has a certificate of its own, which the '
                  'frame remembers when you save its address. If the server '
                  'has a new one, let the frame look at $host again and trust '
                  'what it shows. Do this at home, not over a network you do '
                  "not know.",
          }),
          if (_asking) const LinearProgressIndicator(),
          if (_error case final error?)
            Text(
              error,
              style: TextStyle(color: Theme.of(context).colorScheme.error),
            ),
        ],
      ),
      actions: _own != null
          ? [
              FilledButton(
                onPressed: () => Navigator.pop(context),
                child: const Text('Done'),
              ),
            ]
          : [
              TextButton(
                onPressed: () => Navigator.pop(context),
                child: const Text('Cancel'),
              ),
              FilledButton(
                onPressed: _asking ? null : _trust,
                child: const Text('Trust'),
              ),
            ],
    );
  }
}
