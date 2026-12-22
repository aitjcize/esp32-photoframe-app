import 'dart:convert';

import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../models/bluetooth_wake.dart';
import '../models/device.dart';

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

  static Future<void> addDevice(Device device) async {
    final devices = await load();
    // Update existing or add new
    final index = devices.indexWhere((d) => d == device);
    if (index >= 0) {
      devices[index] = device;
    } else {
      devices.add(device);
    }
    await save(devices);
  }

  // Separate from the device list so password saves and config refreshes
  // can't overwrite one another's changes.
  static String _wakeKey(Device device) => 'bluetooth_wake:${_id(device)}';

  static WakeTarget? wakeTarget(SharedPreferences prefs, Device device) {
    final values = prefs.getStringList(_wakeKey(device));
    if (values == null || values.length != 3) return null;
    return (frameId: values[0], mac: values[1], localId: values[2]);
  }

  static Future<void> checkWakeIdentity(Device device, String frameId) async {
    final prefs = await SharedPreferences.getInstance();
    final target = wakeTarget(prefs, device);
    if (target != null && target.frameId != frameId) {
      await prefs.remove(_wakeKey(device));
    }
  }

  static Future<void> cacheWakeConfig(
    Device device,
    String frameId,
    BluetoothWakeConfig? config,
  ) async {
    final prefs = await SharedPreferences.getInstance();
    final old = wakeTarget(prefs, device);
    if (config == null || !config.enabled) {
      if (old != null) await prefs.remove(_wakeKey(device));
    } else if (old?.frameId != frameId || old?.mac != config.mac) {
      await prefs.setStringList(_wakeKey(device), [frameId, config.mac, '']);
    }
  }

  static Future<void> rememberModule(
    Device device,
    WakeTarget target,
    String id,
  ) async {
    final prefs = await SharedPreferences.getInstance();
    if (wakeTarget(prefs, device) == target) {
      await prefs.setStringList(_wakeKey(device), [
        target.frameId,
        target.mac,
        id,
      ]);
    }
  }

  static Future<void> clearWakeTarget(Device device) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.remove(_wakeKey(device));
  }

  static Future<void> removeDevice(Device device) async {
    final devices = await load();
    devices.removeWhere((d) => d == device);
    await save(devices);
    await clearWakeTarget(device);
    await _secure.delete(key: _passwordKey(device));
    await _secure.delete(key: _hotspotPasswordKey(device));
  }
}
