import 'dart:convert';

import 'package:esp32_photoframe_app/models/device.dart';
import 'package:esp32_photoframe_app/services/saved_devices.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    FlutterSecureStorage.setMockInitialValues({});
  });

  Future<List<String>> prefsEntries() async =>
      (await SharedPreferences.getInstance()).getStringList('saved_devices')!;

  test('passwords go to secure storage, not preferences', () async {
    await SavedDevices.addDevice(
      const Device(name: 'Study', host: 'study.local', password: 'pw1'),
    );
    expect((await prefsEntries()).join(), isNot(contains('pw1')));
    final devices = await SavedDevices.load();
    expect(devices.single.password, 'pw1');
  });

  test(
    'a password kept in preferences by an older release moves over',
    () async {
      SharedPreferences.setMockInitialValues({
        'saved_devices': [
          jsonEncode({
            'name': 'A',
            'host': 'a.local',
            'port': 80,
            'password': 'old',
          }),
          jsonEncode({'name': 'B', 'host': 'b.local', 'port': 80}),
        ],
      });
      FlutterSecureStorage.setMockInitialValues({
        'frame_password:b.local:80': 'moved-earlier',
      });

      final devices = await SavedDevices.load();
      expect(devices.map((d) => d.password), ['old', 'moved-earlier']);
      expect((await prefsEntries()).join(), isNot(contains('old')));
      // And it stays moved
      expect((await SavedDevices.load()).map((d) => d.password), [
        'old',
        'moved-earlier',
      ]);
    },
  );

  test('removing a frame removes its password', () async {
    const d = Device(name: 'A', host: 'a.local', password: 'pw');
    await SavedDevices.addDevice(d);
    await SavedDevices.removeDevice(d);
    await SavedDevices.addDevice(const Device(name: 'A', host: 'a.local'));
    expect((await SavedDevices.load()).single.password, '');
  });
}
