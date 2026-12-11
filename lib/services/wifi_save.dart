import 'package:flutter/services.dart';

/// Asks Android to save a WiFi network, for the phone to rejoin it by itself
/// (MainActivity.saveNetwork). Android shows its own prompt; true once the
/// network is saved.
Future<bool> saveWifiNetwork(String ssid, String? password) async {
  try {
    return await const MethodChannel('espframe/wifi').invokeMethod<bool>(
          'saveNetwork',
          {'ssid': ssid, 'password': password},
        ) ??
        false;
  } on MissingPluginException {
    return false;
  } on PlatformException {
    return false;
  }
}

/// The phone's Android API level (MainActivity), 0 when unknown
Future<int> androidSdkInt() async {
  try {
    return await const MethodChannel(
          'espframe/wifi',
        ).invokeMethod<int>('sdkInt') ??
        0;
  } on MissingPluginException {
    return 0;
  } on PlatformException {
    return 0;
  }
}
