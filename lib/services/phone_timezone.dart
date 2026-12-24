import 'package:flutter/services.dart';

import '../data/timezones.dart';

/// What a frame starts with; anything else was chosen for it
const defaultTimezoneRule = 'UTC0';

/// This phone's IANA time zone (such as Asia/Taipei), empty when the frame's
/// rule for it is unknown
Future<String> phoneTimezone() async {
  try {
    final name = await const MethodChannel(
      'espframe/timezone',
    ).invokeMethod<String>('name');
    final zone = zoneAliases[name] ?? name;
    return timezones.containsKey(zone) ? zone! : '';
  } on MissingPluginException {
    return '';
  } on PlatformException {
    return '';
  }
}

/// A name for [rule], which many zones may share: [preferred] when it fits,
/// else the first, else the rule itself
String zoneForRule(String rule, {String preferred = ''}) {
  if (timezones[preferred] == rule) return preferred;
  if (rule == defaultTimezoneRule) return 'Etc/UTC';
  for (final zone in timezones.entries) {
    if (zone.value == rule) return zone.key;
  }
  return rule;
}

/// Zones whose name has every word of [query], in any order
List<String> searchZones(String query) {
  final words = query.toLowerCase().split(RegExp(r'[\s_/]+'));
  return [
    for (final name in timezones.keys)
      if (words.every(name.toLowerCase().contains)) name,
  ];
}
