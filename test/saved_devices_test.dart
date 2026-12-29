import 'dart:convert';
import 'dart:typed_data';

import 'package:esp32_photoframe_app/models/device.dart';
import 'package:esp32_photoframe_app/services/frame_panel.dart';
import 'package:esp32_photoframe_app/services/frame_pictures.dart';
import 'package:esp32_photoframe_app/services/saved_devices.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'support/fake_picture_files.dart';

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

  test('hotspot frames are kept apart, their hotspot passwords secure '
      '(esp32-photoframe #90)', () async {
    for (final (id, pw) in [('AAAAA', 'pa'), ('BBBBB', 'pb')]) {
      await SavedDevices.addDevice(
        Device(
          name: id,
          host: kHotspotHost,
          password: 'api-$id',
          hotspotSsid: 'PhotoFrame - $id',
          hotspotPassword: pw,
        ),
      );
    }
    expect((await prefsEntries()).join(), isNot(contains('pa')));
    final devices = await SavedDevices.load();
    expect(devices.map((d) => (d.password, d.hotspotPassword)), [
      ('api-AAAAA', 'pa'),
      ('api-BBBBB', 'pb'),
    ]);
    await SavedDevices.removeDevice(devices.first);
    await SavedDevices.addDevice(
      const Device(
        name: 'A',
        host: kHotspotHost,
        hotspotSsid: 'PhotoFrame - AAAAA',
      ),
    );
    final again = await SavedDevices.load();
    expect(again.map((d) => d.hotspotPassword), ['pb', '']);
  });

  test('a hotspot frame of unknown identity is kept beside an identified '
      'one: the shared address says nothing of which frame it is', () async {
    await SavedDevices.addDevice(
      const Device(name: 'Old', host: kHotspotHost, password: 'x'),
    );
    await SavedDevices.addDevice(
      const Device(
        name: 'Booth',
        host: kHotspotHost,
        hotspotSsid: 'PhotoFrame - 15790',
        hotspotPassword: 'p',
      ),
    );
    final devices = await SavedDevices.load();
    expect(devices.map((d) => (d.name, d.password)), [
      ('Old', 'x'),
      ('Booth', ''),
    ]);
  });

  test('changes made at the same time all count', () async {
    const a = Device(name: 'A', host: 'a.local');
    const b = Device(name: 'B', host: 'b.local');
    const c = Device(name: 'C', host: 'c.local', password: 'c');
    await SavedDevices.addDevice(a);
    await Future.wait([
      SavedDevices.addSetUp(
        b,
        SystemInfo.fromJson({'device_name': 'B', 'device_id': 'aabbccd1a2b3'}),
      ),
      SavedDevices.addDevice(b.copyWith(password: 'b')),
      SavedDevices.removeDevice(a),
      SavedDevices.addDevice(c),
    ]);
    final saved = await SavedDevices.load();
    expect(saved, unorderedEquals([b, c]));
    expect({for (final d in saved) d.password}, {'b', 'c'});
  });

  test('a frame just set up is kept with its firmware version', () async {
    const d = Device(name: 'A', host: 'a.local');
    await SavedDevices.addSetUp(d, SystemInfo.fromJson({'version': 'v2.28.0'}));
    final prefs = await SharedPreferences.getInstance();
    expect(SavedDevices.firmware(prefs, d)?.version, 'v2.28.0');
  });

  test('removing a frame removes its password', () async {
    const d = Device(name: 'A', host: 'a.local', password: 'pw');
    await SavedDevices.addDevice(d);
    await SavedDevices.removeDevice(d);
    await SavedDevices.addDevice(const Device(name: 'A', host: 'a.local'));
    expect((await SavedDevices.load()).single.password, '');
  });

  test('the picture goes with its frame', () async {
    useMemoryForFramePictures();
    const lan = Device(name: 'A', host: 'a.local');
    const moved = Device(
      name: 'A',
      host: kHotspotHost,
      hotspotSsid: 'PhotoFrame - 1',
    );
    final picture = Uint8List.fromList([1, 2]);
    await SavedDevices.addDevice(lan);
    final at = DateTime.utc(2027, 1, 2, 3, 4, 5);
    await FramePictures.save(lan, picture, at: at);
    await SavedDevices.rememberShape(lan, 0.6);
    const panel = FramePanel(
      width: 800,
      height: 480,
      portrait: true,
      displayType: 'gc4',
    );
    await SavedDevices.rememberPanel(lan, panel);
    await SavedDevices.rememberBattery(lan, FrameBattery.of(70, true, at));
    await SavedDevices.rememberFirmware(lan, FrameFirmware.of('v2.28.0', at)!);
    await SavedDevices.moveDevice(lan, moved, '');
    expect(await FramePictures.load(lan), isNull);
    final prefs = await SharedPreferences.getInstance();
    expect(SavedDevices.shape(prefs, lan), isNull);
    expect(SavedDevices.shape(prefs, moved), 0.6);
    expect(SavedDevices.panel(prefs, lan), isNull);
    expect(SavedDevices.panel(prefs, moved)?.toJson(), panel.toJson());
    expect(SavedDevices.battery(prefs, lan), isNull);
    final battery = SavedDevices.battery(prefs, moved)!;
    expect((battery.level, battery.charging, battery.at), (70, true, at));
    expect(SavedDevices.firmware(prefs, lan), isNull);
    final runs = SavedDevices.firmware(prefs, moved)!;
    expect((runs.version, runs.at), ('v2.28.0', at));
    final kept = await FramePictures.load(moved);
    expect(kept?.picture, picture);
    expect(kept?.at.toUtc(), at);
    await SavedDevices.removeDevice(moved);
    expect(await FramePictures.load(moved), isNull);
    expect(SavedDevices.shape(prefs, moved), isNull);
    expect(SavedDevices.panel(prefs, moved), isNull);
    expect(SavedDevices.battery(prefs, moved), isNull);
    expect(SavedDevices.firmware(prefs, moved), isNull);
  });
}
