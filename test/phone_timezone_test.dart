import 'package:esp32_photoframe_app/data/timezones.dart';
import 'package:esp32_photoframe_app/services/phone_timezone.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel('espframe/timezone');
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  tearDown(() => messenger.setMockMethodCallHandler(channel, null));

  test('the phone\'s zone, by the name the table has', () async {
    for (final (reported, zone) in [
      ('Asia/Taipei', 'Asia/Taipei'),
      ('Asia/Calcutta', 'Asia/Kolkata'),
      ('Mars/Olympus', ''),
    ]) {
      messenger.setMockMethodCallHandler(channel, (_) async => reported);
      expect(await phoneTimezone(), zone);
    }
    messenger.setMockMethodCallHandler(channel, null);
    expect(await phoneTimezone(), ''); // no native side
  });

  test('every alias leads to a listed zone', () {
    for (final zone in zoneAliases.values) {
      expect(timezones, contains(zone));
    }
  });

  test('a rule is named after the preferred zone when it fits', () {
    expect(zoneForRule('CST-8', preferred: 'Asia/Taipei'), 'Asia/Taipei');
    expect(timezones[zoneForRule('CST-8', preferred: 'Asia/Tokyo')], 'CST-8');
    expect(zoneForRule('UTC0'), 'Etc/UTC');
    expect(zoneForRule('ABC1'), 'ABC1');
  });

  test('search takes words in any order', () {
    expect(searchZones('york new'), ['America/New_York']);
    expect(searchZones(''), hasLength(timezones.length));
  });
}
