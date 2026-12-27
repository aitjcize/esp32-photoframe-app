import 'dart:async';

import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import 'package:url_launcher/url_launcher.dart';

import '../models/tailscale.dart';
import '../providers/device_provider.dart';
import '../services/api_client.dart';
import '../widgets/page_scaffold.dart';

/// Puts the connected frame on the owner's tailnet, or takes it off.
class TailscaleScreen extends StatefulWidget {
  const TailscaleScreen({super.key});

  @override
  State<TailscaleScreen> createState() => _TailscaleScreenState();
}

class _TailscaleScreenState extends State<TailscaleScreen> {
  TailscaleStatus? _status;
  String? _error;
  bool _restarting = false;
  bool _busy = false;
  Timer? _again;

  /// Tells answers from before a change from those after it
  int _round = 0;

  @override
  void initState() {
    super.initState();
    _read(wake: true);
  }

  @override
  void dispose() {
    _again?.cancel();
    super.dispose();
  }

  void _readIn(int seconds) {
    _again?.cancel();
    if (mounted) _again = Timer(Duration(seconds: seconds), _read);
  }

  Future<void> _read({bool wake = false}) async {
    final round = _round;
    final api = context.read<DeviceProvider>().apiClient;
    if (api == null) return;
    try {
      final status = await api.getTailscale(wake: wake);
      if (!mounted || round != _round) return;
      setState(() {
        _status = status;
        _restarting = false;
        _error = null;
      });
      switch (status.state) {
        case 'off':
          break;
        case 'connected':
          _readIn(15);
        default:
          _readIn(3);
      }
    } catch (e) {
      if (!mounted || round != _round) return;
      setState(() {
        _status = null;
        // A restart takes a while, but a frame that refuses is back from it
        if (_refuses(e)) _restarting = false;
        if (!_restarting) _error = 'The frame did not say: ${_reason(e)}';
      });
      _readAfter(e, 5);
    }
  }

  static bool _refuses(Object? e) =>
      e is ApiException && (e.isUnauthorized || e.isRateLimited);

  /// Each wrong password counts towards the frame locking this phone out:
  /// asks no more after one, and not before a lockout ends.
  void _readAfter(Object? e, int seconds) {
    if (e is ApiException && e.isUnauthorized) return;
    _readIn(
      e is ApiException && e.isRateLimited
          ? (e.retryAfter?.inSeconds ?? 60) + 1
          : seconds,
    );
  }

  static String _reason(Object e) => switch (e) {
    ApiException(isUnauthorized: true) =>
      'it wants its password. Enter it in the settings.',
    ApiException(isRateLimited: true) => describeLockout(e.retryAfter),

    _ => '$e',
  };

  Future<void> _change(String action, String title, String what) async {
    final sure = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(title),
        content: Text('$what\n\nThe frame restarts.'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text('Restart now'),
          ),
        ],
      ),
    );
    if (sure != true || !mounted) return;
    final api = context.read<DeviceProvider>().apiClient;
    if (api == null) return;
    _round++;
    _again?.cancel();
    setState(() {
      _busy = true;
      _error = null;
    });
    Exception? refused;
    try {
      await api.changeTailscale(action);
    } on ApiException catch (e) {
      refused = e;
    } on FrameAsleepException catch (e) {
      refused = e;
    } catch (_) {
      // It may have restarted before its answer got here
    }
    if (!mounted) return;
    setState(() {
      _busy = false;
      if (refused == null) {
        _status = null;
        _restarting = true;
      }
    });
    if (refused != null) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Not changed: ${_reason(refused)}')),
      );
    }
    _readAfter(refused, refused == null ? 5 : 1);
  }

  Future<void> _signIn(Uri url) async {
    final messenger = ScaffoldMessenger.of(context);
    var opened = false;
    try {
      opened = await launchUrl(url, mode: LaunchMode.externalApplication);
    } catch (_) {
      // Without the reason, which may have the address: it lets a device in
    }
    if (!opened && messenger.mounted) {
      messenger.showSnackBar(
        const SnackBar(content: Text('Could not open the browser')),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context), status = _status;
    final config = context.watch<DeviceProvider>().config;
    final quiet = theme.textTheme.bodyMedium?.copyWith(
      color: theme.colorScheme.onSurfaceVariant,
    );
    return PageScaffold(
      appBar: AppBar(title: const Text('Tailscale')),
      body: ListView(
        padding: const EdgeInsets.all(20),
        children: [
          Text(
            _restarting
                ? 'Restarting…'
                : status?.says ?? (_error == null ? 'Asking the frame…' : ''),
            style: theme.textTheme.titleLarge,
          ),
          if (_restarting)
            Text(
              'If this takes long, check that your phone is on the same WiFi '
              'as the frame.',
              style: quiet,
            ),
          if (_error case final error?)
            Text(error, style: TextStyle(color: theme.colorScheme.error)),
          if (status != null && status.ip.isNotEmpty)
            SelectableText(status.ip, style: theme.textTheme.bodyLarge),
          const SizedBox(height: 16),
          if (status != null) ...[
            if (status.loginUrl case final url?)
              FilledButton(
                onPressed: () => _signIn(url),
                child: const Text('Sign in to Tailscale'),
              ),
            if (status.state == 'off')
              FilledButton(
                onPressed: _busy || config?.isHotspot == true
                    ? null
                    : () => _change(
                        'enable',
                        'Turn Tailscale on?',
                        'Then sign in here to add the frame to your tailnet.',
                      ),
                child: const Text('Turn on'),
              )
            else if (status.state != 'erase_failed') ...[
              const SizedBox(height: 8),
              OutlinedButton(
                onPressed: _busy
                    ? null
                    : () => _change(
                        'disable',
                        'Turn Tailscale off?',
                        'The frame leaves your tailnet but can come back '
                            'without signing in again.',
                      ),
                child: const Text('Turn off'),
              ),
            ],
            if (status.canForget) ...[
              const SizedBox(height: 8),
              TextButton(
                onPressed: _busy
                    ? null
                    : () => _change(
                        'forget',
                        'Forget this tailnet?',
                        'The frame erases its Tailscale keys. Remove it in '
                            'the Tailscale admin console too.',
                      ),
                style: TextButton.styleFrom(
                  foregroundColor: theme.colorScheme.error,
                ),
                child: const Text('Forget this tailnet'),
              ),
            ],
            if (status.state == 'off' && config?.isHotspot == true)
              Text('Put the frame on your WiFi first.', style: quiet),
          ],
          const SizedBox(height: 16),
          Text(
            'Over your tailnet you can open the frame from anywhere while it '
            'is awake, and it can fetch photos from a server there, by its '
            'full name ending in .ts.net or its IPv4 address.\n\n'
            'Everyone on your tailnet can open its settings unless it has a '
            'password. It is experimental, and each connection uses more '
            'battery.',
            style: quiet,
          ),
        ],
      ),
    );
  }
}
