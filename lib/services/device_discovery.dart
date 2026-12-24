import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;
import 'package:nsd/nsd.dart' as nsd;

import '../models/device.dart';
import 'hotspot_wifi.dart';
import 'wifi_binding.dart';

class DeviceDiscovery {
  DeviceDiscovery({
    WifiBinding? wifiBinding,
    HotspotWifi hotspotWifi = HotspotWifi.shared,
  }) : _wifiBinding = wifiBinding ?? WifiBinding.shared,
       _hotspotWifi = hotspotWifi;

  final WifiBinding _wifiBinding;
  final HotspotWifi _hotspotWifi;
  // Results that arrive after stopDiscovery are dropped
  bool _stopped = false;
  nsd.Discovery? _discovery;
  final _devicesController = StreamController<List<Device>>.broadcast();
  final Map<String, Device> _found = {};

  // Online status tracking for saved devices
  // Device.onlineKey of the frames that answered, or whose hotspot is up
  final _onlineDevices = <String>{};
  final _onlineController = StreamController<Set<String>>.broadcast();
  Timer? _pingTimer;

  Stream<List<Device>> get devices => _devicesController.stream;
  Stream<Set<String>> get onlineHosts => _onlineController.stream;
  List<Device> get currentDevices => _found.values.toList();
  Set<String> get currentOnlineHosts => Set.unmodifiable(_onlineDevices);

  Future<void> startDiscovery() async {
    _stopped = false;
    _found.clear();
    _devicesController.add([]);

    debugPrint('Starting mDNS discovery for _esp32-pframe._tcp');

    _discovery = await nsd.startDiscovery(
      '_esp32-pframe._tcp',
      ipLookupType: nsd.IpLookupType.v4,
    );
    _discovery!.addServiceListener((service, status) {
      if (status == nsd.ServiceStatus.found) {
        _onServiceFound(service);
      }
    });
    await probeHotspot();
  }

  /// A frame in standalone hotspot mode (esp32-photoframe #90) runs no mDNS:
  /// look for one at its hotspot's address. Listed only when it answers as a
  /// frame does, so another device at that address isn't taken for one.
  /// The online keys of the frame found, if any.
  @visibleForTesting
  Future<Set<String>> probeHotspot() async {
    if (_stopped) return {};
    // Over WiFi: a hotspot without internet isn't Android's default network
    await _wifiBinding.hold(this);
    try {
      final response = await http
          .get(Uri.parse('http://$kHotspotHost/api/system-info'))
          .timeout(const Duration(seconds: 2));
      String? name;
      var ssid = '';
      if (response.statusCode == 200) {
        final info = jsonDecode(response.body);
        if (info is! Map || info['device_id'] == null) {
          await _dropHotspot();
          return {};
        }
        name = info['device_name'] as String? ?? 'PhotoFrame';
        // Which frame: they all share the address
        ssid = hotspotSsidFor('${info['device_id']}');
      } else if (response.statusCode == 401 &&
          response.body.contains('authentication required')) {
        name = 'PhotoFrame'; // its password hides the name
      } else {
        await _dropHotspot();
        return {};
      }
      if (_stopped) {
        await _releaseWifi();
        return {};
      }
      final device = Device(name: name, host: kHotspotHost, hotspotSsid: ssid);
      _found[kHotspotHost] = device;
      _devicesController.add(_found.values.toList());
      // A frame saved before the app knew its hotspot is kept under the address
      final keys = {kHotspotHost, device.onlineKey};
      _onlineDevices.addAll(keys);
      _onlineController.add(Set.unmodifiable(_onlineDevices));
      return keys;
    } catch (_) {
      // Not on a frame's hotspot (any more)
      await _dropHotspot();
      return {};
    }
  }

  Future<void> _dropHotspot() async {
    await _releaseWifi();
    if (_found.remove(kHotspotHost) != null && !_stopped) {
      _devicesController.add(_found.values.toList());
    }
  }

  Future<void> _releaseWifi() => _wifiBinding.release(this);

  /// Start periodic pinging of saved devices to check online status.
  void startOnlineCheck(List<Device> savedDevices) {
    _pingTimer?.cancel();
    // Ping immediately, then every 15 seconds
    _pingDevices(savedDevices);
    _pingTimer = Timer.periodic(
      const Duration(seconds: 15),
      (_) => _pingDevices(savedDevices),
    );
  }

  /// Update the list of devices to ping.
  void updateSavedDevices(List<Device> savedDevices) {
    _pingTimer?.cancel();
    _pingDevices(savedDevices);
    _pingTimer = Timer.periodic(
      const Duration(seconds: 15),
      (_) => _pingDevices(savedDevices),
    );
  }

  Future<void> _pingDevices(List<Device> devices) async {
    final probe = probeHotspot();
    final online = <String>{};
    // A hotspot frame can't be pinged unless the phone is on its hotspot
    // (the probe): it is online while the phone sees its hotspot
    final hotspots = devices.where((d) => d.isHotspot).toList();
    final visible = hotspots.any((d) => d.hotspotSsid.isNotEmpty)
        ? _hotspotWifi.visibleSsids()
        : Future.value(null);
    final client = http.Client();
    try {
      await Future.wait(
        devices.where((d) => !d.isHotspot).map((device) async {
          if (await _answers(client, device)) online.add(device.onlineKey);
        }),
      );
    } finally {
      client.close();
    }
    online.addAll(await probe);
    final seen = await visible ?? const <String>{};
    for (final d in hotspots) {
      if (seen.contains(d.hotspotSsid)) online.add(d.onlineKey);
    }

    if (_stopped) return;
    _onlineDevices
      ..clear()
      ..addAll(online);
    _onlineController.add(Set.unmodifiable(_onlineDevices));
  }

  static Future<bool> _answers(http.Client client, Device device) async {
    try {
      final uri = Uri.parse('http://${device.host}:${device.port}/api/time');
      // Sent without the saved password on purpose. A request with no
      // credential gets 401 before the frame's lockout limiter and is
      // never counted as a wrong password; one carrying a password the
      // frame no longer takes would cost a failure every sweep and
      // lock this phone out within minutes (esp32-photoframe #130).
      final response = await client
          .get(uri)
          .timeout(const Duration(seconds: 3));
      // 401 still proves the frame is up: it answered, it just wants a
      // password. Calling it offline would hide it behind the wrong
      // problem.
      return response.statusCode == 200 || response.statusCode == 401;
    } catch (_) {
      return false; // Device offline or unreachable
    }
  }

  /// Whether [device] is up right now, or null when this phone can't tell: a
  /// hotspot frame only answers on its hotspot, and iOS doesn't list the ones
  /// in range.
  Future<bool?> isReachable(Device device) async {
    if (device.isHotspot) {
      if (device.hotspotSsid.isEmpty) return null;
      final visible = await _hotspotWifi.visibleSsids();
      if (visible != null) return visible.contains(device.hotspotSsid);
      return (await probeHotspot()).contains(device.onlineKey) ? true : null;
    }
    final client = http.Client();
    try {
      return await _answers(client, device);
    } finally {
      client.close();
    }
  }

  static final _localHostName = RegExp(
    r'^[a-z0-9]([a-z0-9-]{0,61}[a-z0-9])?\.local$',
    caseSensitive: false,
  );

  static bool _isLocalAddress(String host) {
    final ip = InternetAddress.tryParse(host);
    if (ip == null) return false;
    if (ip.isLoopback || ip.isLinkLocal) return true;
    final b = ip.rawAddress;
    if (ip.type == InternetAddressType.IPv4) {
      return b[0] == 10 ||
          (b[0] == 172 && b[1] >= 16 && b[1] <= 31) ||
          (b[0] == 192 && b[1] == 168);
    }
    return (b[0] & 0xfe) == 0xfc; // IPv6 unique local, fc00::/7
  }

  /// Feeds [service] in as if mDNS had just found it.
  @visibleForTesting
  void handleServiceFound(nsd.Service service) => _onServiceFound(service);

  void _onServiceFound(nsd.Service service) {
    final host = service.host;
    final port = service.port;
    if (host == null || port == null) return;

    final txt = service.txt;
    final nameBytes = txt?['name'];
    final hostBytes = txt?['host'];
    final displayName = nameBytes != null
        ? utf8.decode(nameBytes)
        : service.name ?? host;
    // The frame advertises its own "<name>.local" here. Anything else on the
    // network can advertise this service too, so a TXT host is only used
    // when it has that form; otherwise the address mDNS resolved is, rather
    // than sending the app (and the frame password) wherever it names.
    final txtHost = hostBytes != null ? utf8.decode(hostBytes) : null;
    final persistHost = txtHost != null && _localHostName.hasMatch(txtHost)
        ? txtHost
        : host;
    // The resolved host comes from the advertisement too: only a .local name
    // or an address on the local network, never one elsewhere
    if (!_localHostName.hasMatch(persistHost) &&
        !_isLocalAddress(persistHost)) {
      debugPrint('mDNS: ignoring $displayName at non-local $persistHost');
      return;
    }

    debugPrint(
      'mDNS found: name=$displayName host=$persistHost (resolved=$host) port=$port',
    );

    final device = Device(name: displayName, host: persistHost, port: port);
    _found[persistHost] = device;
    _devicesController.add(_found.values.toList());

    // Mark as online immediately
    _onlineDevices.add(persistHost);
    _onlineController.add(Set.unmodifiable(_onlineDevices));
  }

  Future<void> stopDiscovery() async {
    _stopped = true;
    await _releaseWifi();
    _pingTimer?.cancel();
    _pingTimer = null;
    if (_discovery != null) {
      try {
        await nsd.stopDiscovery(_discovery!);
      } catch (_) {}
      _discovery = null;
    }
  }

  void dispose() {
    stopDiscovery();
    _devicesController.close();
    _onlineController.close();
  }
}
