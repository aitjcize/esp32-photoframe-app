import 'dart:async';
import 'dart:typed_data';

import 'package:esp32_photoframe_app/models/device.dart';
import 'package:esp32_photoframe_app/services/device_discovery.dart';

/// mDNS discovery without the network: [found] is what a scan finds, and
/// saved frames whose host is in [online] answer the online check.
class FakeDiscovery extends DeviceDiscovery {
  FakeDiscovery({List<Device>? found, Set<String>? online})
    : found = found ?? [],
      online = online ?? {};

  List<Device> found;
  Set<String> online;

  /// The saved frames each online check was started with, in order.
  final List<List<Device>> onlineChecks = [];
  int scans = 0;
  bool disposed = false;

  final _devices = StreamController<List<Device>>.broadcast();
  final _online = StreamController<Set<String>>.broadcast();

  @override
  Stream<List<Device>> get devices => _devices.stream;

  @override
  Stream<Set<String>> get onlineHosts => _online.stream;

  @override
  List<Device> get currentDevices => found;

  @override
  Future<void> startDiscovery() async {
    scans++;
    _devices.add(List.of(found));
  }

  int searches = 0;

  @override
  Future<void> searchAgain() async => searches++;

  /// The frames waited for after setup, and what comes of the last wait.
  final List<(String, String)> awaited = [];
  Completer<SetUpFrame?> frameUp = Completer();

  @override
  Future<SetUpFrame?> waitForFrame({
    required String name,
    required String setupSsid,
    Duration limit = Duration.zero,
  }) {
    awaited.add((name, setupSsid));
    return (frameUp = Completer()).future;
  }

  /// Announces [device] as if mDNS had just found it.
  void announce(Device device) {
    found = [...found, device];
    _devices.add(List.of(found));
  }

  @override
  void startOnlineCheck(List<Device> savedDevices) {
    onlineChecks.add(savedDevices);
    _online.add({
      for (final d in savedDevices)
        if (online.contains(d.host)) d.host,
    });
  }

  /// Answers to [isReachable] in order, the last one repeating. Without any,
  /// [online] decides.
  List<bool?> reachable = [];

  @override
  Future<bool?> isReachable(Device device) async => switch (reachable) {
    [] => online.contains(device.host),
    [final last] => last,
    _ => reachable.removeAt(0),
  };

  /// What frames show, by host
  final Map<String, FutureOr<Uint8List>> pictures = {};

  @override
  Future<Uint8List?> picture(Device device) async => pictures[device.host];

  /// What frames say of their battery, by host
  final Map<String, BatteryInfo> batteries = {};

  @override
  Future<BatteryInfo?> battery(Device device) async => batteries[device.host];

  /// The versions frames run, by host
  final Map<String, String> versions = {};

  @override
  Future<String?> firmware(Device device) async => versions[device.host];

  /// The frames [findAwake] finds, by their setup hotspot.
  final Map<String, Device> awake = {};

  @override
  Future<Device?> findAwake(
    String setupSsid, {
    Duration settle = Duration.zero,
    Duration stale = Duration.zero,
  }) async => awake[setupSsid];

  @override
  void updateSavedDevices(List<Device> savedDevices) =>
      startOnlineCheck(savedDevices);

  @override
  Future<void> stopDiscovery() async {}

  @override
  void dispose() {
    disposed = true;
    _devices.close();
    _online.close();
    super.dispose();
  }
}
