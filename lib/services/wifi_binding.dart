import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

/// Sends the app's traffic over WiFi (true) or the default network (false).
/// Tests swap in a recorder.
typedef WifiBinder = Future<void> Function(bool wifiOnly);

/// On Android a frame's hotspot has no internet, so it isn't the default
/// network and requests to the frame would go out over mobile data instead.
/// Binds to the WiFi network connected now (MainActivity.bindToWifi); with
/// none, the app stays on the default network.
Future<void> bindAndroidToWifi(bool wifiOnly) async {
  if (!Platform.isAndroid) return;
  try {
    await const MethodChannel(
      'espframe/wifi',
    ).invokeMethod<bool>('bindToWifi', {'wifiOnly': wifiOnly});
  } on PlatformException catch (e) {
    debugPrint('Binding to WiFi failed: $e');
  }
}

/// The app's WiFi binding, shared by whoever needs the hotspot (discovery's
/// probe, the connected frame): bound while anyone holds it, so one letting
/// go doesn't unbind it under another.
/// Whether the app is bound to a WiFi network (MainActivity.isBound); true
/// where there is no binding to wait for
Future<bool> androidWifiBound() async {
  if (!Platform.isAndroid) return true;
  try {
    return await const MethodChannel(
          'espframe/wifi',
        ).invokeMethod<bool>('isBound') ??
        true;
  } on PlatformException {
    return true;
  }
}

class WifiBinding {
  WifiBinding([
    this._bind = bindAndroidToWifi,
    this._isBound = androidWifiBound,
  ]);

  static final shared = WifiBinding();

  final WifiBinder _bind;
  final Future<bool> Function() _isBound;

  /// Waits, up to [timeout], for the binding to a WiFi network: a hotspot just
  /// joined may give the phone its address only after the join completes
  /// (Android 7-9), and a request sent before goes out the default network.
  /// False when it never came.
  Future<bool> waitUntilBound({
    Duration timeout = const Duration(seconds: 10),
    Duration step = const Duration(milliseconds: 500),
  }) async {
    for (var waited = Duration.zero; ; waited += step) {
      if (await _isBound()) return true;
      if (waited >= timeout) return false;
      await Future<void>.delayed(step);
    }
  }

  final _holders = <Object>{};

  bool isHeldBy(Object holder) => _holders.contains(holder);

  /// Binds again for each new holder: it may need the WiFi network joined
  /// since the binding was made (a frame's hotspot)
  Future<void> hold(Object holder) async {
    if (_holders.add(holder) && _internetRequests == 0) await _bind(true);
  }

  Future<void> release(Object holder) async {
    if (_holders.remove(holder) && _holders.isEmpty) await _bind(false);
  }

  int _internetRequests = 0;

  /// Whether the app is off a held binding for an internet request: frame
  /// requests meanwhile go out the wrong way, so are better left for later
  bool get awayForInternet => _internetRequests > 0 && _holders.isNotEmpty;

  /// Runs [request] (an internet service) over the phone's default network:
  /// a frame's hotspot has no internet. Bound again after, if still held.
  Future<T> overInternet<T>(Future<T> Function() request) async {
    if (_internetRequests++ == 0 && _holders.isNotEmpty) await _bind(false);
    try {
      return await request();
    } finally {
      if (--_internetRequests == 0 && _holders.isNotEmpty) await _bind(true);
    }
  }
}
