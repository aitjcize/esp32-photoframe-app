import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:http/http.dart' as http;
import 'package:wifi_iot/wifi_iot.dart';
import 'package:wifi_scan/wifi_scan.dart';

import '../models/device.dart';
import '../services/bluetooth_setup.dart';
import '../services/bluetooth_wake.dart';
import '../services/hotspot_wifi.dart';
import '../services/phone_timezone.dart';
import '../services/saved_devices.dart';
import '../services/wifi_save.dart';
import '../services/wifi_binding.dart';
import '../services/wifi_qr.dart';
import '../widgets/page_scaffold.dart';
import 'hotspot_join_dialog.dart';
import 'wifi_qr_scan_screen.dart';

/// WiFi provisioning flow for new ESP32 PhotoFrame devices.
///
/// Prefer Bluetooth for a matching setup QR. Hotspot setup remains
/// available via Android WiFi scanning and iOS manual joining.
class ProvisioningScreen extends StatefulWidget {
  const ProvisioningScreen({
    super.key,
    this.onConfigured,
    @visibleForTesting this.isIOS,
    @visibleForTesting this.bluetooth = BluetoothSetup.new,
    @visibleForTesting this.wifiBinding,
  });

  /// Called when a frame has its WiFi settings and restarts to join, with its
  /// name and the name of its setup hotspot (empty when unknown).
  final void Function(String name, String setupSsid)? onConfigured;

  /// Runs the iOS (true) or Android (false) flow regardless of the platform
  /// the test runs on. Null follows the platform.
  final bool? isIOS;
  final BluetoothSetup Function()? bluetooth;

  /// The app's WiFi binding, shared with the device list's discovery
  final WifiBinding? wifiBinding;

  @override
  State<ProvisioningScreen> createState() => _ProvisioningScreenState();
}

enum _ProvisionStep {
  scanning,
  waitingForManualConnect,
  connecting,
  configuring,
  saving,
  done,
  error,
}

class _ProvisioningScreenState extends State<ProvisioningScreen>
    with WidgetsBindingObserver {
  _ProvisionStep _step = _ProvisionStep.scanning;
  String _statusMessage = '';
  String? _errorMessage;

  List<SetupFrame> _frames = [];
  BluetoothSetup? _bluetooth;
  bool _viaBle = false;
  bool _canJoin = true;
  // Bluetooth found nothing, and iOS can't look for hotspots
  bool _noneNearby = false;
  bool _wifiOnly = false;

  // Step 3: WiFi networks from device, or the frame's own hotspot instead
  // (esp32-photoframe #90)
  bool _hotspotMode = false;
  // The setup QR names the hotspot on Android and during Bluetooth setup.
  String? _hotspotSsid;
  String? _hotspotPassword;
  // The built-in radio that woke this frame, by this phone's ID for it
  String? _radioId;
  List<dynamic> _wifiNetworks = [];
  String? _selectedSsid;
  final _configScroll = ScrollController();
  final _passwordController = TextEditingController();
  final _deviceNameController = TextEditingController(text: 'PhotoFrame');
  bool _obscurePassword = true;

  /// The phone's, for a frame still on the default time zone
  String? _timezone;

  // Advanced network settings (#43), collapsed by default.
  bool _showAdvanced = false;
  String _ipMode = 'dhcp';
  final _staticIpController = TextEditingController();
  final _staticNetmaskController = TextEditingController(text: '255.255.255.0');
  final _staticGatewayController = TextEditingController();
  final _dnsServerController = TextEditingController();

  bool get _isIOS => widget.isIOS ?? Platform.isIOS;
  // Held through the shared binding: discovery's probe, running under this
  // screen, would otherwise unbind it mid-setup
  WifiBinding get _wifiBinding => widget.wifiBinding ?? WifiBinding.shared;
  // Whether the frame can be set up as a standalone hotspot (its setup info
  // has a wifi_mode)
  bool _supportsHotspot = false;
  bool _joinedFrame = false;
  String? _joinedSsid;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _startProvisioning();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    unawaited(_bluetooth?.close());
    _wifiBinding.release(this);
    // The setup connection, so the phone returns to its saved networks
    unawaited(_leaveSetupNetwork());
    _configScroll.dispose();
    _passwordController.dispose();
    _deviceNameController.dispose();
    _staticIpController.dispose();
    _staticNetmaskController.dispose();
    _staticGatewayController.dispose();
    _dnsServerController.dispose();
    super.dispose();
  }

  Future<void> _leaveSetupNetwork() async {
    if (_isIOS || !_joinedFrame) return;
    _joinedFrame = false;
    await leaveFrameNetwork(_joinedSsid);
  }

  // Detect when user returns from Settings (iOS)
  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed &&
        _step == _ProvisionStep.waitingForManualConnect) {
      _checkIfConnectedToPhotoFrame();
    }
  }

  Future<void> _startProvisioning({bool wifiOnly = false}) async {
    setState(() {
      _step = _ProvisionStep.scanning;
      _statusMessage = 'Looking for frames to set up…';
      _frames = [];
      _viaBle = false;
      _canJoin = true;
      _noneNearby = false;
      _wifiOnly = wifiOnly;
      _hotspotMode = false;
      _hotspotSsid = _hotspotPassword = _selectedSsid = null;
      _passwordController.clear();
    });
    if (_bluetooth != null) await _bluetooth!.close();
    if (!mounted) return;
    _bluetooth = null;
    final found = <SetupFrame>[];
    if (!wifiOnly && widget.bluetooth != null) {
      final bluetooth = _bluetooth = widget.bluetooth!();
      try {
        found.addAll(await bluetooth.scan());
      } catch (_) {
        // Bluetooth may be disabled or the user may prefer WiFi only.
      }
      if (!mounted) return;
    }
    if (_isIOS && found.isEmpty) {
      if (wifiOnly || widget.bluetooth == null) return _startIOSFlow();
      setState(() {
        _step = _ProvisionStep.error;
        _noneNearby = true;
        _errorMessage =
            'No PhotoFrame found over Bluetooth.\n\n'
            'Make sure the frame shows its setup screen and is close, and '
            'that Bluetooth is on and allowed for ESP Frame.\n\n'
            'Frames with older firmware are set up over their WiFi hotspot '
            'instead.';
      });
      return;
    }
    // Request permissions sequentially. Either radio is enough for setup.
    if (!_isIOS) {
      try {
        final scanner = WiFiScan.instance;
        if (await scanner.canStartScan() != CanStartScan.yes) {
          throw StateError('WiFi scan unavailable');
        }
        if (!mounted) return;
        await scanner.startScan();
        await Future.delayed(const Duration(seconds: 3));
        if (!mounted) return;
        for (final ap in await scanner.getScannedResults()) {
          if (ap.ssid.startsWith('PhotoFrame - ')) {
            found.add(SetupFrame(ap.ssid, ap.level));
          }
        }
      } catch (_) {
        _canJoin = false;
        if (mounted && found.isEmpty) {
          setState(() {
            _step = _ProvisionStep.error;
            _errorMessage =
                'Cannot start WiFi scan. Please enable WiFi and location services.';
          });
          return;
        }
      }
    }
    if (!mounted) return;
    setState(() {
      _frames = SetupFrame.merge(found);
      if (_frames.isEmpty) {
        _step = _ProvisionStep.error;
        _errorMessage =
            'No PhotoFrame setup hotspots or Bluetooth devices found.\n\n'
            'Make sure your PhotoFrame is in setup mode '
            '(not yet configured or factory reset).';
      } else {
        _statusMessage = _frames.length == 1
            ? 'Found a frame'
            : 'Found ${_frames.length} frames';
      }
    });
  }

  static String _signal(int? dBm) => dBm == null
      ? 'Signal unknown'
      : dBm >= -60
      ? 'Strong signal'
      : dBm >= -70
      ? 'Fair signal'
      : 'Weak signal';

  Widget _wifiInstead() => TextButton.icon(
    onPressed: () => _startProvisioning(wifiOnly: true),
    icon: const Icon(Icons.wifi),
    label: const Text('Use WiFi hotspot instead'),
  );

  Widget _hotspotDetails() => TextButton.icon(
    icon: const Icon(Icons.qr_code),
    label: const Text('Show hotspot details'),
    onPressed: () => showDialog<void>(
      context: context,
      builder: (_) =>
          HotspotJoinDialog(ssid: _hotspotSsid!, password: _hotspotPassword!),
    ),
  );

  static const _joinHelp =
      'To open this hotspot in ESP Frame, enable WiFi and location services and allow location access for ESP Frame.';

  /// [error] is null once the settings were sent: whether they arrived is
  /// then unknown.
  void _bleError([Object? error, bool connected = true]) {
    if (error != null) debugPrint('Bluetooth setup failed: $error');
    unawaited(_bluetooth?.close());
    if (!mounted) return;
    setState(() {
      _step = _ProvisionStep.error;
      _errorMessage = error is WakeException
          ? error.message
          : !connected
          ? 'Could not connect to the frame over Bluetooth, so nothing was '
                'changed. Move closer and try again.\n\n'
                'Details: $error'
          : error != null
          ? 'Lost the Bluetooth connection to the frame, so nothing was changed. '
                'If its setup screen is still showing, stay close and try again.\n\n'
                'Details: $error'
          : _hotspotMode
          ? 'Bluetooth setup could not be confirmed. If the frame restarted, use the hotspot details below to join it before retrying.'
          : 'Bluetooth setup could not be confirmed. Check the frame before retrying or use its WiFi hotspot.';
    });
  }

  // === iOS Flow ===

  void _startIOSFlow() {
    setState(() {
      _step = _ProvisionStep.waitingForManualConnect;
      _statusMessage = 'Connect to your PhotoFrame\'s WiFi hotspot';
    });
  }

  Future<void> _checkIfConnectedToPhotoFrame() async {
    setState(() {
      _statusMessage = 'Checking the connection…';
    });

    // Try to reach the device at the AP address
    try {
      final response = await http
          .get(Uri.parse('http://192.168.4.1/api/keep_alive'))
          .timeout(const Duration(seconds: 3));

      if (response.statusCode == 200) {
        // Connected to PhotoFrame!
        await _fetchWifiNetworks();
      } else if (await _addIfHotspotFrame()) {
        // A frame already in hotspot mode: its API has no GET keep-alive
      } else {
        if (mounted) {
          setState(() {
            _statusMessage = 'Connect to your PhotoFrame\'s WiFi hotspot';
          });
          ScaffoldMessenger.of(context).showSnackBar(
            const SnackBar(
              content: Text('Not connected to a PhotoFrame hotspot yet'),
            ),
          );
        }
      }
    } catch (_) {
      if (await _addIfHotspotFrame()) return;
      if (mounted) {
        setState(() {
          _statusMessage = 'Connect to your PhotoFrame\'s WiFi hotspot';
        });
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text('Not connected to a PhotoFrame hotspot yet'),
          ),
        );
      }
    }
  }

  // Only the on-screen QR authorizes setup, never an advertised name.
  Future<void> _connect(SetupFrame hotspot) async {
    String? password;
    final qr = await Navigator.of(context).push<WifiQr>(
      MaterialPageRoute(
        builder: (_) => WifiQrScanScreen(
          hotspotName: hotspot.ssid,
          viaBluetooth: hotspot.bleId != null || hotspot.wakeId != null,
        ),
      ),
    );
    if (qr == null || !mounted) return;
    if (qr.ssid != hotspot.ssid) {
      setState(() {
        _step = _ProvisionStep.error;
        _errorMessage =
            'That QR code is for "${qr.ssid}", not "${hotspot.ssid}".\n\n'
            'Scan the QR code on the screen of the frame you picked.';
      });
      return;
    }
    if (qr.type.toLowerCase() != 'nopass') password = qr.password;
    _hotspotSsid = hotspot.ssid;
    _radioId = hotspot.wakeId == hotspot.bleId ? null : hotspot.wakeId;
    _hotspotPassword = password;

    setState(() {
      _step = _ProvisionStep.connecting;
      _statusMessage = 'Connecting to ${hotspot.ssid}…';
    });

    if (hotspot.bleId != null || hotspot.wakeId != null) {
      _viaBle = true;
      var connected = false;
      try {
        await _bluetooth!.connect(
          hotspot,
          qr,
          onWake: () {
            if (!mounted) return;
            setState(
              () => _statusMessage =
                  'Waking the frame. This can take up to a minute…',
            );
          },
        );
        connected = true;
        if (mounted) await _fetchWifiNetworks();
      } catch (e) {
        _bleError(e, connected);
      }
      return;
    }

    try {
      final connected = await WiFiForIoTPlugin.connect(
        hotspot.ssid,
        password: password,
        security: password == null ? NetworkSecurity.NONE : NetworkSecurity.WPA,
        joinOnce: true,
        withInternet: false,
      );

      if (!connected) {
        if (mounted) {
          setState(() {
            _step = _ProvisionStep.error;
            _errorMessage = 'Failed to connect to ${hotspot.ssid}';
          });
        }
        return;
      }
      _joinedFrame = true;
      _joinedSsid = hotspot.ssid;

      await Future.delayed(const Duration(seconds: 3));
      // Setup closed meanwhile: dispose() already let go
      if (!mounted) return;
      await _wifiBinding.hold(this);
      await _fetchWifiNetworks();
    } catch (e) {
      if (mounted) {
        setState(() {
          _step = _ProvisionStep.error;
          _errorMessage = 'Connection error: $e';
        });
      }
    }
  }

  // Start from the frame's current name and network settings: Wi-Fi setup
  // reopened with the wake key keeps them unless they are changed here.
  // Firmware without /api/provision/info keeps the defaults.
  Future<void> _loadCurrentSettings() async {
    // Each frame starts from the defaults: whatever an earlier attempt
    // loaded belongs to another frame
    setState(() {
      // On iOS only the frame names its hotspot (Android's comes from the
      // QR code just scanned)
      if (_isIOS && !_viaBle) _hotspotSsid = null;
      _supportsHotspot = false;
      _hotspotMode = false;
      _deviceNameController.text = 'PhotoFrame';
      _ipMode = 'dhcp';
      _staticIpController.clear();
      _staticNetmaskController.text = '255.255.255.0';
      _staticGatewayController.clear();
      _dnsServerController.clear();
      _showAdvanced = false;
      _timezone = null;
    });
    try {
      final json = await _read('info', '/api/provision/info', 3);
      if (!mounted) return;
      final info = jsonDecode(json) as Map<String, dynamic>;
      if (_viaBle && info['hotspot_ssid'] != _hotspotSsid) {
        throw const FormatException('Wrong frame');
      }
      // Older firmware reports none and takes none
      if (info['timezone'] == 'UTC0') _timezone = await phoneTimezoneRule();
      if (!mounted) return;
      setState(() {
        final name = info['device_name'] as String? ?? '';
        if (name.isNotEmpty) _deviceNameController.text = name;
        // Firmware that knows the standalone hotspot says which mode it is in
        _supportsHotspot = info.containsKey('wifi_mode');
        // An iPhone joins by hand, so only the frame can name its hotspot
        final ssid = info['hotspot_ssid'] as String? ?? '';
        if (ssid.isNotEmpty) _hotspotSsid ??= ssid;
        // Every field from this frame, DHCP included: a retry with another
        // frame must not send it the first one's static address
        final isStatic = info['ip_mode'] == 'static';
        _ipMode = isStatic ? 'static' : 'dhcp';
        _staticIpController.text = isStatic
            ? info['static_ip'] as String? ?? ''
            : '';
        _staticNetmaskController.text = isStatic
            ? info['static_netmask'] as String? ?? '255.255.255.0'
            : '255.255.255.0';
        _staticGatewayController.text = isStatic
            ? info['static_gateway'] as String? ?? ''
            : '';
        _dnsServerController.text = info['dns_server'] as String? ?? '';
        _showAdvanced =
            _ipMode == 'static' || _dnsServerController.text.isNotEmpty;
      });
    } catch (_) {
      if (_viaBle) rethrow;
      // Older HTTP firmware may lack this endpoint.
    }
  }

  Future<String> _read(String command, String path, int seconds) async {
    if (_viaBle) return _bluetooth!.request(command);
    final response = await http
        .get(Uri.parse('http://$kHotspotHost$path'))
        .timeout(Duration(seconds: seconds));
    if (response.statusCode != 200) {
      throw Exception('HTTP ${response.statusCode}');
    }
    return response.body;
  }

  Future<void> _fetchWifiNetworks() async {
    setState(() {
      _step = _ProvisionStep.connecting;
      _statusMessage = 'Looking for WiFi networks…';
    });
    try {
      if (!_viaBle && await _addIfHotspotFrame()) return;
      if (!mounted) return;
      await _loadCurrentSettings();
      if (!mounted) return;
      final networks =
          jsonDecode(await _read('scan', '/api/wifi/scan', 25))
              as List<dynamic>;
      networks.sort(
        (a, b) =>
            (b['rssi'] as int? ?? -100).compareTo(a['rssi'] as int? ?? -100),
      );

      if (mounted) {
        setState(() {
          _wifiNetworks = networks;
          _step = _ProvisionStep.configuring;
          _statusMessage = 'Choose your WiFi network';
        });
      }
    } catch (e) {
      if (_viaBle) return _bleError(e);
      if (mounted) {
        setState(() {
          _step = _ProvisionStep.error;
          _errorMessage = 'Failed to fetch WiFi networks from the frame: $e';
        });
      }
    }
  }

  // A frame already in standalone hotspot mode makes the same hotspot as
  // setup, and shows its join QR code when its password is new; it serves its
  // web UI, not setup (whose captive portal answers anything else with its
  // page). Joined like this, it is added as it is.
  Future<bool> _addIfHotspotFrame() async {
    String? name;
    String deviceId = '';
    try {
      final response = await http
          .get(Uri.parse('http://$kHotspotHost/api/system-info'))
          .timeout(const Duration(seconds: 3));
      if (response.statusCode == 401 &&
          response.body.contains('authentication required')) {
        name = 'PhotoFrame'; // its password hides the name
      } else if (response.statusCode == 200) {
        final info = jsonDecode(response.body);
        if (info is! Map || info['device_id'] == null) return false;
        deviceId = '${info['device_id']}';
        name = info['device_name'] as String? ?? 'PhotoFrame';
      } else {
        return false;
      }
    } catch (_) {
      return false; // the setup page, or nothing
    }
    // Its own id first: what an earlier attempt learned may be another frame's
    final fromId = hotspotSsidFor(deviceId);
    final ssid = fromId.isNotEmpty
        ? fromId
        : (_isIOS ? '' : _hotspotSsid ?? '');
    final found = Device(
      name: name.isEmpty ? 'PhotoFrame' : name,
      host: kHotspotHost,
      hotspotSsid: ssid,
      hotspotPassword: _hotspotPassword ?? '',
    );
    // Already saved: its API password stays (the probe sent none)
    final saved = (await SavedDevices.load()).where((d) => d == found);
    await SavedDevices.addDevice(
      found.copyWith(password: saved.isEmpty ? '' : saved.first.password),
    );
    if (!mounted) return true;
    setState(() {
      _step = _ProvisionStep.done;
      _statusMessage =
          'This frame is already in hotspot mode.\n\n'
          'It was added to your frames: open it there.';
    });
    return true;
  }

  Future<void> _rememberRadio() async {
    final id = _radioId;
    if (id != null) await SavedDevices.rememberSetupRadio(_hotspotSsid!, id);
  }

  Future<bool> _save(Map<String, String> fields) async {
    if (_viaBle) {
      try {
        final reply = await _bluetooth!.request(
          'save:${Uri(queryParameters: fields).query}',
        );
        if (reply == 'ok') await _rememberRadio();
        return reply == 'ok';
      } on SetupReplyLost {
        await _rememberRadio();
        rethrow;
      } finally {
        await _bluetooth!.close();
      }
    }
    final response = await http
        .post(
          Uri.parse('http://$kHotspotHost/save'),
          headers: {'Content-Type': 'application/x-www-form-urlencoded'},
          body: fields,
        )
        .timeout(const Duration(seconds: 20));
    if (fields['mode'] == 'hotspot' && response.statusCode != 200) {
      throw Exception('the frame answered ${response.statusCode}');
    }
    return response.statusCode == 200 &&
        (fields['mode'] == 'hotspot' ||
            response.body.toLowerCase().contains('success'));
  }

  // Null goes back to the list. A password belongs to the network it was
  // typed for.
  void _chooseNetwork(String? ssid) {
    setState(() {
      _selectedSsid = ssid;
      _passwordController.clear();
    });
    if (_configScroll.hasClients) _configScroll.jumpTo(0);
  }

  void _configured() => widget.onConfigured?.call(
    _deviceNameController.text.trim(),
    _hotspotSsid ?? '',
  );

  Future<void> _submitCredentials() async {
    if (_selectedSsid == null || _selectedSsid!.isEmpty) return;

    setState(() {
      _step = _ProvisionStep.saving;
      _statusMessage = 'Sending the settings to the frame…';
    });

    try {
      final saved = await _save({
        'ssid': _selectedSsid!,
        'password': _passwordController.text,
        // Blank keeps the frame's current name (older firmware falls
        // back to "PhotoFrame")
        'deviceName': _deviceNameController.text.trim(),
        // Advanced network settings (#43); the firmware falls back to
        // DHCP unless ipMode is exactly "static". Older firmware
        // ignores the extra fields.
        'ipMode': _ipMode,
        if (_ipMode == 'static') ...{
          'staticIp': _staticIpController.text.trim(),
          'staticNetmask': _staticNetmaskController.text.trim(),
          'staticGateway': _staticGatewayController.text.trim(),
        },
        'dnsServer': _dnsServerController.text.trim(),
        'timezone': ?_timezone,
      });

      if (!_isIOS && !_viaBle) {
        await _wifiBinding.release(this);
      }

      if (!mounted) return;

      if (saved) {
        // The frame is looked for on the home network from here
        await _leaveSetupNetwork();
        if (!mounted) return;
        _configured();
        setState(() {
          _step = _ProvisionStep.done;
          _statusMessage =
              'The frame was configured successfully!\n\n'
              'The frame will restart and connect to your WiFi network. '
              'It appears among your frames once it is online.';
        });
      } else {
        setState(() {
          _step = _ProvisionStep.error;
          _errorMessage =
              'The frame answered with an error. '
              'Please check the credentials and try again.';
        });
      }
    } catch (e) {
      debugPrint('Setup save: $e');
      // Joining WiFi can take a frame's one radio from Bluetooth, and it then
      // restarts: with the settings sent, look for it on the network
      if (_viaBle && e is! SetupReplyLost) return _bleError();
      if (!_isIOS && !_viaBle) {
        await _wifiBinding.release(this);
        await _leaveSetupNetwork();
      }

      if (mounted) {
        _configured();
        setState(() {
          _step = _ProvisionStep.done;
          _statusMessage =
              'Credentials sent!\n\n'
              'The frame should restart and connect to your WiFi network. '
              'It appears among your frames once it is online.';
        });
      }
    }
  }

  // The frame keeps its hotspot and joins no network: nothing to test. It is
  // saved at the hotspot's address, where it will be.
  Future<void> _useHotspot() async {
    final name = _deviceNameController.text.trim();
    setState(() {
      _step = _ProvisionStep.saving;
      _statusMessage = 'Sending the settings to the frame…';
    });
    try {
      if (_viaBle && !_isIOS) {
        try {
          _canJoin =
              await WiFiForIoTPlugin.isEnabled() &&
              await WiFiScan.instance.canGetScannedResults(
                    askPermissions: false,
                  ) ==
                  CanGetScannedResults.yes;
        } catch (_) {
          _canJoin = false;
        }
        if (!mounted) return;
      }
      final accepted = await _save({
        'mode': 'hotspot',
        'deviceName': name,
        'timezone': ?_timezone,
      });
      if (!_isIOS && !_viaBle) await _wifiBinding.release(this);
      if (!accepted) throw Exception('the frame rejected setup');
      // With its hotspot, which the app joins to reach it
      await SavedDevices.addDevice(
        Device(
          name: name.isEmpty ? 'PhotoFrame' : name,
          host: kHotspotHost,
          hotspotSsid: _hotspotSsid ?? '',
          hotspotPassword: _hotspotPassword ?? '',
        ),
      );
      // Also saved to the phone (the system asks), for joining it outside
      // the app. Left first: while joined, Android counts the setup
      // connection as saved and closes its prompt at once.
      await _leaveSetupNetwork();
      final ssid = _hotspotSsid;
      final saved = _isIOS
          ? !_viaBle
          : (ssid != null && await saveWifiNetwork(ssid, _hotspotPassword));
      final password = _hotspotPassword ?? '';
      final instructions = !_canJoin
          ? _joinHelp
          : !_isIOS
          ? 'Open it from your list of frames and the app joins its hotspot.'
          : _viaBle
          ? 'Join its hotspot in WiFi settings before opening it from your list of frames.'
          : 'Your phone knows its hotspot: join it from your WiFi settings, then open the frame from your list.';
      if (!mounted) return;
      setState(() {
        _step = _ProvisionStep.done;
        _statusMessage =
            'Hotspot mode set!\n\n'
            'The frame restarts and keeps its hotspot, which it starts '
            'whenever its button wakes it. '
            '$instructions'
            '${saved || _viaBle ? '' : '\n\nTo join it outside the app: "$ssid", password "$password".'}';
      });
    } catch (e) {
      if (_viaBle) return _bleError();
      if (!_isIOS) {
        await _wifiBinding.release(this);
      }
      if (!mounted) return;
      setState(() {
        _step = _ProvisionStep.error;
        _errorMessage = 'Could not set the frame up as a hotspot: $e';
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    return PageScaffold(
      appBar: AppBar(title: const Text('Set up a frame')),
      body: Padding(padding: const EdgeInsets.all(16), child: _buildBody()),
    );
  }

  Widget _buildBody() {
    switch (_step) {
      case _ProvisionStep.scanning:
        return _frames.isEmpty
            ? Center(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    const CircularProgressIndicator(),
                    const SizedBox(height: 16),
                    Text(_statusMessage),
                  ],
                ),
              )
            : Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    _statusMessage,
                    style: Theme.of(context).textTheme.titleMedium,
                  ),
                  const SizedBox(height: 8),
                  const Text('Tap the one to set up.'),
                  const SizedBox(height: 8),
                  Expanded(
                    child: ListView.builder(
                      itemCount: _frames.length,
                      itemBuilder: (context, index) {
                        final ap = _frames[index];
                        return ListTile(
                          leading: const Icon(Icons.image),
                          title: Text(ap.ssid),
                          subtitle: Text(
                            ap.bleId != null
                                ? 'Bluetooth setup'
                                : ap.wakeId != null
                                ? 'Bluetooth setup, asleep'
                                : 'WiFi setup, ${_signal(ap.signal).toLowerCase()}',
                          ),
                          trailing: const Icon(Icons.chevron_right),
                          onTap: () => _connect(ap),
                        );
                      },
                    ),
                  ),
                  // Only Bluetooth was searched
                  if (!_isIOS && !_canJoin) ...[
                    const Text(
                      'Frames with older firmware may be missing. To find '
                      'them, turn on WiFi and location, allow location access '
                      'for ESP Frame, then search again.',
                    ),
                    TextButton.icon(
                      onPressed: _startProvisioning,
                      icon: const Icon(Icons.refresh),
                      label: const Text('Search again'),
                    ),
                  ],
                  if (_frames.any((f) => f.bleId != null || f.wakeId != null))
                    _wifiInstead(),
                ],
              );

      case _ProvisionStep.waitingForManualConnect:
        return Center(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const Icon(Icons.wifi_find, size: 64),
              const SizedBox(height: 24),
              Text(
                _statusMessage,
                style: Theme.of(context).textTheme.titleMedium,
                textAlign: TextAlign.center,
              ),
              const SizedBox(height: 16),
              const Text(
                'Scan the "Scan to connect" QR code on your\n'
                'frame\'s screen with the Camera app and tap Join,\n'
                'then return here.',
                textAlign: TextAlign.center,
              ),
              const SizedBox(height: 24),
              FilledButton.icon(
                onPressed: _checkIfConnectedToPhotoFrame,
                icon: const Icon(Icons.refresh),
                label: const Text('I have joined it'),
              ),
              const SizedBox(height: 8),
              TextButton(
                onPressed: () => Navigator.pop(context),
                child: const Text('Cancel'),
              ),
            ],
          ),
        );

      case _ProvisionStep.connecting:
        return Center(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const CircularProgressIndicator(),
              const SizedBox(height: 16),
              Text(_statusMessage),
            ],
          ),
        );

      case _ProvisionStep.configuring:
        return ListView(
          controller: _configScroll,
          children: [
            // Older firmware joins a network only
            if (_supportsHotspot) ...[
              SegmentedButton<bool>(
                segments: const [
                  ButtonSegment(value: false, label: Text('Home WiFi')),
                  ButtonSegment(value: true, label: Text('Hotspot')),
                ],
                selected: {_hotspotMode},
                onSelectionChanged: (s) =>
                    setState(() => _hotspotMode = s.first),
              ),
              const SizedBox(height: 16),
            ],
            if (_hotspotMode) ...[
              if (!_canJoin) ...[
                const Text(_joinHelp),
                const SizedBox(height: 16),
              ],
              const Text(
                'The frame joins no WiFi network and keeps its own hotspot. '
                'Wake it with its button and join the hotspot to manage it. '
                'Scheduled rotation uses the photos stored on the frame.',
              ),
              const SizedBox(height: 16),
              TextField(
                controller: _deviceNameController,
                decoration: const InputDecoration(
                  labelText: 'Frame name',
                  border: OutlineInputBorder(),
                ),
              ),
              const SizedBox(height: 16),
              FilledButton.icon(
                onPressed: _useHotspot,
                icon: const Icon(Icons.wifi_tethering),
                label: const Text('Use the hotspot'),
              ),
            ] else ...[
              Text(
                'WiFi network',
                style: Theme.of(context).textTheme.titleMedium,
              ),
              const SizedBox(height: 8),
              // Only the chosen one once there is one, so that the fields
              // below are in view however long the list is
              ..._wifiNetworks.map((network) {
                final ssid = network['ssid'] as String? ?? '';
                final rssi = network['rssi'] as int?;
                final authMode = network['authmode'] as int? ?? 0;
                final isSelected = _selectedSsid == ssid;
                if (ssid.isEmpty || (_selectedSsid != null && !isSelected)) {
                  return const SizedBox.shrink();
                }
                return ListTile(
                  leading: Icon(
                    rssi != null && rssi >= -60
                        ? Icons.wifi
                        : rssi != null && rssi >= -70
                        ? Icons.wifi_2_bar
                        : Icons.wifi_1_bar,
                  ),
                  title: Text(ssid),
                  subtitle: Text(
                    '${_signal(rssi)}${authMode > 0 ? '' : ', no password'}',
                  ),
                  trailing: isSelected
                      ? TextButton(
                          onPressed: () => _chooseNetwork(null),
                          child: const Text('Change'),
                        )
                      : null,
                  selected: isSelected,
                  onTap: isSelected ? null : () => _chooseNetwork(ssid),
                );
              }),
              const SizedBox(height: 16),
              if (_selectedSsid != null) ...[
                TextField(
                  controller: _passwordController,
                  obscureText: _obscurePassword,
                  decoration: InputDecoration(
                    labelText: 'WiFi password',
                    border: const OutlineInputBorder(),
                    suffixIcon: IconButton(
                      icon: Icon(
                        _obscurePassword
                            ? Icons.visibility
                            : Icons.visibility_off,
                      ),
                      onPressed: () =>
                          setState(() => _obscurePassword = !_obscurePassword),
                    ),
                  ),
                ),
                const SizedBox(height: 12),
                TextField(
                  controller: _deviceNameController,
                  decoration: const InputDecoration(
                    labelText: 'Frame name',
                    border: OutlineInputBorder(),
                    hintText: 'PhotoFrame',
                  ),
                ),
                const SizedBox(height: 8),
                // Advanced network settings (#43), collapsed by default.
                TextButton.icon(
                  onPressed: () =>
                      setState(() => _showAdvanced = !_showAdvanced),
                  icon: Icon(
                    _showAdvanced ? Icons.expand_less : Icons.expand_more,
                  ),
                  label: const Text('Advanced network settings'),
                ),
                if (_showAdvanced) ...[
                  const SizedBox(height: 8),
                  DropdownButtonFormField<String>(
                    initialValue: _ipMode,
                    decoration: const InputDecoration(
                      labelText: 'IP configuration',
                      border: OutlineInputBorder(),
                    ),
                    items: const [
                      DropdownMenuItem(
                        value: 'dhcp',
                        child: Text('Automatic (DHCP)'),
                      ),
                      DropdownMenuItem(
                        value: 'static',
                        child: Text('Static IP'),
                      ),
                    ],
                    onChanged: (v) => setState(() => _ipMode = v ?? 'dhcp'),
                  ),
                  if (_ipMode == 'static') ...[
                    const SizedBox(height: 12),
                    TextField(
                      controller: _staticIpController,
                      keyboardType: TextInputType.number,
                      decoration: const InputDecoration(
                        labelText: 'IP address',
                        border: OutlineInputBorder(),
                        hintText: '192.168.1.50',
                      ),
                    ),
                    const SizedBox(height: 12),
                    TextField(
                      controller: _staticNetmaskController,
                      keyboardType: TextInputType.number,
                      decoration: const InputDecoration(
                        labelText: 'Netmask',
                        border: OutlineInputBorder(),
                      ),
                    ),
                    const SizedBox(height: 12),
                    TextField(
                      controller: _staticGatewayController,
                      keyboardType: TextInputType.number,
                      decoration: const InputDecoration(
                        labelText: 'Gateway',
                        border: OutlineInputBorder(),
                        hintText: '192.168.1.1',
                      ),
                    ),
                  ],
                  const SizedBox(height: 12),
                  TextField(
                    controller: _dnsServerController,
                    keyboardType: TextInputType.number,
                    decoration: InputDecoration(
                      labelText: 'DNS server',
                      border: const OutlineInputBorder(),
                      hintText: _ipMode == 'static'
                          ? 'Leave empty to use the gateway'
                          : 'Optional; leave empty for DHCP-provided DNS',
                    ),
                  ),
                ],
                const SizedBox(height: 16),
                FilledButton.icon(
                  onPressed: _submitCredentials,
                  icon: const Icon(Icons.wifi),
                  label: const Text('Connect the frame'),
                ),
              ],
            ],
          ],
        );

      case _ProvisionStep.saving:
        return Center(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const CircularProgressIndicator(),
              const SizedBox(height: 16),
              Text(_statusMessage),
            ],
          ),
        );

      case _ProvisionStep.done:
        return Center(
          child: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(
                  Icons.check_circle,
                  size: 64,
                  color: Theme.of(context).colorScheme.primary,
                ),
                const SizedBox(height: 16),
                Text(_statusMessage, textAlign: TextAlign.center),
                if (_viaBle && _hotspotMode) _hotspotDetails(),
                const SizedBox(height: 24),
                FilledButton(
                  onPressed: () => Navigator.pop(context),
                  child: const Text('Done'),
                ),
              ],
            ),
          ),
        );

      case _ProvisionStep.error:
        return Center(
          child: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(
                  Icons.error_outline,
                  size: 64,
                  color: Theme.of(context).colorScheme.error,
                ),
                const SizedBox(height: 16),
                Text(
                  _errorMessage ?? 'Unknown error',
                  textAlign: TextAlign.center,
                ),
                const SizedBox(height: 24),
                FilledButton(
                  // iOS: back to the hotspot steps once they were chosen
                  onPressed: () =>
                      _startProvisioning(wifiOnly: _isIOS && _wifiOnly),
                  child: const Text('Try again'),
                ),
                if (_viaBle && _hotspotMode) _hotspotDetails(),
                if (_viaBle || _noneNearby) _wifiInstead(),
                const SizedBox(height: 8),
                TextButton(
                  onPressed: () => Navigator.pop(context),
                  child: const Text('Cancel'),
                ),
              ],
            ),
          ),
        );
    }
  }
}
