import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../models/bluetooth_wake.dart';
import '../models/device.dart';
import '../models/server.dart';
import 'frame_panel.dart';
import 'frame_pictures.dart';

/// Saved frames. Name, host, port and hotspot name live in preferences; each
/// frame's passwords (its API's and its hotspot's) live in secure storage
/// (the Keychain on iOS, Keystore-backed on Android): preferences are a plain
/// file, which on iOS goes into device backups.
class SavedDevices {
  static const _key = 'saved_devices';
  static const _secure = FlutterSecureStorage();

  // Hotspot frames all share one address, so their hotspot names the entry
  static String _id(Device d) => d.hotspotSsid.isEmpty
      ? '${d.host}:${d.port}'
      : '${d.host}:${d.port}:${d.hotspotSsid}';
  static String _passwordKey(Device d) => 'frame_password:${_id(d)}';
  static String _hotspotPasswordKey(Device d) => 'hotspot_password:${_id(d)}';

  static Device _withoutSecrets(Device d) =>
      d.copyWith(password: '', hotspotPassword: '');

  static Future<List<Device>> load() async {
    final prefs = await SharedPreferences.getInstance();
    final json = prefs.getStringList(_key);
    if (json == null) return [];
    final stored = json
        .map((s) => Device.fromJson(jsonDecode(s) as Map<String, dynamic>))
        .toList();

    // Releases before this one kept the password in preferences: move it
    // to secure storage once, then drop it from preferences
    // (only written, never deleted here: an entry without one may have
    // been moved already)
    if (stored.any((d) => d.password.isNotEmpty)) {
      for (final d in stored.where((d) => d.password.isNotEmpty)) {
        await _secure.write(key: _passwordKey(d), value: d.password);
      }
      await prefs.setStringList(
        _key,
        stored.map((d) => jsonEncode(_withoutSecrets(d).toJson())).toList(),
      );
    }

    final devices = <Device>[];
    for (final d in stored) {
      final password = await _secure.read(key: _passwordKey(d));
      final hotspotPassword = d.hotspotSsid.isEmpty
          ? null
          : await _secure.read(key: _hotspotPasswordKey(d));
      devices.add(
        d.copyWith(
          password: password ?? '',
          hotspotPassword: hotspotPassword ?? '',
        ),
      );
    }
    return devices;
  }

  static Future<void> save(List<Device> devices) async {
    for (final d in devices) {
      if (d.password.isNotEmpty) {
        await _secure.write(key: _passwordKey(d), value: d.password);
      } else {
        await _secure.delete(key: _passwordKey(d));
      }
      if (d.hotspotPassword.isNotEmpty) {
        await _secure.write(
          key: _hotspotPasswordKey(d),
          value: d.hotspotPassword,
        );
      }
    }
    final prefs = await SharedPreferences.getInstance();
    final json = devices
        .map((d) => jsonEncode(_withoutSecrets(d).toJson()))
        .toList();
    await prefs.setStringList(_key, json);
  }

  // The change under way, if any
  static Future<void>? _changing;

  /// Changes the list one at a time: a change made on a list read before
  /// another was saved would undo it, passwords included.
  static Future<void> _change(void Function(List<Device>) edit) async {
    while (_changing != null) {
      await _changing;
    }
    final done = Completer<void>();
    _changing = done.future;
    try {
      final devices = await load();
      edit(devices);
      await save(devices);
    } finally {
      _changing = null;
      done.complete();
    }
  }

  static void _put(List<Device> devices, Device device) {
    // Update existing or add new
    final index = devices.indexOf(device);
    if (index >= 0) {
      devices[index] = device;
    } else {
      devices.add(device);
    }
  }

  static Future<void> addDevice(Device device) =>
      _change((devices) => _put(devices, device));

  /// Saves [frames] of a server, which may sleep. One that needs a password
  /// is asked for it when it is opened.
  static Future<void> addServerFrames(List<ServerFrame> frames) =>
      _change((devices) {
        for (final frame in frames) {
          if (!devices.contains(frame.asDevice)) _put(devices, frame.asDevice);
        }
      });

  /// Saves a frame that was just set up, and how to wake it. One saved before
  /// keeps its password.
  static Future<void> addSetUp(Device device, SystemInfo info) async {
    final named = device.copyWith(
      name: info.deviceName.isEmpty ? null : info.deviceName,
      id: info.deviceId.isEmpty ? null : info.deviceId,
      wakeKey: info.wakeKey,
    );
    await _change((devices) {
      final old = devices.where((d) => d == device).firstOrNull;
      _put(devices, named.copyWith(password: old?.password ?? ''));
    });
    await checkWakeIdentity(device, info.deviceId);
    await cacheWakeRadio(device, info.deviceId, info.wakeRadio);
    if (FrameFirmware.of(info.firmwareVersion, DateTime.now())
        case final runs?) {
      await rememberFirmware(device, runs);
    }
  }

  // Separate from the device list so password saves and config refreshes
  // can't overwrite one another's changes.
  static const _wakePrefix = 'bluetooth_wake:';
  static String _wakeKey(Device device) => '$_wakePrefix${_id(device)}';

  static WakeTarget? wakeTarget(SharedPreferences prefs, Device device) {
    return _readTarget(prefs, _wakeKey(device));
  }

  static WakeTarget? _readTarget(SharedPreferences prefs, String key) {
    final values = prefs.getStringList(key);
    if (values == null) return null;
    final mode = switch (values.length) {
      3 => WakeMode.pulse, // Original phone associations predate LINK.
      4 || 5 => WakeMode.parse(values[3]),
      _ => null,
    };
    if (mode == null) return null;
    return (
      frameId: values[0],
      mac: values[1],
      localId: values[2],
      mode: mode,
      name: values.elementAtOrNull(4) ?? '',
    );
  }

  static List<String> _targetValues(WakeTarget target) => [
    target.frameId,
    target.mac,
    target.localId,
    target.mode.name,
    if (target.name.isNotEmpty) target.name,
  ];

  // By itself for the same reason
  static String _shapeKey(Device device) => 'frame_shape:${_id(device)}';

  /// Width over height of the panel of [device] as it hangs, once known
  static double? shape(SharedPreferences prefs, Device device) =>
      prefs.getDouble(_shapeKey(device));

  static Future<void> rememberShape(Device device, double shape) async {
    final prefs = await SharedPreferences.getInstance();
    if (prefs.getDouble(_shapeKey(device)) != shape) {
      await prefs.setDouble(_shapeKey(device), shape);
    }
  }

  static String _panelKey(Device device) => 'frame_panel:${_id(device)}';

  /// The panel of [device], once known
  static FramePanel? panel(SharedPreferences prefs, Device device) {
    try {
      final kept = prefs.getString(_panelKey(device));
      return kept == null
          ? null
          : FramePanel.fromJson(jsonDecode(kept) as Map<String, dynamic>);
    } catch (e) {
      debugPrint('Panel of a frame: $e');
      return null;
    }
  }

  static Future<void> rememberPanel(Device device, FramePanel panel) async {
    final prefs = await SharedPreferences.getInstance();
    final json = jsonEncode(panel.toJson());
    if (prefs.getString(_panelKey(device)) != json) {
      await prefs.setString(_panelKey(device), json);
    }
  }

  static String _batteryKey(Device device) => 'frame_battery:${_id(device)}';

  /// What [device] last said of its battery, if it has one
  static FrameBattery? battery(SharedPreferences prefs, Device device) {
    try {
      final kept = prefs.getString(_batteryKey(device));
      return kept == null
          ? null
          : FrameBattery.fromJson(jsonDecode(kept) as Map<String, dynamic>);
    } catch (e) {
      debugPrint('Battery of a frame: $e');
      return null;
    }
  }

  /// Null: it has none.
  static Future<void> rememberBattery(
    Device device,
    FrameBattery? battery,
  ) async {
    final prefs = await SharedPreferences.getInstance();
    final key = _batteryKey(device);
    await (battery == null
        ? prefs.remove(key)
        : prefs.setString(key, jsonEncode(battery.toJson())));
  }

  static String _firmwareKey(Device device) => 'frame_firmware:${_id(device)}';

  /// The firmware [device] last said it runs
  static FrameFirmware? firmware(SharedPreferences prefs, Device device) {
    try {
      final kept = prefs.getString(_firmwareKey(device));
      return kept == null
          ? null
          : FrameFirmware.fromJson(jsonDecode(kept) as Map<String, dynamic>);
    } catch (e) {
      debugPrint('Firmware of a frame: $e');
      return null;
    }
  }

  static Future<void> rememberFirmware(
    Device device,
    FrameFirmware firmware,
  ) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_firmwareKey(device), jsonEncode(firmware.toJson()));
  }

  // Setup knows the radio before the frame has an address to save it under.
  // The setup SSID is built from the frame's ID, which ties the two.
  static String _setupRadioKey(String ssid) => 'setup_radio:$ssid';

  /// Remembers [id], this phone's ID for the radio of the frame that was just
  /// set up under [ssid], until that frame reports a built-in radio.
  static Future<void> rememberSetupRadio(String ssid, String id) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_setupRadioKey(ssid), id);
  }

  static Future<void> checkWakeIdentity(Device device, String frameId) async {
    final prefs = await SharedPreferences.getInstance();
    final previous = prefs.getStringList(_wakeKey(device))?.firstOrNull;
    if (previous != null && previous != frameId) {
      await prefs.remove(_wakeKey(device));
    }
  }

  static Iterable<String> _wakeKeys(
    SharedPreferences prefs,
    Device device,
    String frameId,
  ) sync* {
    final here = _wakeKey(device);
    yield here;
    if (frameId.isEmpty) return;
    for (final key in prefs.getKeys()) {
      if (key != here &&
          key.startsWith(_wakePrefix) &&
          prefs.getStringList(key)?.firstOrNull == frameId) {
        yield key;
      }
    }
  }

  static Future<bool> hasWakeAssociation(Device device, String frameId) async {
    final prefs = await SharedPreferences.getInstance();
    return _wakeKeys(prefs, device, frameId).any(prefs.containsKey);
  }

  /// Saves how to wake [device], or forgets it when [radio] is null.
  static Future<void> cacheWakeRadio(
    Device device,
    String frameId,
    WakeRadio? radio,
  ) async {
    final prefs = await SharedPreferences.getInstance();
    final ssid = hotspotSsidFor(frameId);
    // Setup only knows built-in radios, which are the ones with a name
    final setupId = radio != null && radio.name.isNotEmpty && ssid.isNotEmpty
        ? prefs.getString(_setupRadioKey(ssid))
        : null;
    // A .local name and an IP address can be shortcuts to the same frame.
    final writes = <Future<bool>>[];
    for (final key in _wakeKeys(prefs, device, frameId)) {
      if (radio == null) {
        if (prefs.containsKey(key)) writes.add(prefs.remove(key));
        continue;
      }
      final saved = _readTarget(prefs, key);
      final old = saved?.frameId == frameId ? saved : null;
      final mac = radio.mac ?? old?.mac ?? '';
      final sameRadio = old?.mac == mac && old?.mode == radio.mode;
      final target = (
        frameId: frameId,
        mac: mac,
        localId: setupId ?? (sameRadio ? old!.localId : ''),
        mode: radio.mode,
        name: radio.name.isEmpty && sameRadio ? old!.name : radio.name,
      );
      if (saved != target) {
        writes.add(prefs.setStringList(key, _targetValues(target)));
      }
    }
    if (setupId != null) writes.add(prefs.remove(_setupRadioKey(ssid)));
    await Future.wait(writes);
  }

  /// Saves the built-in radio [name] of a frame the app never talked to
  /// itself, such as one added from the server. What the frame said comes
  /// first. Returns what is saved now.
  static Future<WakeTarget?> learnWakeRadio(
    Device device, {
    required String name,
    required String localId,
  }) async {
    final prefs = await SharedPreferences.getInstance();
    final saved = wakeTarget(prefs, device);
    final known = saved == null
        // Forgotten on purpose, until the frame tells its new one
        ? prefs.containsKey(_wakeKey(device))
        : saved.name.isNotEmpty ||
              saved.mac.isNotEmpty ||
              saved.localId.isNotEmpty;
    // Removed meanwhile, it must leave nothing behind
    final listed = (prefs.getStringList(_key) ?? const []).any(
      (s) => Device.fromJson(jsonDecode(s) as Map<String, dynamic>) == device,
    );
    if (known || !listed || device.id.isEmpty) return saved;
    final target = (
      frameId: device.id,
      mac: '',
      localId: localId,
      mode: WakeMode.pulse,
      name: name,
    );
    await prefs.setStringList(_wakeKey(device), _targetValues(target));
    return target;
  }

  static Future<void> rememberModule(
    Device device,
    WakeTarget target,
    String id,
  ) async {
    final prefs = await SharedPreferences.getInstance();
    if (wakeTarget(prefs, device) == target) {
      await prefs.setStringList(
        _wakeKey(device),
        _targetValues((
          frameId: target.frameId,
          mac: target.mac,
          localId: id,
          mode: target.mode,
          name: target.name,
        )),
      );
    }
  }

  /// Drop the old radio destination immediately. Keep only the frame ID
  /// so a successful readback can refresh all of its saved shortcuts.
  static Future<void> invalidateWakeTarget(
    Device device,
    String frameId,
  ) async {
    final prefs = await SharedPreferences.getInstance();
    await Future.wait([
      for (final key in _wakeKeys(prefs, device, frameId))
        if (prefs.containsKey(key)) prefs.setStringList(key, [frameId]),
    ]);
  }

  static Future<void> clearWakeTarget(Device device, {String? frameId}) async {
    final prefs = await SharedPreferences.getInstance();
    await cacheWakeRadio(
      device,
      frameId ?? wakeTarget(prefs, device)?.frameId ?? '',
      null,
    );
  }

  /// A WiFi mode switch changes the address of the same physical frame.
  static Future<void> moveDevice(
    Device old,
    Device next,
    String frameId,
  ) async {
    final prefs = await SharedPreferences.getInstance();
    final target = wakeTarget(prefs, old);
    final picture = await FramePictures.load(old);
    final hangs = shape(prefs, old), kept = panel(prefs, old);
    final charge = battery(prefs, old), runs = firmware(prefs, old);
    await removeDevice(old);
    await addDevice(next);
    if (picture case (:final picture, :final at)?) {
      await FramePictures.save(next, picture, at: at);
    }
    if (hangs != null) await rememberShape(next, hangs);
    if (kept != null) await rememberPanel(next, kept);
    if (charge != null) await rememberBattery(next, charge);
    if (runs != null) await rememberFirmware(next, runs);
    if (target != null && frameId.isNotEmpty && target.frameId == frameId) {
      await prefs.setStringList(_wakeKey(next), _targetValues(target));
    } else {
      await prefs.remove(_wakeKey(next));
    }
  }

  static Future<void> removeDevice(Device device) async {
    await _change((devices) => devices.remove(device));
    final prefs = await SharedPreferences.getInstance();
    await prefs.remove(_wakeKey(device));
    await prefs.remove(_shapeKey(device));
    await prefs.remove(_panelKey(device));
    await prefs.remove(_batteryKey(device));
    await prefs.remove(_firmwareKey(device));
    await _secure.delete(key: _passwordKey(device));
    await _secure.delete(key: _hotspotPasswordKey(device));
    await FramePictures.remove(device);
  }
}
