const _zone = r'(?:<[^>]+>|[A-Za-z]{3,})';
const _offset = r'([+-]?\d{1,2}(?::\d{2}){0,2})';
final _rule = RegExp('^$_zone$_offset(?:$_zone$_offset?(?:,.*)?)?\$');
final _daylight = RegExp('^$_zone$_offset$_zone');

/// A POSIX time zone rule as people write it: `CST-8` is UTC+8. Null when
/// [rule] isn't one.
String? timezoneLabel(String rule) {
  final match = _rule.firstMatch(rule.trim());
  if (match == null) return null;
  var east = _minutesEast(match[1]!);
  // Ireland's names summer time first, then winter as the exception
  final other = match[2] == null ? east : _minutesEast(match[2]!);
  if (other < east) east = other;
  final hours = east.abs() ~/ 60, minutes = east.abs() % 60;
  final offset = east == 0
      ? 'UTC'
      : 'UTC${east > 0 ? '+' : '\u2212'}$hours'
            '${minutes == 0 ? '' : ':${'$minutes'.padLeft(2, '0')}'}';
  return _daylight.hasMatch(rule.trim())
      ? '$offset, with daylight saving'
      : offset;
}

/// POSIX counts westwards
int _minutesEast(String offset) {
  final parts = offset.replaceFirst(RegExp('^[+-]'), '').split(':');
  final minutes =
      int.parse(parts[0]) * 60 + (parts.length > 1 ? int.parse(parts[1]) : 0);
  return offset.startsWith('-') ? minutes : -minutes;
}
