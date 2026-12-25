import 'package:esp32_photoframe_app/data/timezones.dart';
import 'package:esp32_photoframe_app/services/timezone_label.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('POSIX rules read as offsets from UTC', () {
    const labels = {
      'UTC0': 'UTC',
      'CST-8': 'UTC+8',
      'IST-5:30': 'UTC+5:30',
      '<-03>3': 'UTC\u22123',
      '<+1245>-12:45<+1345>,M9.5.0/2:45,M4.1.0/3:45':
          'UTC+12:45, with daylight saving',
      'EST5EDT,M3.2.0,M11.1.0': 'UTC\u22125, with daylight saving',
      'GMT0BST,M3.5.0/1,M10.5.0': 'UTC, with daylight saving',
      // Ireland's rule names its summer time first
      'IST-1GMT0,M10.5.0,M3.5.0/1': 'UTC, with daylight saving',
      // Not rules, so nothing is made up about them
      'GMT-0530': null,
      'IST-5:3': null,
      'CST-8 (Taipei)': null,
      '': null,
      'Asia/Taipei': null,
    };
    labels.forEach((rule, label) => expect(timezoneLabel(rule), label));
  });

  test('every zone the app offers has a label', () {
    for (final MapEntry(key: zone, value: rule) in timezones.entries) {
      expect(timezoneLabel(rule), isNotNull, reason: '$zone $rule');
    }
  });
}
