import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import 'package:universal_ble/universal_ble.dart';

import '../models/bluetooth_wake.dart';
import '../models/device.dart';
import '../providers/device_provider.dart';
import '../providers/server_provider.dart';
import '../services/bluetooth_wake.dart';
import '../services/server_client.dart';
import 'busy_card.dart';

/// Wakes [device] over Bluetooth and waits until it answers over WiFi. Pops
/// true once it can be opened. A phone that can't use the radio's address (iOS
/// hides them) finds a built-in one by its name, and has a module, whose name
/// the app can't know, picked from a scan once.
class BluetoothWakeDialog extends StatefulWidget {
  const BluetoothWakeDialog({
    super.key,
    required this.device,
    required this.target,
    required this.isReachable,
    required this.onWoken,
    this.connect,
    this.wakeByServer,
    this.outOfRange = false,
    this.onlyByServer = false,
    this.onOpenAsleep,
  });

  final Device device;
  final WakeTarget target;

  /// Has the PhotoFrame server wake the frame, when this phone couldn't signal
  /// it. False if there is no server that can.
  final Future<bool> Function()? wakeByServer;

  /// This phone has just listened for the radio in vain: the server goes first.
  final bool outOfRange;

  /// The app doesn't know the frame's radio: there is none to pick here.
  final bool onlyByServer;

  /// Called when the owner would rather change the settings on the PhotoFrame
  /// server, before this pops false. Offered only if given.
  final VoidCallback? onOpenAsleep;

  /// Whether the frame answers now, or null when this phone can't tell.
  final Future<bool?> Function() isReachable;

  /// Called with the radio's ID on this phone once it took the wake signal.
  final Future<void> Function(String id) onWoken;

  /// Opens the frame once it is awake, still in this dialog. False when it
  /// didn't answer.
  final Future<bool> Function()? connect;

  /// A cold boot, WiFi and a DHCP lease.
  static const patience = Duration(seconds: 45);

  /// For a frame to show that a failed connection woke it.
  static const startTime = Duration(seconds: 20);

  /// How long to give a frame this phone can't check on.
  static const blindWait = Duration(seconds: 10);

  @override
  State<BluetoothWakeDialog> createState() => _BluetoothWakeDialogState();
}

class _BluetoothWakeDialogState extends State<BluetoothWakeDialog> {
  bool get _ios => defaultTargetPlatform == TargetPlatform.iOS;
  bool get _useMac => !_ios && widget.target.mac.isNotEmpty;
  late String _id = _useMac ? widget.target.mac : widget.target.localId;
  List<BleDevice> _found = [];
  String? _error;
  String? _busy = _waking;
  // Signalled: if it doesn't answer, connect again before another signal
  bool _woken = false;
  // The server signalled it, not this phone
  bool _byServer = false;
  // This phone tries only briefly while there is a server still to ask
  late bool _quick = widget.wakeByServer != null;
  // The server can't wake it either: a radio must be picked
  bool _pickOnly = false;
  // Bluetooth is in use: leaving now could keep the wake signal on
  bool _radio = false;
  final _closed = Completer<void>();

  static const _waking = 'Waking the frame…';

  // Closing takes an animation, during which this is still mounted
  bool get _open => mounted && !_closed.isCompleted;

  void _close() {
    if (!_closed.isCompleted) _closed.complete();
  }

  bool get _named => widget.target.name.isNotEmpty;

  @override
  void dispose() {
    _close();
    super.dispose();
  }

  @override
  void initState() {
    super.initState();
    _start();
  }

  Future<void> _start() async {
    final awake = await widget.isReachable();
    if (!_open) return;
    final woken = _woken;
    _woken = false;
    if (awake == true || (awake == null && woken)) return _finish();
    setState(() => _busy = null);
    if (_id.isNotEmpty || _named || widget.wakeByServer != null) await _wake();
  }

  // The wake signal is a button press: an awake frame must not get another
  Future<void> _retry() {
    setState(() {
      _error = null;
      _busy = _waking;
    });
    return _start();
  }

  Future<void> _finish() async {
    if (widget.connect case final connect?) {
      setState(() => _busy = 'Connecting…');
      final connected = await connect();
      if (!_open) return;
      if (!connected) {
        setState(() {
          _busy = null;
          _error = 'The frame is awake but did not answer.';
        });
        return;
      }
    }
    if (_open) Navigator.pop(context, true);
  }

  Future<void> _use(String busy, Future<void> Function() action) async {
    if (_busy != null) return;
    setState(() {
      _error = null;
      _found = [];
      _busy = busy;
      _radio = true;
    });
    try {
      await action();
    } catch (e) {
      _error = e is WakeException
          ? e.message
          : 'Bluetooth failed. Check your permissions and move closer to the frame.';
    } finally {
      if (mounted) {
        setState(() {
          _busy = null;
          _radio = false;
        });
      }
    }
  }

  Future<void> _scan() =>
      _use('Looking for nearby Bluetooth devices…', () async {
        final devices = await BluetoothWake.scan();
        if (devices.isEmpty) {
          throw const WakeException('No nearby devices found.');
        }
        _found = devices;
      });

  /// After this phone failed with [reason], before signalling anything: an
  /// awake frame would take a second signal as its button and go to sleep.
  Future<void> _askServer(NotSignalledException? reason) async {
    final ask = widget.wakeByServer;
    if (!_open) return;
    var sent = false;
    if (ask != null) {
      setState(() {
        _busy = 'Asking your PhotoFrame server to wake it…';
        _radio = false;
      });
      try {
        sent = await ask();
      } on ServerException catch (e) {
        // It never was asked: that comes first, and is what to fix
        final unasked = switch (e) {
          ServerUnreachableException() => '${e.message} ${e.advice}',
          ServerSignedOutException() => e.message,
          _ => null,
        };
        if (unasked != null && reason != null) {
          throw WakeException(
            '$unasked\n\nThis phone could not wake the frame by Bluetooth: '
            '${reason.message}',
          );
        }
        if (reason == null) throw WakeException(unasked ?? e.message);
        throw WakeException(
          '${reason.message}\n\nYour PhotoFrame server could not wake it '
          'either: ${e.message}',
        );
      }
    }
    if (!sent && widget.onlyByServer) {
      throw const WakeException(
        'Your PhotoFrame server can no longer wake this frame. Press its wake '
        'button.',
      );
    }
    _byServer = sent;
    _pickOnly = !sent && reason == null;
    if (!sent && reason != null) throw reason;
  }

  static const _notFound =
      'Could not reach the frame. Move closer and try again.';

  /// Finds a built-in radio by its name. False when the dialog was closed.
  Future<bool> _find() async {
    if (!_open) return false;
    // Nothing is signalled yet, so this can be cancelled
    setState(() => _radio = false);
    final id = await BluetoothWake.find(
      widget.target.name,
      cancelled: _closed.future,
      quick: _quick,
    );
    if (!_open) return false;
    if (id == null) throw const NotSignalledException(_notFound);
    setState(() {
      _id = id;
      _radio = true;
    });
    return true;
  }

  /// A connection that failed may have been made for a moment, which is the
  /// whole signal in link mode. Whether the frame starts after all.
  Future<bool> _wokenAnyway(NotSignalledException e) async {
    if (e is! WrongRadioException ||
        widget.target.mode != WakeMode.link ||
        widget.wakeByServer == null ||
        !_open) {
      return false;
    }
    setState(() {
      _busy = 'Checking if it is starting…';
      _radio = false;
    });
    return _online(BluetoothWakeDialog.startTime);
  }

  /// Signals the frame's radio from this phone.
  Future<void> _signal() async {
    if (_quick && widget.outOfRange) {
      throw const NotSignalledException(_notFound);
    }
    if (_id.isNotEmpty) {
      try {
        return await BluetoothWake.wake(
          _id,
          mode: widget.target.mode,
          quick: _quick,
        );
      } on WrongRadioException catch (e) {
        if (!_named || (_quick && e is OutOfRangeException)) rethrow;
      }
    }
    if (!await _find()) return;
    try {
      await BluetoothWake.wake(_id, mode: widget.target.mode);
    } on WrongRadioException {
      throw const WrongRadioException(_notFound);
    }
  }

  Future<void> _wake() async {
    _woken = false;
    _byServer = false;
    // Without a radio picked, only the server can tell which one it is
    final known = _id.isNotEmpty || _named;
    await _use(_waking, () async {
      if (!known) return _askServer(null);
      try {
        await _signal();
      } on NotSignalledException catch (e) {
        if (await _wokenAnyway(e)) return;
        final quick = _quick;
        _quick = false;
        try {
          await _askServer(e);
        } on NotSignalledException {
          // It is up to this phone after all, which only tried briefly
          if (!quick || !_open) rethrow;
          setState(() {
            _busy = _waking;
            _radio = true;
          });
          await _signal();
        }
      }
    });
    if (!_open || _error != null || (!known && !_byServer)) return;
    _woken = true;
    setState(() => _busy = 'Waiting for it to start…');
    if (!_byServer) await widget.onWoken(_id);
    if (await _online()) {
      if (_open) await _finish();
      return;
    }
    if (!_open) return;
    setState(() {
      _busy = null;
      // Look for it again, in case the remembered one isn't it
      if (_named && !_useMac && !_byServer) _id = '';
      _error =
          'The frame did not come online. '
          'Check that '
          '${_named || _byServer ? '' : 'you picked its own radio and that '}'
          'this phone is on the same network.';
    });
  }

  Future<bool> _online([Duration? patience]) async {
    final waited = Stopwatch()..start();
    var elapsed = Duration.zero;
    const step = Duration(seconds: 1);
    while (_open) {
      final reachable = await widget.isReachable();
      if (reachable == true) return true;
      final limit = reachable == null
          ? BluetoothWakeDialog.blindWait
          : patience ?? BluetoothWakeDialog.patience;
      // Checks can take seconds of their own
      final spent = waited.elapsed > elapsed ? waited.elapsed : elapsed;
      if (spent >= limit) return reachable == null;
      await Future<void>.delayed(step);
      elapsed += step;
    }
    return false;
  }

  @override
  Widget build(BuildContext context) {
    final cancel = TextButton(
      onPressed: _radio ? null : () => Navigator.pop(context, false),
      child: const Text('Cancel'),
    );
    final settings = widget.onOpenAsleep == null
        ? null
        : TextButton(
            onPressed: _radio
                ? null
                : () {
                    widget.onOpenAsleep!();
                    Navigator.pop(context, false);
                  },
            child: const Text('Open without waking'),
          );
    if (_busy case final busy?) {
      return PopScope(
        canPop: !_radio,
        onPopInvokedWithResult: (popped, _) {
          if (popped) _close();
        },
        child: BusyCard(
          text: busy,
          action: settings == null
              ? cancel
              : Wrap(children: [settings, cancel]),
        ),
      );
    }
    return PopScope(
      canPop: !_radio,
      onPopInvokedWithResult: (popped, _) {
        if (popped) _close();
      },
      child: AlertDialog(
        title: Text(widget.device.name),
        scrollable: true,
        content: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            if (_error != null)
              Padding(
                padding: const EdgeInsets.only(bottom: 12),
                child: Text(
                  _error!,
                  style: TextStyle(color: Theme.of(context).colorScheme.error),
                ),
              ),
            if (_named || widget.onlyByServer)
              const SizedBox()
            else if (_id.isEmpty)
              Text(
                '${_ios ? 'iOS hides Bluetooth addresses. ' : ''}'
                "Pick this frame's radio once, and this phone will "
                'remember it.',
              )
            else
              Text('Radio: $_id'),
            if (widget.target.mode == WakeMode.link)
              const Text(
                'Connecting is enough to wake a frame, so pick only the '
                'module wired to this one.',
              ),
            // Also after a failure: another radio may have been picked
            if (!_named && !widget.onlyByServer && (!_useMac || _error != null))
              TextButton.icon(
                icon: const Icon(Icons.bluetooth_searching),
                onPressed: _scan,
                label: const Text('Scan nearby'),
              ),
            for (final device in _found)
              ListTile(
                contentPadding: EdgeInsets.zero,
                title: Text(
                  device.name?.isNotEmpty == true
                      ? device.name!
                      : 'Unnamed device',
                ),
                subtitle: Text('${device.deviceId}\n${device.rssi ?? "?"} dBm'),
                onTap: () => setState(() {
                  _id = device.deviceId;
                  _found = [];
                  _error = null;
                }),
              ),
          ],
        ),
        actions: [
          ?settings,
          cancel,
          FilledButton(
            onPressed:
                (_id.isEmpty &&
                        !_named &&
                        (widget.wakeByServer == null || _pickOnly)) ||
                    _found.isNotEmpty
                ? null
                : _error == null
                ? _wake
                : _retry,
            child: Text(_error == null ? 'Wake' : 'Try again'),
          ),
        ],
      ),
    );
  }
}

/// How [server] wakes [device], or null when the app has none. A frame in
/// hotspot mode is on no network where the server could wake it for this phone.
Future<bool> Function()? serverWakeFor(
  ServerProvider? server,
  Device device,
  WakeTarget target,
) => server == null || server.address == null || device.isHotspot
    ? null
    : () => server.wakeFrame(frameId: target.frameId, host: device.address);

/// Wakes the connected frame from any screen, over the navigator of [key].
WakePrompt wakePromptOn(GlobalKey<NavigatorState> key) =>
    ({
      required device,
      required target,
      required isReachable,
      required onWoken,
    }) async {
      final context = key.currentContext;
      if (context == null) return false;
      final server = context.read<ServerProvider?>();
      await server?.ready;
      if (!context.mounted) return false;
      final woken = await showDialog<bool>(
        context: context,
        barrierDismissible: false,
        builder: (_) => BluetoothWakeDialog(
          device: device,
          target: target,
          isReachable: isReachable,
          onWoken: onWoken,
          wakeByServer: serverWakeFor(server, device, target),
        ),
      );
      return woken ?? false;
    };

class BluetoothWakeSettings extends StatefulWidget {
  const BluetoothWakeSettings({super.key, required this.config});
  final BluetoothWakeConfig config;

  @override
  State<BluetoothWakeSettings> createState() => _BluetoothWakeSettingsState();
}

class _BluetoothWakeSettingsState extends State<BluetoothWakeSettings> {
  late WakeMode? _mode = widget.config.mode;
  late bool _enabled = widget.config.enabled;
  late int _pin = widget.config.gpio;
  late final _mac = TextEditingController(text: widget.config.mac);
  bool _invalid = false;

  @override
  void dispose() {
    _mac.dispose();
    super.dispose();
  }

  void _save() {
    final address = _mac.text.trim().toUpperCase();
    if (address.isNotEmpty && !BluetoothWakeConfig.validMac(address)) {
      setState(() => _invalid = true);
      return;
    }
    Navigator.pop(
      context,
      BluetoothWakeConfig(
        widget.config.pins,
        _enabled,
        _pin,
        address,
        mode: _mode,
        builtin: widget.config.builtin,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final pins = widget.config.pins;
    final builtin = widget.config.builtin;
    return AlertDialog(
      title: const Text('Bluetooth wake'),
      scrollable: true,
      content: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SwitchListTile(
            contentPadding: EdgeInsets.zero,
            title: Text(
              _mode == null && !builtin ? 'Enable XY-MBO26A' : 'Enable wake',
            ),
            value: _enabled,
            onChanged: (v) => setState(() => _enabled = v),
          ),
          if (_mode != null && !builtin) ...[
            const Text('Newbit module'),
            DropdownButton<WakeMode>(
              value: _mode,
              isExpanded: true,
              items: [
                for (final mode in WakeMode.values)
                  DropdownMenuItem(value: mode, child: Text(mode.module)),
              ],
              onChanged: (mode) {
                if (mode == null || mode == _mode) return;
                setState(() {
                  _mode = mode;
                  _mac.clear();
                  _invalid = false;
                });
              },
            ),
            Text(
              _mode == WakeMode.link
                  ? 'Any connection can wake the frame. Verify LINK is low when idle and high when connected.'
                  : 'Send a short pulse to IO1 over Bluetooth.',
            ),
          ],
          if (!builtin) ...[
            DropdownButton<int>(
              value: _pin,
              isExpanded: true,
              items: [
                for (final pin in pins)
                  DropdownMenuItem(
                    value: pin,
                    child: Text(
                      'GPIO $pin${pin == pins.first ? " (Wake)" : ""}',
                    ),
                  ),
              ],
              onChanged: (pin) => setState(() => _pin = pin!),
            ),
            Text(
              _pin == pins.first
                  ? 'Shared Wake requires hardware inversion and a pulse limiter. Holding Wake for 5 seconds can reset WiFi.'
                  : 'Use a direct active-high signal on this dedicated input.',
            ),
          ],
          const SizedBox(height: 16),
          TextField(
            controller: _mac,
            autocorrect: false,
            decoration: InputDecoration(
              labelText: 'Module MAC (optional)',
              hintText: 'AA:BB:CC:DD:EE:FF',
              errorText: _invalid ? 'Enter a valid module MAC' : null,
            ),
          ),
          Text(
            _mode != widget.config.mode
                ? 'Enter the new module MAC or choose it in the list of frames. On iOS, always choose it there.'
                : 'Wake it from the list of frames. On iOS or without a MAC, choose the nearby module there.',
          ),
        ],
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('Cancel'),
        ),
        FilledButton(onPressed: _save, child: const Text('Save')),
      ],
    );
  }
}
