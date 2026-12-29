import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;
import 'package:nsd/nsd.dart' as nsd;

import '../models/device.dart';
import 'hostname.dart';
import 'hotspot_wifi.dart';
import 'wifi_binding.dart';

/// A frame that came up after setup. Without [info], a password hides whether
/// it is that one or another of its name.
typedef SetUpFrame = ({Device device, SystemInfo? info});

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
  // The last change to the mDNS search; the next one waits for it
  Future<void> _searching = Future.value();
  final _sinceSearch = Stopwatch()..start();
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

    await searchAgain();
    await probeHotspot();
  }

  /// Starts the mDNS search over, keeping what was found. The phone reports a
  /// frame once, and one that was restarting then never gave its address.
  Future<void> searchAgain() =>
      _searching = _searching.catchError((_) {}).then((_) async {
        await _stopSearch();
        if (_stopped) return;
        debugPrint('Starting mDNS discovery for _esp32-pframe._tcp');
        _sinceSearch.reset();
        final discovery = _discovery = await nsd.startDiscovery(
          '_esp32-pframe._tcp',
          ipLookupType: nsd.IpLookupType.v4,
        );
        if (_stopped) return _stopSearch();
        discovery.addServiceListener((service, status) {
          if (status == nsd.ServiceStatus.found) _onServiceFound(service);
        });
      });

  Future<void> _stopSearch() async {
    final discovery = _discovery;
    _discovery = null;
    if (discovery == null) return;
    try {
      await nsd.stopDiscovery(discovery);
    } catch (_) {}
  }

  /// The frame with the setup hotspot [setupSsid], once it announced itself
  /// and answers. Gives a search that has just started [settle] to find it,
  /// and starts one older than [stale] over: iOS also reports a frame it only
  /// remembers, once, and drops it if it isn't up within seconds.
  Future<Device?> findAwake(
    String setupSsid, {
    Duration settle = const Duration(seconds: 3),
    Duration stale = const Duration(seconds: 6),
  }) async {
    Iterable<Device> matches() =>
        _found.values.where((d) => d.setupSsid == setupSsid);
    if (matches().isEmpty && !_stopped && _sinceSearch.elapsed >= stale) {
      try {
        await searchAgain();
      } catch (e) {
        debugPrint('Discovery error: $e');
      }
    }
    while (matches().isEmpty && !_stopped && _sinceSearch.elapsed < settle) {
      await Future<void>.delayed(const Duration(milliseconds: 200));
    }
    final client = http.Client();
    try {
      for (final device in matches().toList()) {
        if (await _answers(client, device)) return device;
      }
    } finally {
      client.close();
    }
    return null;
  }

  /// Asks a frame that was just set up as [name] for its info until it is up,
  /// then lists it. [setupSsid], its setup hotspot, tells it from another
  /// frame of that name. Null when it stays away.
  Future<SetUpFrame?> waitForFrame({
    required String name,
    required String setupSsid,
    Duration limit = const Duration(minutes: 2),
  }) async {
    final host = '${mdnsHostname(name)}.local';
    // Found before setup: it is restarting now
    if (_found.remove(host) != null) {
      _devicesController.add(_found.values.toList());
    }
    var expired = false;
    final deadline = Timer(limit, () => expired = true);
    try {
      while (true) {
        await Future<void>.delayed(const Duration(seconds: 2));
        if (_stopped || expired) return null;
        // Where it should be, or where mDNS found one of that name: with two,
        // one gets another address
        final places = {
          host: Device(name: name, host: host),
          for (final d in _found.values)
            if (d.name == name && !d.isHotspot) d.host: d,
        };
        final up = (await Future.wait([
          for (final d in places.values) _setUpFrame(d, setupSsid),
        ])).nonNulls;
        if (up.isNotEmpty && !_stopped) {
          // One known by its ID before one that hides it
          final frame = up.firstWhere(
            (f) => f.info != null,
            orElse: () => up.first,
          );
          _list(frame.device);
          return frame;
        }
      }
    } finally {
      deadline.cancel();
    }
  }

  /// The frame at [device] when it is up and the one set up under
  /// [setupSsid], with its info unless a password set earlier hides it.
  static Future<SetUpFrame?> _setUpFrame(
    Device device,
    String setupSsid,
  ) async {
    try {
      final response = await http
          .get(
            Uri.parse('http://${device.host}:${device.port}/api/system-info'),
          )
          .timeout(const Duration(seconds: 3));
      if (response.statusCode == 401 &&
          response.body.contains('authentication required')) {
        return (device: device, info: null);
      }
      if (response.statusCode != 200) return null;
      final info = SystemInfo.fromJson(
        jsonDecode(response.body) as Map<String, dynamic>,
      );
      final same =
          info.deviceId.isNotEmpty &&
          (setupSsid.isEmpty || hotspotSsidFor(info.deviceId) == setupSsid);
      return same ? (device: device, info: info) : null;
    } catch (_) {
      return null;
    }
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
  void startOnlineCheck(List<Device> savedDevices) =>
      updateSavedDevices(savedDevices);

  /// Update the list of devices to ping.
  void updateSavedDevices(List<Device> savedDevices) {
    _pingTimer?.cancel();
    _reportTimer?.cancel();
    _checked = savedDevices;
    final keys = {for (final d in savedDevices) d.onlineKey};
    _keepReported(_reported.intersection(keys));
    _firstReport = true;
    // Now, then again and again
    _askReported(savedDevices);
    _pingDevices(savedDevices);
    _pingTimer = Timer.periodic(
      const Duration(seconds: 15),
      (_) => _pingDevices(savedDevices),
    );
    _reportTimer = Timer.periodic(
      const Duration(seconds: 5),
      (_) => _askReported(savedDevices),
    );
  }

  /// Which of the frames have told the user's server that they are up. One
  /// request for them all, so asked more often than the frames are pinged. A
  /// change shows at once. A frame that is up answers nothing while it draws a
  /// picture, so it is believed for [drawing] without an answer. The server
  /// believes one that lost its power for longer.
  Future<Set<Device>> Function(Iterable<Device> devices)? askReported;

  Timer? _reportTimer;
  List<Device> _checked = const [];
  final _reported = <String>{};
  // Those of them that don't answer, until they are no longer believed
  final _silent = <String, Timer>{};

  /// The longest a frame takes to draw a picture, about 45 s, and some to spare
  static const drawing = Duration(minutes: 1);

  List<Device>? _asking;
  bool _firstReport = true;

  Future<void> _askReported(List<Device> devices) async {
    final ask = askReported;
    if (_stopped || ask == null || identical(_asking, devices)) return;
    final networked = devices.where((d) => !d.isHotspot).toList();
    if (networked.isEmpty) return;
    _asking = devices;
    final Set<Device> up;
    try {
      up = await ask(networked);
    } catch (_) {
      return; // Out of reach, which says nothing about the frames
    } finally {
      if (identical(_asking, devices)) _asking = null;
    }
    if (_stopped || !identical(devices, _checked)) return;
    final now = {for (final d in up) d.onlineKey};
    final came = now.difference(_reported);
    final slept = _reported.difference(now);
    _keepReported(now);
    // Those of the first answer were up before, and are being pinged already
    final first = _firstReport;
    _firstReport = false;
    if (!_onlineDevices.containsAll(came)) {
      _onlineDevices.addAll(came);
      _onlineController.add(Set.unmodifiable(_onlineDevices));
    }
    if (slept.isNotEmpty || (came.isNotEmpty && !first)) {
      await _pingDevices(devices);
    }
  }

  void _keepReported(Set<String> keys) {
    _reported
      ..clear()
      ..addAll(keys);
    _silent.removeWhere((key, wait) {
      if (keys.contains(key)) return false;
      wait.cancel();
      return true;
    });
  }

  /// Which of the frames answer through the user's server. For when the phone
  /// is not on their network.
  Future<Set<Device>> Function(Iterable<Device> devices)? askServer;

  // The server can take longer than the time between two checks
  int _pings = 0, _shownPing = 0;

  Future<Set<Device>> _throughServer(Iterable<Device> devices) async {
    try {
      return await askServer?.call(devices) ?? const {};
    } catch (_) {
      return const {}; // Signed out, or out of reach itself
    }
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
    final ping = ++_pings;
    final networked = devices.where((d) => !d.isHotspot).toList();
    try {
      await Future.wait(
        networked.map((device) async {
          if (await _answers(client, device)) online.add(device.onlineKey);
        }),
      );
    } finally {
      client.close();
    }
    // One that answers shows the phone is on their network: the others sleep
    if (networked.any((d) => !online.contains(d.onlineKey)) &&
        !networked.any(
          (d) => online.contains(d.onlineKey) && !isOverTailscale(d.host),
        )) {
      final away = networked.where((d) => !online.contains(d.onlineKey));
      for (final device in await _throughServer(away.toList())) {
        online.add(device.onlineKey);
      }
    }
    online.addAll(await probe);
    final seen = await visible ?? const <String>{};
    for (final d in hotspots) {
      if (seen.contains(d.hotspotSsid)) online.add(d.onlineKey);
    }

    if (_stopped || ping < _shownPing) return;
    _shownPing = ping;
    for (final key in _reported) {
      if (online.contains(key)) {
        _silent.remove(key)?.cancel();
      } else if (_silent
          .putIfAbsent(key, () => Timer(drawing, () {}))
          .isActive) {
        online.add(key);
      }
    }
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

  /// What [device] shows, if it is up and tells without a password: a saved
  /// one that is wrong by now would count towards the frame's lockout.
  Future<Uint8List?> picture(Device device) async {
    final response = await _ask(device, '/api/current_image');
    // Another device may have the frame's old address by now
    final isPicture =
        response?.headers['content-type']?.startsWith('image/') ?? false;
    return isPicture && response!.bodyBytes.isNotEmpty
        ? response.bodyBytes
        : null;
  }

  /// The battery of [device], on the same terms.
  Future<BatteryInfo?> battery(Device device) async {
    final response = await _ask(device, '/api/battery');
    if (response == null) return null;
    try {
      final json = jsonDecode(response.body) as Map<String, dynamic>;
      return json['battery_level'] is num ? BatteryInfo.fromJson(json) : null;
    } catch (_) {
      return null; // Not a frame
    }
  }

  /// The version [device] runs, on the same terms.
  Future<String?> firmware(Device device) async {
    final response = await _ask(device, '/api/system-info');
    if (response == null) return null;
    try {
      final json = jsonDecode(response.body) as Map<String, dynamic>;
      // Other devices have a version too, and another frame may have its old
      // address. Old firmware tells no ID
      final id = json['device_id'] ?? '';
      final itself = device.id.isEmpty || id == '' || id == device.id;
      return itself && json['board_name'] is String
          ? json['version'] as String?
          : null;
    } catch (_) {
      return null; // Not a frame
    }
  }

  Future<http.Response?> _ask(Device device, String path) async {
    if (device.isHotspot || device.password.isNotEmpty) return null;
    final client = http.Client();
    try {
      final response = await client
          .get(Uri.parse('${device.baseUrl}$path'))
          .timeout(const Duration(seconds: 8));
      return response.statusCode == 200 ? response : null;
    } catch (_) {
      return null;
    } finally {
      client.close();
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
      final up = Completer<bool>();
      Future<void> check(Future<bool> answer) async {
        if (await answer && !up.isCompleted) up.complete(true);
      }

      Future.wait([
        check(_answers(client, device)),
        // A server that is off must not hold up waking the frame
        check(
          _throughServer([device])
              .then((up) => up.isNotEmpty)
              .timeout(const Duration(seconds: 5), onTimeout: () => false),
        ),
      ]).whenComplete(() {
        if (!up.isCompleted) up.complete(false);
      });
      return await up.future;
    } finally {
      client.close();
    }
  }

  static final _localHostName = RegExp(
    r'^[a-z0-9]([a-z0-9-]{0,61}[a-z0-9])?\.local$',
    caseSensitive: false,
  );

  /// Feeds [service] in as if mDNS had just found it.
  @visibleForTesting
  void handleServiceFound(nsd.Service service) => _onServiceFound(service);

  void _onServiceFound(nsd.Service service) {
    if (_stopped) return;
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
    if (!_localHostName.hasMatch(persistHost) && !isLocalAddress(persistHost)) {
      debugPrint('mDNS: ignoring $displayName at non-local $persistHost');
      return;
    }

    debugPrint(
      'mDNS found: name=$displayName host=$persistHost (resolved=$host) port=$port',
    );

    final id = txt?['id'];
    _list(
      Device(
        name: displayName,
        host: persistHost,
        port: port,
        id: id != null ? utf8.decode(id, allowMalformed: true) : '',
      ),
    );
  }

  void _list(Device device) {
    _found[device.host] = device;
    _devicesController.add(_found.values.toList());

    // Mark as online immediately
    _onlineDevices.add(device.host);
    _onlineController.add(Set.unmodifiable(_onlineDevices));
  }

  Future<void> stopDiscovery() async {
    _stopped = true;
    _pingTimer?.cancel();
    _pingTimer = null;
    _reportTimer?.cancel();
    _reportTimer = null;
    _keepReported({});
    await _releaseWifi();
    await _stopSearch();
  }

  void dispose() {
    stopDiscovery();
    _devicesController.close();
    _onlineController.close();
  }
}
