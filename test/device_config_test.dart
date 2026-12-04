import 'package:esp32_photoframe_app/models/config.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  // The firmware's display_mirror setting is gone (the panel choice on the
  // frame handles the ES103TC1, #161); a frame that still reports it is fine.
  test('a leftover display_mirror key is ignored', () {
    final c = DeviceConfig.fromJson({
      'display_mirror': true,
      'device_name': 'f',
    });
    expect(c.deviceName, 'f');
  });

  // Firmware auto update: the switch shows only for firmware that reports the
  // setting.
  group('DeviceConfig.autoUpdate', () {
    test('reads true and false', () {
      expect(DeviceConfig.fromJson({'auto_update': true}).autoUpdate, isTrue);
      expect(DeviceConfig.fromJson({'auto_update': false}).autoUpdate, isFalse);
    });

    test('is null on firmware without the setting', () {
      expect(DeviceConfig.fromJson({}).autoUpdate, isNull);
    });
  });
}
