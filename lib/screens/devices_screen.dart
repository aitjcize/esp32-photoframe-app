import 'dart:async';

import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../models/bluetooth_wake.dart';
import '../models/device.dart';
import '../providers/device_provider.dart';
import '../providers/server_provider.dart';
import '../services/api_client.dart';
import '../services/bluetooth_wake.dart';
import '../services/device_discovery.dart';
import '../services/saved_devices.dart';
import '../services/wifi_qr.dart';
import 'busy_card.dart';
import 'bluetooth_wake_dialog.dart';
import 'hotspot_join_dialog.dart';
import 'provisioning_screen.dart';
import 'server_screen.dart';
import 'wifi_qr_scan_screen.dart';

class DevicesScreen extends StatefulWidget {
  const DevicesScreen({super.key, this.createDiscovery});

  /// Makes the mDNS discovery this screen runs. Tests swap in a fake.
  final DeviceDiscovery Function()? createDiscovery;

  @override
  State<DevicesScreen> createState() => _DevicesScreenState();
}

/// What came of connecting to a frame: one of the two is set
typedef _Attempt = ({SystemInfo? info, Object? error});

class _DevicesScreenState extends State<DevicesScreen>
    with WidgetsBindingObserver {
  late final DeviceDiscovery _discovery =
      widget.createDiscovery?.call() ?? DeviceDiscovery();
  List<Device> _discoveredDevices = [];
  // The name of the frame just set up, until it is online
  String? _starting;
  String _startingSsid = '';
  int _setups = 0;
  // Built-in radios in range, by name: this phone's ID for each
  Map<String, String> _radios = {};
  // The search for them under way, and what ends it
  Future<void>? _looking;
  Completer<void> _stopLooking = Completer();
  List<Device> _savedDevices = [];
  final _targets = <Device, WakeTarget>{};
  Set<String> _onlineHosts = {};
  StreamSubscription<List<Device>>? _sub;
  StreamSubscription<Set<String>>? _onlineSub;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _loadSavedDevices();
    _sub = _discovery.devices.listen((devices) {
      setState(() => _discoveredDevices = devices);
    });
    _onlineSub = _discovery.onlineHosts.listen((hosts) {
      setState(() => _onlineHosts = hosts);
    });
    _startScan();
    _lookForRadios();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state != AppLifecycleState.resumed) return;
    _searchAgain();
    _lookForRadios();
  }

  /// Looks for frames over Bluetooth, which finds sleeping ones too. Asks for
  /// permission only when the owner [asked] for the search.
  Future<void> _lookForRadios({bool asked = false}) async {
    if (!asked && !await BluetoothWake.allowed()) return;
    // Not while a dialog or another screen uses Bluetooth
    if (!mounted ||
        _looking != null ||
        ModalRoute.of(context)?.isCurrent == false) {
      return;
    }
    final stop = _stopLooking = Completer();
    final search = _findRadios(asked, stop);
    setState(() {
      _looking = search;
    });
    await search;
    _looking = null;
    if (mounted) setState(() {});
  }

  Future<void> _findRadios(bool asked, Completer<void> stop) async {
    final seen = <String, String>{};
    try {
      await BluetoothWake.findFrames((name, id) {
        seen[name] = id;
        if (mounted && _radios[name] != id) {
          setState(() => _radios = {..._radios, name: id});
        }
      }, cancelled: stop.future);
      // Out of range, or being set up again
      if (!stop.isCompleted) _radios = seen;
    } catch (e) {
      debugPrint('Bluetooth search: $e');
      if (!asked || !mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(e is WakeException ? '$e' : 'Bluetooth failed.'),
        ),
      );
    }
  }

  // A tap is waiting for the search to end
  bool _yielding = false;

  /// Frees Bluetooth for something else. False if that must not open: another
  /// tap came first, or the screen is gone.
  Future<bool> _endLooking() async {
    if (_yielding) return false;
    _yielding = true;
    if (!_stopLooking.isCompleted) _stopLooking.complete();
    await _looking;
    _yielding = false;
    return mounted && ModalRoute.of(context)?.isCurrent != false;
  }

  /// Whether a saved frame, or the one just set up, has the radio [name].
  bool _knownRadio(String name) {
    final ssid = setupSsidOfRadio(name);
    return (_starting != null && ssid == _startingSsid) ||
        _savedDevices.any((d) => d.setupSsid == ssid) ||
        _targets.values.any(
          (t) => t.name == name || hotspotSsidFor(t.frameId) == ssid,
        );
  }

  /// The radio in range of a discovered frame, if any.
  String? _radioOf(Device device) => _radios.keys
      .where((name) => setupSsidOfRadio(name) == device.setupSsid)
      .firstOrNull;

  /// Opens a frame that isn't saved by its radio, waking it unless it is up.
  Future<void> _openRadio(String name) async {
    final id = _radios[name];
    final ssid = setupSsidOfRadio(name);
    if (id == null || ssid == null) return;
    if (!await _endLooking() || !mounted) return;
    final provider = context.read<DeviceProvider>();
    Device? found;
    _Attempt? first;
    var closed = false;
    final awake = await showDialog<bool>(
      context: context,
      barrierDismissible: false,
      builder: (_) => BluetoothWakeDialog(
        device: Device(name: name, host: ''),
        target: (
          frameId: '',
          mac: '',
          localId: id,
          mode: WakeMode.pulse,
          name: name,
        ),
        isReachable: () async =>
            (found = await _discovery.findAwake(ssid)) != null,
        // Kept once it is saved
        onWoken: (id) => SavedDevices.rememberSetupRadio(ssid, id),
        connect: () async {
          first = await _connectWoken(provider, found!, () => closed);
          return first != null;
        },
      ),
    );
    closed = true;
    if (awake != true || !mounted) {
      provider.disconnect();
      return;
    }
    await _connectToDevice(found!, first: first);
  }

  Future<void> _searchAgain() async {
    try {
      await _discovery.searchAgain();
    } catch (e) {
      debugPrint('Discovery error: $e');
    }
  }

  /// Shows a frame that was just set up as starting until it answers.
  Future<void> _awaitFrame(String name, String setupSsid) async {
    // Blank keeps a name this app doesn't know
    if (name.isEmpty) return;
    final setup = ++_setups;
    setState(() {
      _starting = name;
      _startingSsid = setupSsid;
    });
    final frame = await _discovery.waitForFrame(
      name: name,
      setupSsid: setupSsid,
    );
    if (frame case (:final device, :final info?)) {
      try {
        await SavedDevices.addSetUp(device, info);
        if (mounted) await _loadSavedDevices();
      } catch (e) {
        // Still listed as discovered
        debugPrint('Could not save the new frame: $e');
      }
    }
    // Another setup may have replaced it
    if (!mounted || setup != _setups) return;
    setState(() => _starting = null);
    if (frame != null) return _askAboutServer();
    // It may have come up under another address
    _searchAgain();
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text('$name is not online yet. Check what its screen says.'),
      ),
    );
  }

  /// Asks once, after a frame was set up, if there is a PhotoFrame server.
  Future<void> _askAboutServer() async {
    final server = context.read<ServerProvider?>();
    if (server == null || !await server.shouldAsk()) return;
    // Next time, if something else is open by now
    if (!mounted || ModalRoute.of(context)?.isCurrent == false) return;
    await server.asked();
    if (!mounted) return;
    final connect = await showDialog<bool>(
      context: context,
      builder: (_) => const ServerQuestionDialog(),
    );
    if (connect == true && mounted) await _openServer();
  }

  Future<void> _openServer() => Navigator.push(
    context,
    MaterialPageRoute<void>(builder: (_) => const ServerScreen()),
  );

  Future<void> _loadSavedDevices() async {
    final devices = await SavedDevices.load();
    final prefs = await SharedPreferences.getInstance();
    if (mounted) {
      _targets.clear();
      for (final device in devices) {
        final target = SavedDevices.wakeTarget(prefs, device);
        if (target != null) _targets[device] = target;
      }
      setState(() => _savedDevices = devices);
      _discovery.startOnlineCheck(devices);
    }
  }

  /// Opens a saved frame, waking it first if it sleeps and has a radio.
  Future<void> _open(Device device) async {
    final target = _targets[device];
    _Attempt? first;
    if (target != null) {
      if (!await _endLooking() || !mounted) return;
      final provider = context.read<DeviceProvider>();
      final server = context.read<ServerProvider?>();
      await server?.ready;
      if (!mounted) return;
      var closed = false;
      final awake = await showDialog<bool>(
        context: context,
        barrierDismissible: false,
        builder: (_) => BluetoothWakeDialog(
          device: device,
          target: target,
          wakeByServer: serverWakeFor(server, device, target),
          isReachable: () => _discovery.isReachable(device),
          onWoken: (id) async {
            // The configured address needs no remembering
            // The saved one, which an earlier pick in this dialog replaced
            final saved = _targets[device] ?? target;
            if (id == saved.localId || id == saved.mac) return;
            await SavedDevices.rememberModule(device, saved, id);
            if (mounted) await _loadSavedDevices();
          },
          connect: () async {
            first = await _connectWoken(provider, device, () => closed);
            return first != null;
          },
        ),
      );
      closed = true;
      if (awake != true || !mounted) {
        provider.disconnect();
        return;
      }
    }
    await _connectToDevice(device, first: first);
  }

  /// Connects to a frame that has just started. It may miss requests while its
  /// network settles, so one without an answer is sent again for a while. Null
  /// when none was answered. A refusal is an answer.
  Future<_Attempt?> _connectWoken(
    DeviceProvider provider,
    Device device,
    bool Function() closed,
  ) async {
    const tries = 4;
    for (var i = 1; !closed(); i++) {
      try {
        return (info: await provider.connectToDevice(device), error: null);
      } on ApiException catch (e) {
        return (info: null, error: e);
      } on WrongHotspotFrameException catch (e) {
        return (info: null, error: e);
      } catch (e) {
        if (closed()) break;
        // Its hotspot can't be joined: the caller offers a scan
        if (provider.hotspotJoinFailed) return (info: null, error: e);
        if (i == tries) {
          provider.disconnect();
          break;
        }
        await Future<void>.delayed(const Duration(seconds: 1));
      }
    }
    return null;
  }

  Future<void> _startScan() async {
    try {
      await _discovery.startDiscovery();
    } catch (e) {
      debugPrint('Discovery error: $e');
    }
  }

  /// [first] is an attempt already made.
  Future<void> _connectToDevice(Device device, {_Attempt? first}) async {
    // A frame may require a password on its own HTTP API
    // (esp32-photoframe #130). We only learn that from the 401, so connect,
    // and ask for the password when the frame demands one -- also when a
    // saved frame has had a password set (or changed) since it was added.
    var candidate = device;
    while (true) {
      if (!mounted) return;
      final made = first;
      first = null;
      if (made == null) _showConnectingDialog();

      final provider = context.read<DeviceProvider>();
      // Resolves the host and sends one request with the password. The
      // provider sends nothing else until that is answered, so a wrong
      // password costs one refusal, and the frame's lockout (after five of
      // them) is not spent on a single typo.
      SystemInfo sysInfo;
      try {
        if (made?.error case final error?) throw error;
        sysInfo = made?.info ?? await provider.connectToDevice(candidate);
      } catch (e) {
        if (!mounted) return;
        if (made == null) Navigator.pop(context); // dismiss spinner
        if (e is ApiException && e.isUnauthorized) {
          final password = await _promptForPassword(
            candidate,
            rejected: candidate.password.isNotEmpty,
          );
          if (password == null || password.isEmpty) {
            provider.disconnect();
            return;
          }
          candidate = candidate.copyWith(password: password);
          continue;
        }
        if (e is WrongHotspotFrameException) {
          provider.disconnect();
          ScaffoldMessenger.of(
            context,
          ).showSnackBar(SnackBar(content: Text('$e')));
          return;
        }
        // Nothing to hold on to: with no screen watching it, a connection
        // kept here would only keep the frame awake. Tapping again retries.
        final rejoin = candidate.isHotspot && provider.hotspotJoinFailed;
        provider.disconnect();
        if (rejoin && !(e is ApiException && e.isRateLimited)) {
          final updated = await _rescanHotspot(candidate);
          if (updated == null) return;
          candidate = updated;
          continue;
        }
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              // A lockout is the frame refusing this phone for a while after
              // wrong passwords. It is up; "offline" would send the owner
              // chasing the network instead of waiting.
              e is ApiException && e.isRateLimited
                  ? '${describeLockout(e.retryAfter)} Wait, then try again.'
                  // A hotspot frame is asleep but for a few minutes after
                  // its button wakes it
                  : candidate.isHotspot
                  ? 'Frame not reachable. Wake it with its button, then try '
                        'again.'
                  : 'Device is offline or unreachable',
            ),
          ),
        );
        return;
      }

      if (!mounted) return;
      if (made == null) Navigator.pop(context); // dismiss spinner
      // Save with original host (mDNS name), not resolved IP, and the
      // hotspot a hotspot frame is joined by
      // As the provider holds it: a hotspot frame saved without its hotspot
      // (set up from an iPhone) has learned it from its id
      final connected = provider.device ?? candidate;
      // The unnamed entry opened is this frame, now under its hotspot (from
      // its id, or a QR code scanned meanwhile)
      if (connected != device) await SavedDevices.removeDevice(device);
      await SavedDevices.addDevice(
        connected.copyWith(
          name: sysInfo.deviceName.isNotEmpty
              ? sysInfo.deviceName
              : connected.name,
          id: sysInfo.deviceId.isEmpty ? null : sysInfo.deviceId,
        ),
      );
      if (!mounted) return;
      context.go('/gallery');
      return;
    }
  }

  // The app couldn't join a hotspot frame: asleep, or its hotspot password
  // changed (switched again from the web UI, or another phone). Its screen
  // shows the new one as a QR code, which updates the saved frame.
  Future<Device?> _rescanHotspot(Device device) async {
    final scan = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text("Couldn't join the frame's hotspot"),
        content: const Text(
          'Wake the frame with its button and try again. If it is awake and '
          'shows a QR code, its hotspot password has changed: scan the code '
          'to update it.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text('Scan QR code'),
          ),
        ],
      ),
    );
    if (scan != true || !mounted) return null;
    final name = device.hotspotSsid.isEmpty ? device.name : device.hotspotSsid;
    final qr = await Navigator.of(context).push<WifiQr>(
      MaterialPageRoute(builder: (_) => WifiQrScanScreen(hotspotName: name)),
    );
    if (qr == null || !mounted) return null;
    if (device.hotspotSsid.isNotEmpty && qr.ssid != device.hotspotSsid) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            'That QR code is for "${qr.ssid}", not "${device.hotspotSsid}".',
          ),
        ),
      );
      return null;
    }
    // Saved once the frame answers
    return Device(
      name: device.name,
      host: device.host,
      port: device.port,
      password: device.password,
      hotspotSsid: qr.ssid,
      hotspotPassword: qr.password,
    );
  }

  void _showConnectingDialog() {
    showDialog(
      context: context,
      barrierDismissible: false,
      builder: (_) =>
          const PopScope(canPop: false, child: BusyCard(text: 'Connecting…')),
    );
  }

  /// Asks for the frame's HTTP API password. Returns null when cancelled. The
  /// field is write-only: the frame never reports the password back, so there
  /// is nothing to prefill even when one is already stored. [rejected] says
  /// the frame refused the one just sent, saved or typed.
  Future<String?> _promptForPassword(Device device, {required bool rejected}) {
    // No controller: nothing to prefill, and the field's own state lasts
    // exactly as long as the dialog. A controller made here would have to be
    // disposed after showDialog returns, while the dialog is still animating
    // out and may rebuild the field with it.
    var password = '';
    return showDialog<String>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Password Required'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              rejected
                  ? '${device.name} rejected the password. Enter the '
                        "password set on the frame's own web interface."
                  : '${device.name} is password-protected. Enter the password '
                        "set on the frame's own web interface.",
            ),
            const SizedBox(height: 16),
            TextField(
              autofocus: true,
              obscureText: true,
              decoration: const InputDecoration(
                labelText: 'Frame password',
                border: OutlineInputBorder(),
              ),
              onChanged: (v) => password = v,
              onSubmitted: (v) => Navigator.pop(context, v),
            ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, password),
            child: const Text('Connect'),
          ),
        ],
      ),
    );
  }

  void _connectManual(String host) {
    if (host.isEmpty) return;
    // Reuse the password already saved for this host, so reaching a known
    // frame by typing its address does not mean typing its password too.
    // Not so for the address all hotspot frames share.
    final saved = host == kHotspotHost
        ? -1
        : _savedDevices.indexWhere((d) => d.host == host);
    if (saved >= 0 && _targets.containsKey(_savedDevices[saved])) {
      _open(_savedDevices[saved]);
      return;
    }
    _connectToDevice(
      Device(
        name: host,
        host: host,
        password: saved >= 0 ? _savedDevices[saved].password : '',
      ),
    );
  }

  void _showManualConnectDialog() {
    final controller = TextEditingController();
    showDialog(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Manual Connection'),
        content: TextField(
          controller: controller,
          autofocus: true,
          decoration: const InputDecoration(
            hintText: 'IP address or hostname',
            border: OutlineInputBorder(),
          ),
          onSubmitted: (v) {
            Navigator.pop(context);
            _connectManual(v.trim());
          },
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () {
              Navigator.pop(context);
              _connectManual(controller.text.trim());
            },
            child: const Text('Connect'),
          ),
        ],
      ),
    );
  }

  Future<void> _removeSavedDevice(Device device) async {
    await SavedDevices.removeDevice(device);
    await _loadSavedDevices();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    if (!_stopLooking.isCompleted) _stopLooking.complete();
    _sub?.cancel();
    _onlineSub?.cancel();
    _discovery.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: const Text('ESP32 PhotoFrame'),
        actions: [
          if (context.watch<ServerProvider?>() case final server?)
            IconButton(
              icon: Badge(
                isLabelVisible: server.needsSignIn,
                child: const Icon(Icons.dns_outlined),
              ),
              tooltip: 'PhotoFrame server',
              onPressed: _openServer,
            ),
          IconButton(
            icon: const Icon(Icons.add_circle_outline),
            tooltip: 'Set up new device',
            onPressed: () async {
              if (!await _endLooking() || !context.mounted) return;
              await Navigator.push(
                context,
                MaterialPageRoute(
                  builder: (_) => ProvisioningScreen(onConfigured: _awaitFrame),
                ),
              );
              if (!mounted) return;
              // Setup may have saved a frame (a standalone hotspot one)
              _loadSavedDevices();
              _searchAgain();
              _lookForRadios();
            },
          ),
        ],
      ),
      body: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            // Saved devices
            if (_savedDevices.isNotEmpty || _starting != null) ...[
              Text('Devices', style: Theme.of(context).textTheme.titleMedium),
              const SizedBox(height: 8),
              ...List.generate(_savedDevices.length, (index) {
                final device = _savedDevices[index];
                final isOnline = _onlineHosts.contains(device.onlineKey);
                final canWake = _targets.containsKey(device);
                final address = device.hotspotSsid.isEmpty
                    ? device.host
                    : device.hotspotSsid;
                final primary = Theme.of(context).colorScheme.primary;
                return ListTile(
                  leading: Icon(
                    isOnline
                        ? Icons.wifi
                        : canWake
                        ? Icons.bluetooth
                        : Icons.wifi_off,
                    color: isOnline
                        ? Colors.green
                        : canWake
                        ? primary
                        : null,
                  ),
                  title: Text(device.name),
                  subtitle: canWake && !isOnline
                      ? Text.rich(
                          TextSpan(
                            text: '$address\n',
                            children: [
                              TextSpan(
                                text: 'Asleep · Tap to wake',
                                style: TextStyle(color: primary),
                              ),
                            ],
                          ),
                        )
                      : Text(address),
                  trailing: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      if (device.canJoinHotspot)
                        IconButton(
                          icon: const Icon(Icons.qr_code),
                          tooltip: 'Show hotspot details',
                          onPressed: () => showDialog<void>(
                            context: context,
                            builder: (_) => HotspotJoinDialog(
                              ssid: device.hotspotSsid,
                              password: device.hotspotPassword,
                            ),
                          ),
                        ),
                      if (canWake && isOnline)
                        const Tooltip(
                          message: 'Can be woken over Bluetooth',
                          child: Icon(Icons.bluetooth, size: 18),
                        ),
                      IconButton(
                        icon: const Icon(Icons.close, size: 18),
                        onPressed: () => _removeSavedDevice(device),
                        tooltip: 'Remove',
                      ),
                    ],
                  ),
                  onTap: () => _open(device),
                );
              }),
              if (_starting case final starting?)
                ListTile(
                  leading: const SizedBox.square(
                    dimension: 24,
                    child: CircularProgressIndicator(strokeWidth: 3),
                  ),
                  title: Text(starting),
                  subtitle: const Text('Starting up and joining your WiFi…'),
                ),
              const Divider(),
              const SizedBox(height: 8),
            ],

            // Discovered devices
            Row(
              children: [
                Expanded(
                  child: Text(
                    'Discovered Devices',
                    style: Theme.of(context).textTheme.titleMedium,
                  ),
                ),
                IconButton(
                  icon: const Icon(Icons.bluetooth_searching),
                  tooltip: 'Look for sleeping frames',
                  onPressed: _looking == null
                      ? () => _lookForRadios(asked: true)
                      : null,
                ),
              ],
            ),
            Expanded(
              child: () {
                // Filter out devices already in saved list
                final savedHosts = _savedDevices.map((d) => d.host).toSet();
                // Hotspot frames share one address: told apart by their
                // hotspot
                final filtered = _discoveredDevices
                    .where(
                      (d) => d.isHotspot
                          ? !_savedDevices.contains(d)
                          : !savedHosts.contains(d.host),
                    )
                    .toList();
                final asleep = _radios.keys
                    .where(
                      (name) =>
                          !_knownRadio(name) &&
                          !_discoveredDevices.any((d) => _radioOf(d) == name),
                    )
                    .toList();
                return filtered.isEmpty && asleep.isEmpty
                    ? Center(
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Text(
                              'No new devices found.',
                              textAlign: TextAlign.center,
                              style: Theme.of(context).textTheme.bodyMedium
                                  ?.copyWith(
                                    color: Theme.of(
                                      context,
                                    ).colorScheme.onSurfaceVariant,
                                  ),
                            ),
                            const SizedBox(height: 8),
                            TextButton(
                              onPressed: _showManualConnectDialog,
                              child: const Text('Enter IP address manually'),
                            ),
                          ],
                        ),
                      )
                    : ListView.builder(
                        itemCount: filtered.length + asleep.length,
                        itemBuilder: (context, index) {
                          if (index >= filtered.length) {
                            final name = asleep[index - filtered.length];
                            return ListTile(
                              leading: const Icon(Icons.bluetooth),
                              title: Text(name),
                              subtitle: const Text('Asleep · Tap to wake'),
                              trailing: const Icon(Icons.chevron_right),
                              onTap: () => _openRadio(name),
                            );
                          }
                          final device = filtered[index];
                          return ListTile(
                            leading: const Icon(Icons.image),
                            title: Text(device.name),
                            subtitle: Text('${device.host}:${device.port}'),
                            trailing: const Icon(Icons.chevron_right),
                            // Listed until the search starts over, so it may
                            // have gone to sleep
                            onTap: () => switch (_radioOf(device)) {
                              final radio? => _openRadio(radio),
                              null => _connectToDevice(device),
                            },
                          );
                        },
                      );
              }(),
            ),
          ],
        ),
      ),
    );
  }
}
