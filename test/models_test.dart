import 'package:esp32_photoframe_app/models/album.dart';
import 'package:esp32_photoframe_app/models/config.dart';
import 'package:esp32_photoframe_app/models/device.dart';
import 'package:esp32_photoframe_app/services/cron.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('Album and PhotoInfo', () {
    test('an album without enabled is enabled', () {
      final a = Album.fromJson({'name': 'Trips'});
      expect((a.name, a.enabled), ('Trips', true));
      expect(Album.fromJson({'name': 'X', 'enabled': false}).enabled, isFalse);
    });

    test('a photo path joins album and filename', () {
      final p = PhotoInfo.fromJson({
        'filename': 'a.epdgz',
        'album': 'Trips',
        'thumbnail': 'a.jpg',
      });
      expect(p.filepath, 'Trips/a.epdgz');
      expect(p.thumbnail, 'a.jpg');
      final empty = PhotoInfo.fromJson({});
      expect((empty.filename, empty.album, empty.thumbnail), ('', '', null));
    });
  });

  group('Device', () {
    test('frames are the same by host and port, not name or password', () {
      const a = Device(name: 'A', host: 'h', password: 'x');
      const b = Device(name: 'B', host: 'h');
      expect(a, b);
      expect(a.hashCode, b.hashCode);
      expect(a, isNot(const Device(name: 'A', host: 'h', port: 81)));
      expect(a, isNot(const Device(name: 'A', host: 'g')));
      expect(a == Object(), isFalse);
    });

    test('hotspot frames share an address, and their hotspot tells them '
        'apart (esp32-photoframe #90)', () {
      const a = Device(name: 'A', host: kHotspotHost, hotspotSsid: 'X');
      expect(a, isNot(const Device(name: 'A', host: kHotspotHost)));
      expect(a, const Device(name: 'B', host: kHotspotHost, hotspotSsid: 'X'));
      expect(a.onlineKey, isNot(kHotspotHost));
      expect(const Device(name: 'A', host: 'h').onlineKey, 'h');
      final json = const Device(
        name: 'A',
        host: kHotspotHost,
        hotspotSsid: 'X',
        hotspotPassword: 'p',
      ).toJson();
      final back = Device.fromJson(json);
      expect((back.hotspotSsid, back.hotspotPassword), ('X', 'p'));
      expect(back.canJoinHotspot, isTrue);
      expect(a.canJoinHotspot, isFalse); // no password known
    });

    test('a frame\'s hotspot is named from its id, as the firmware does', () {
      expect(hotspotSsidFor('3c84271a2b3c'), 'PhotoFrame - A2B3C');
      expect(hotspotSsidFor('short'), '');
    });

    test('baseUrl includes the port', () {
      expect(
        const Device(name: 'A', host: 'h', port: 8080).baseUrl,
        'http://h:8080',
      );
    });

    test('fromJson defaults the port to 80', () {
      expect(Device.fromJson({'name': 'A', 'host': 'h'}).port, 80);
    });
  });

  group('SystemInfo, BatteryInfo, SensorInfo', () {
    test('missing fields fall back to empty and zero', () {
      final s = SystemInfo.fromJson({});
      expect(s.deviceName, '');
      expect(s.displayWidth, 0);
      expect(s.displayType, '');
      expect(s.isGrayscale, isFalse);
      expect(s.storageUsedPercent, 0);
      final b = BatteryInfo.fromJson({});
      expect([b.voltage, b.level], [0, 0]);
      expect(
        [b.charging, b.usbConnected, b.batteryConnected],
        [false, false, false],
      );
      expect(SensorInfo.fromJson({}), isNull);
      expect(
        SensorInfo.fromJson({'temperature': null, 'humidity': null}),
        isNull,
      );
    });

    test('where pictures are kept', () {
      SystemInfo info(bool card, bool inserted, bool flash) =>
          SystemInfo.fromJson({
            'has_sdcard': card,
            'sdcard_inserted': inserted,
            'has_flash_storage': flash,
          });
      expect(info(true, true, false).storage, FrameStorage.sdCard);
      expect(info(true, false, true).storage, FrameStorage.flash);
      expect(info(true, false, false).storage, FrameStorage.missingCard);
      expect(info(true, false, false).keepsPictures, isFalse);
      expect(info(false, false, false).storage, FrameStorage.none);
      expect(info(false, false, false).keepsPictures, isFalse);
      // Older firmware
      expect(SystemInfo.fromJson({}).keepsPictures, isTrue);
    });

    test('numbers may come as doubles', () {
      final s = SystemInfo.fromJson({'width': 800.0, 'storage_used': 5.0});
      expect(s.displayWidth, 800);
      final b = BatteryInfo.fromJson({
        'battery_voltage': 4100.0,
        'battery_level': 99.0,
        'charging': true,
        'usb_connected': true,
        'battery_connected': true,
      });
      expect([b.voltage, b.level], [4100, 99]);
      expect(
        [b.charging, b.usbConnected, b.batteryConnected],
        [true, true, true],
      );
      expect(
        SensorInfo.fromJson({'temperature': 21, 'humidity': 40})!.temperature,
        21.0,
      );
    });
  });

  group('DeviceConfig', () {
    test('rotate_schedules only from firmware that has them', () {
      expect(DeviceConfig.fromJson({}).rotateSchedules, isNull);
      final c = DeviceConfig.fromJson({
        'rotate_schedules': [
          {
            'id': '00000000',
            'cron': ['0 8 *'],
          },
          'junk',
        ],
      });
      expect(c.rotateSchedules, [
        {
          'id': '00000000',
          'cron': ['0 8 *'],
        },
      ]);
    });

    test('an empty config has the firmware defaults', () {
      final c = DeviceConfig.fromJson({});
      expect(c.displayOrientation, 'landscape');
      expect(c.rotateCron, ['0 */12 *']);
      expect(c.supportsCron, isFalse);
      expect(c.supportsStaticIp, isFalse);
      expect(c.ipMode, 'dhcp');
      expect(c.staticNetmask, '255.255.255.0');
      expect(c.rotationMode, 'storage');
      expect(c.sdRotationMode, 'sequential');
      expect(c.httpAuthEnabled, isNull);
    });

    test('legacy rotate_interval becomes a cron schedule', () {
      final c = DeviceConfig.fromJson({'rotate_interval': 3600});
      expect(c.rotateCron, [intervalToCron(3600)]);
      expect(c.supportsCron, isFalse);
    });

    test('rotate_cron wins over rotate_interval and marks cron support', () {
      final c = DeviceConfig.fromJson({
        'rotate_cron': ['0 8 *', 30],
        'rotate_interval': 3600,
      });
      expect(c.rotateCron, ['0 8 *', '30']);
      expect(c.supportsCron, isTrue);
    });

    test('static IP settings are read when the firmware has them', () {
      final c = DeviceConfig.fromJson({
        'ip_mode': 'static',
        'static_ip': '192.168.1.50',
        'static_netmask': '',
        'static_gateway': '192.168.1.1',
        'dns_server': '1.1.1.1',
        'display_rotation_deg': 180.0,
        'sleep_schedule_start': 1320,
        'sleep_schedule_end': 420,
      });
      expect(c.supportsStaticIp, isTrue);
      expect(c.ipMode, 'static');
      expect(c.staticIp, '192.168.1.50');
      // An empty netmask falls back to /24.
      expect(c.staticNetmask, '255.255.255.0');
      expect(c.staticGateway, '192.168.1.1');
      expect(c.dnsServer, '1.1.1.1');
      expect(c.displayRotationDeg, 180);
      expect((c.sleepScheduleStart, c.sleepScheduleEnd), (1320, 420));
      expect(
        DeviceConfig.fromJson({'static_netmask': '255.255.0.0'}).staticNetmask,
        '255.255.0.0',
      );
    });
  });

  group('schedule descriptions', () {
    for (final (cron, text) in [
      ('0 */12 *', 'Rotate every 12 hours, every day'),
      ('0 * *', 'Rotate every hour, every day'),
      ('*/15 8-20 *', 'Rotate every 15 minutes, 8 AM–8 PM, every day'),
      ('* * *', 'Rotate every minute, every day'),
      ('0 8-17 1-5', 'Rotate every hour, 8 AM–5 PM, weekdays'),
      ('0 6-22/2 6,0', 'Rotate every 2 hours, 6 AM–10 PM, weekends'),
      ('30 7,19 *', 'Rotate at 7:30 AM, 7:30 PM, every day'),
      ('0 0,12 1,3,5', 'Rotate at 12:00 AM, 12:00 PM, Mon, Wed, Fri'),
      ('5 */2 *', 'Custom: 5 */2 *'),
      ('nonsense', 'Custom: nonsense'),
    ]) {
      test('"$cron" reads "$text"', () {
        expect(describeCard(cardFromCron(cron)), text);
      });
    }

    test('a custom day set of all seven days reads every day', () {
      final card = cardFromCron('0 8 1-5')
        ..daysMode = 'custom'
        ..customDays = {0, 1, 2, 3, 4, 5, 6};
      expect(describeCard(card), endsWith('every day'));
    });

    test('a schedule summary counts the extra rules', () {
      expect(summarizeSchedule([]), 'No schedule');
      expect(summarizeSchedule(['0 8 *']), 'Rotate at 8:00 AM, every day');
      expect(
        summarizeSchedule(['0 8 *', '0 20 *', '0 12 *']),
        'Rotate at 8:00 AM, every day  (+2 more)',
      );
    });

    test('no rules is one default card', () {
      expect(cardsFromCron(null), hasLength(1));
      expect(cardsFromCron([]), hasLength(1));
      expect(cardsFromCron(['0 8 *', '0 9 *']), hasLength(2));
    });
  });

  test('upside down is from how the board is meant to hang', () {
    expect(isUpsideDown(180, 'seeedstudio_reterminal_e1002'), isTrue);
    expect(isUpsideDown(0, 'seeedstudio_reterminal_e1002'), isFalse);
    expect(isUpsideDown(180, 'waveshare_photopainter_73'), isFalse);
    expect(isUpsideDown(0, 'waveshare_photopainter_73'), isTrue);
    expect(isUpsideDown(180, 'paperlesspaper_openpaper7'), isFalse);
    expect(isUpsideDown(0, 'paperlesspaper_openpaper7'), isTrue);
    // Not said by the frame, or a board its server doesn't know
    final config = DeviceConfig.fromJson(const {});
    expect(
      isUpsideDown(config.displayRotationDeg, 'waveshare_photopainter_73'),
      isFalse,
    );
    expect(isUpsideDown(180, ''), isFalse);
  });
}
