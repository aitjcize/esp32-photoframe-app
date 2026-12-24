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

  test('the rule for the zone the phone names', () async {
    for (final (name, rule) in [
      ('Asia/Taipei', 'CST-8'),
      ('Asia/Calcutta', 'IST-5:30'), // listed as Asia/Kolkata
      ('Mars/Olympus', null),
    ]) {
      messenger.setMockMethodCallHandler(channel, (_) async => name);
      expect(await phoneTimezoneRule(), rule);
    }
    messenger.setMockMethodCallHandler(channel, null);
    expect(await phoneTimezoneRule(), null); // no native side
  });

  test('every alias leads to a listed zone', () {
    for (final zone in zoneAliases.values) {
      expect(timezones, contains(zone));
    }
  });
}
