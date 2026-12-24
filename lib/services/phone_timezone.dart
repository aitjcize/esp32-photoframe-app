import 'package:flutter/services.dart';

import '../data/timezones.dart';

/// This phone's time zone as the POSIX rule a frame stores, null when unknown
Future<String?> phoneTimezoneRule() async {
  try {
    final name = await const MethodChannel(
      'espframe/timezone',
    ).invokeMethod<String>('name');
    return timezones[zoneAliases[name] ?? name];
  } on MissingPluginException {
    return null;
  } on PlatformException {
    return null;
  }
}
