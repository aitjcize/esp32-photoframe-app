import 'dart:io';

import 'package:flutter/services.dart';
import 'package:wifi_iot/wifi_iot.dart';
import 'package:wifi_scan/wifi_scan.dart';

import 'wifi_save.dart';

/// The phone's side of frames' hotspots (esp32-photoframe #90): joining one
/// to reach its frame, leaving it, and seeing which are up. Android only for
/// now. Tests swap in a fake.
class HotspotWifi {
  const HotspotWifi();

  static const shared = HotspotWifi();

  /// Whether this phone joins frames' hotspots by itself
  bool get canJoin => Platform.isAndroid;

  /// Joins [ssid] for this app only: Android asks once, then remembers the
  /// app may, and a phone that can be on two WiFi networks keeps its own for
  /// the internet. True when the phone is on it.
  Future<bool> join(String ssid, String password) async {
    if (!Platform.isAndroid) return false;
    try {
      // Android 10-12 needs location for the request, and wifi_iot makes it
      // on a worker thread where a refusal crashes the app: asked first
      if (await WiFiScan.instance.canGetScannedResults() !=
          CanGetScannedResults.yes) {
        return false;
      }
      if (await WiFiForIoTPlugin.getSSID() == ssid) return true;
      return await WiFiForIoTPlugin.connect(
        ssid,
        password: password,
        security: NetworkSecurity.WPA,
        joinOnce: true,
        withInternet: false,
      );
    } on PlatformException {
      return false;
    }
  }

  /// Whether the phone is on [ssid] already (joined from WiFi settings)
  Future<bool> isOn(String ssid) async {
    if (!Platform.isAndroid) return false;
    try {
      if (await WiFiScan.instance.canGetScannedResults() !=
          CanGetScannedResults.yes) {
        return false;
      }
      return await WiFiForIoTPlugin.getSSID() == ssid;
    } on PlatformException {
      return false;
    }
  }

  /// Leaves the hotspot [join] joined, so the phone returns to its networks
  Future<void> leave(String? ssid) async {
    if (Platform.isAndroid) await leaveFrameNetwork(ssid);
  }

  /// The WiFi networks the phone sees, or null when it can't scan (no
  /// location permission, WiFi off)
  Future<Set<String>?> visibleSsids() async {
    if (!Platform.isAndroid) return null;
    try {
      final scanner = WiFiScan.instance;
      if (await scanner.canGetScannedResults() != CanGetScannedResults.yes) {
        return null;
      }
      // Android throttles scans; a refused one leaves the last results
      if (await scanner.canStartScan() == CanStartScan.yes) {
        await scanner.startScan();
      }
      final results = await scanner.getScannedResults();
      return results.map((ap) => ap.ssid).toSet();
    } on PlatformException {
      return null;
    }
  }
}

/// Leaves a frame's hotspot joined with WiFiForIoTPlugin.connect(). Android
/// 10+ drops only the network this app requested; before, disconnect() drops
/// whatever the phone is on, so only while that is still [ssid].
Future<void> leaveFrameNetwork(String? ssid) async {
  if (await androidSdkInt() < 29 && await WiFiForIoTPlugin.getSSID() != ssid) {
    return;
  }
  await WiFiForIoTPlugin.disconnect();
}
