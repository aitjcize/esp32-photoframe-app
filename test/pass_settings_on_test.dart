import 'dart:async';

import 'package:esp32_photoframe_app/providers/device_provider.dart';
import 'package:esp32_photoframe_app/providers/server_provider.dart';
import 'package:esp32_photoframe_app/services/api_client.dart';
import 'package:esp32_photoframe_app/models/bluetooth_wake.dart';
import 'package:esp32_photoframe_app/services/frame_http_client.dart';
import 'package:esp32_photoframe_app/services/saved_devices.dart';
import 'package:esp32_photoframe_app/services/server_client.dart';
import 'package:esp32_photoframe_app/services/stored_settings.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'support/fake_frame.dart';
import 'support/fake_server.dart';
import 'support/harness.dart';

/// Settings of a frame that answers, with a server that has it.
void main() {
  late FakeFrame frame;
  late FakeServer server;
  late ServerProvider signedIn;
  late DeviceProvider provider;

  Map<String, dynamic>? sent() => server.bodies
      .whereType<Map<String, dynamic>>()
      .where((b) => b.containsKey('config'))
      .lastOrNull;
  Map<dynamic, dynamic> config() => sent()!['config'] as Map;

  setUp(() async {
    resetStorage();
    frame = FakeFrame();
    server = FakeServer()
      ..frames = [
        {'id': 4, 'name': 'Study', 'host': 'frame', 'frame_id': 'aa:bb:cc'},
      ]
      ..frameConfig = {'auto_rotate': true, 'timezone': 'old'}
      ..pushResult = 'synced';
    // As the server does: it hands the frame all of it
    server.onConfig = (body) {
      if (server.pushResult == 'synced') {
        frame.config.addAll({...body['config'] as Map<String, dynamic>});
      }
    };
    server.onRead = () {
      if (frame.unreachable) return false;
      server
        ..undelivered = false
        ..frameConfig = {...frame.config}
        ..frameProcessing = {...frame.processingSettings}
        ..framePalette = {...frame.paletteSettings};
      return true;
    };
    signedIn = ServerProvider(client: server.client, now: () => server.now);
    addTearDown(signedIn.dispose);
    await signedIn.connect('nas.local', 'admin', 'pw');
    provider = await connectedProvider(frame)
      ..saveSettings = signedIn.saveSettings;
    addTearDown(provider.dispose);
  });

  test('go through the server, on top of what the frame has now', () async {
    frame.config['timezone'] = 'changed on the frame';
    expect(await provider.updateConfig({'auto_rotate': false}), isNull);
    expect(config(), containsPair('auto_rotate', false));
    expect(config(), containsPair('timezone', 'changed on the frame'));
    expect(sent(), contains('processing_settings'));
    expect(sent(), contains('color_palette'));
    for (final own in ['wifi_ssid', 'ntp_server']) {
      expect(config(), isNot(contains(own)), reason: own);
    }
    expect(frame.patches, isEmpty);
    expect(frame.config['auto_rotate'], isFalse);
    expect(provider.config!.autoRotate, isFalse);
  });

  test('leave edits the frame has yet to get as they are', () async {
    server
      ..undelivered = true
      ..frameConfig = {'auto_rotate': true, 'timezone': 'set on the server'};
    expect(await provider.updateConfig({'auto_rotate': false}), isNull);
    expect(config(), {'auto_rotate': false, 'timezone': 'set on the server'});
    expect(provider.config!.timezone, 'set on the server');
  });

  test('take those along when only the app reaches the frame', () async {
    for (final refused in [false, true]) {
      server
        ..undelivered = true
        ..pushResult = 'auth_required'
        ..frameConfig = {
          'auto_rotate': true,
          'timezone': 'set on the server',
          'rotation_mode': 'url',
          'rotate_schedules': <Object>[],
          'wifi_ssid': 'not its business',
        }
        ..frames.single['auth_failed_at'] = refused
            ? '2027-01-01T00:00:00Z'
            : null;
      expect(await provider.updateConfig({'auto_rotate': false}), isNull);
      // Newer than the edit, the frame would never get that
      expect(frame.patches.last, {
        'auto_rotate': false,
        'timezone': 'set on the server',
        'rotate_schedules': <Object>[],
      });
    }
  });

  test('tell the frame what only it can change', () async {
    expect(await provider.updateConfig({'ntp_server': 'ntp.lan'}), isNull);
    expect(sent(), isNull);
    expect(frame.patches, [
      {'ntp_server': 'ntp.lan'},
    ]);

    await provider.updateConfig({'ntp_server': 'b', 'auto_rotate': false});
    expect(config(), containsPair('auto_rotate', false));
    expect(frame.patches.last, {'ntp_server': 'b'});
  });

  test('go to the frame itself without a server that can', () async {
    Future<void> straight(String why) async {
      final to = !provider.config!.autoRotate;
      expect(
        await provider.updateConfig({'auto_rotate': to}),
        isNull,
        reason: why,
      );
      expect(frame.config['auto_rotate'], to, reason: why);
      expect(provider.config!.autoRotate, to, reason: why);
    }

    server.pushResult = 'offline';
    await straight('it does not reach the frame');
    server.frames = [];
    await straight('it has no such frame');
    server.failing.add('GET /api/devices');
    await straight('something is wrong with it');
    server.up = false;
    await straight('it does not answer');
    await signedIn.disconnect();
    await straight('the app has none');
  });

  test('stay on the server when the frame stops answering', () async {
    server
      ..pushResult = 'offline'
      ..onConfig = (_) => frame.unreachable = true;
    final error = await provider.updateConfig({'auto_rotate': false});
    expect(error, isA<KeptOnServerException>());
    expect(provider.config!.autoRotate, isFalse, reason: 'it will be');
  });

  test('are shown as they were when the server refuses them', () async {
    server.configRefusal = 'not that';
    final seen = <bool>[];
    provider.addListener(() => seen.add(provider.config!.autoRotate));
    final error = await provider.updateConfig({'auto_rotate': false});
    expect(error, isA<ServerException>());
    expect('$error', 'not that');
    expect(seen.first, isFalse, reason: 'at once, not once it is saved');
    expect(seen.last, isTrue);
    expect(frame.patches, isEmpty);
  });

  test('changed quickly one after another are all kept', () async {
    final saved = [
      provider.updateConfig({'auto_rotate': false}),
      provider.updateConfig({'timezone': 'CET-1'}),
      provider.updateProcessing({'exposure': 1.2}),
    ];
    expect(await Future.wait(saved), everyElement(isNull));
    expect(config(), containsPair('auto_rotate', false));
    expect(config(), containsPair('timezone', 'CET-1'));
    expect(sent()!['processing_settings'], {'exposure': 1.2});
  });

  test('a new name and orientation are the server\'s too', () async {
    await provider.updateConfig({
      'device_name': 'Den',
      'display_orientation': 'portrait',
    });
    expect(server.frames.single, containsPair('name', 'Den'));
    expect(server.frames.single, containsPair('orientation', 'portrait'));
  });

  test('the frame refusing is said, and nothing of it stays', () async {
    server.frames = [];
    frame.refusals['PATCH /api/config'] = 'no';
    final error = await provider.updateConfig({'auto_rotate': false});
    expect(error, isA<ApiException>());
    expect(provider.config!.autoRotate, isTrue);
  });

  test('of a wake module and its use go together', () async {
    frame.config.addAll({
      'bt_wake_enabled': false,
      'bt_wake_pins': [1, 2],
    });
    await provider.refreshSettings();
    const wiring = {'bt_wake_gpio': 2, 'bt_wake_mode': 'pulse'};
    final error = await provider.updateConfig({
      'bt_wake_enabled': true,
      ...wiring,
    });
    expect(error, isNull);
    expect(config(), containsPair('bt_wake_enabled', true));
    expect(config().keys, isNot(contains('bt_wake_gpio')));
    expect(frame.patches.single, {'bt_wake_enabled': true, ...wiring});
    // The server asks the frame how to wake it after that
    await pumpEventQueue();
    expect(server.calls.last, 'POST /api/devices/4/refresh');
  });

  test('imported on the frame are known to the server', () async {
    final slow = Completer<void>();
    server.gates['PUT /api/devices/4/config'] = slow.future;
    final before = provider.updateConfig({'auto_rotate': false});
    await pumpEventQueue();
    final written = provider.writeToFrame(
      (api) => api.setRawConfig({'timezone': 'JST-9', 'auto_rotate': true}),
    );
    await pumpEventQueue();
    expect(frame.rawConfigs, isEmpty, reason: 'not amid another change');
    slow.complete();
    await before;
    server.gates['GET /api/devices'] = Completer<void>().future;
    await written;
    await provider.refreshSettings();
    expect(provider.config!.timezone, 'JST-9', reason: 'without the server');
    expect(provider.config!.autoRotate, isTrue);
  });

  test('imported on the frame are read by the server', () async {
    await provider.writeToFrame(
      (api) => api.setRawConfig({'timezone': 'JST-9'}),
    );
    await pumpEventQueue();
    expect(server.frameConfig, containsPair('timezone', 'JST-9'));
    expect(sent(), isNull);
  });

  test('told to the frame are not undone by what waited before', () async {
    server
      ..undelivered = true
      ..configVersion = 7
      ..frameConfig = {'auto_rotate': true, 'timezone': 'set on the server'}
      ..frames.single['auth_failed_at'] = '2027-01-01T00:00:00Z';
    await provider.updateConfig({'auto_rotate': false});
    await provider.updateConfig({'deep_sleep_enabled': false});
    expect(sent(), isNull);
    expect(frame.patches.last, {'deep_sleep_enabled': false});
    expect(frame.config['auto_rotate'], isFalse);
  });

  test(
    'told to the frame stay when the server could not pass them on',
    () async {
      server
        ..configVersion = 7
        ..pushResult = 'auth_required'
        ..onConfig = (_) => server
          ..undelivered = true
          ..configVersion = 8;
      await provider.updateConfig({'auto_rotate': false});
      await pumpEventQueue();
      // Changed back without the server, which now knows it is refused
      server.frames.single['auth_failed_at'] = '2027-01-01T00:00:00Z';
      await provider.writeToFrame(
        (api) => api.updateConfig({'auto_rotate': true}),
      );
      await provider.updateConfig({'deep_sleep_enabled': false});
      expect(frame.patches.last, {'deep_sleep_enabled': false});
      expect(frame.config['auto_rotate'], isTrue);
    },
  );

  test('that waited already are kept when the server takes too long', () async {
    server
      ..undelivered = true
      ..configVersion = 7
      ..frameConfig = {'auto_rotate': false}
      ..gates['PUT /api/devices/4/config'] = Future(() {
        frame.unreachable = true;
        throw TimeoutException('waiting');
      });
    final error = await provider.updateConfig({'auto_rotate': false});
    expect(error, isA<KeptOnServerException>());
  });

  test('of processing that waited already are kept as well', () async {
    server
      ..undelivered = true
      ..configVersion = 7
      ..frameConfig = {'auto_rotate': false}
      ..frameProcessing = {'gamma': 1, 'exposure': 1.2}
      ..gates['PUT /api/devices/4/config'] = Future(() {
        frame.unreachable = true;
        throw TimeoutException('waiting');
      });
    final error = await provider.updateProcessing({'exposure': 1.2});
    expect(error, isA<KeptOnServerException>());
  });

  for (final what in ['setting', 'processing']) {
    test(
      'the server never got are not kept because of others: $what',
      () async {
        server
          ..undelivered = true
          ..configVersion = 7
          ..frameConfig = {'auto_rotate': true, 'timezone': 'UTC'}
          ..frameProcessing = {'exposure': 1.0}
          ..gates['PUT /api/devices/4/config'] = Future(() {
            frame.unreachable = true;
            throw TimeoutException('lost');
          });
        final error = what == 'setting'
            ? await provider.updateConfig({'auto_rotate': false})
            : await provider.updateProcessing({'exposure': 1.2});
        expect(error, isNotNull);
        expect(error, isNot(isA<KeptOnServerException>()));
      },
    );
  }

  test('imported are not undone when the server could not read them', () async {
    server
      ..undelivered = true
      ..configVersion = 7
      ..frameConfig = {'auto_rotate': true, 'timezone': 'waiting'}
      ..pushResult = 'offline';
    final read = server.onRead;
    server.onRead = () => false;
    await provider.writeToFrame(
      (api) => api.updateConfig({'timezone': 'imported'}),
    );
    await pumpEventQueue();
    server.onRead = read;
    await provider.updateConfig({'deep_sleep_enabled': false});
    expect(frame.config['timezone'], 'imported');
  });

  test('made together ask once to wake the frame', () async {
    await signedIn.disconnect();
    var asked = 0;
    provider.saveSettings = (_, _, _, _) async {
      asked++;
      throw const FrameAsleepException();
    };
    final errors = await Future.wait([
      provider.updateConfig({'auto_rotate': false}),
      provider.updateConfig({'timezone': 'CET-1'}),
    ]);
    expect(errors, everyElement(isA<FrameAsleepException>()));
    expect(asked, 1);
    await provider.updateConfig({'timezone': 'CET-1'});
    expect(asked, 2);
  });

  test('of a file are not written to a frame opened meanwhile', () async {
    final slow = Completer<void>();
    server.gates['PUT /api/devices/4/config'] = slow.future;
    final first = provider.updateConfig({'auto_rotate': false});
    await pumpEventQueue();
    final written = provider.writeToFrame(
      (api) => api.setRawConfig({'timezone': 'JST-9'}),
    );
    final refused = expectLater(written, throwsStateError);
    await provider.connectToDevice(frameDevice);
    slow.complete();
    await first;
    await refused;
    expect(frame.rawConfigs, isEmpty);
  });

  test('take edits that wait along when saving fails', () async {
    server
      ..undelivered = true
      ..frameConfig = {'auto_rotate': true, 'timezone': 'set on the server'}
      ..failing.add('PUT /api/devices/4/config');
    expect(await provider.updateConfig({'auto_rotate': false}), isNull);
    expect(frame.patches.single, {
      'auto_rotate': false,
      'timezone': 'set on the server',
    });
  });

  test('do not have a refused server try its password again', () async {
    server.pushResult = 'auth_required';
    await provider.updateConfig({'auto_rotate': false});
    await pumpEventQueue();
    expect(
      server.calls.where((c) => c == 'POST /api/devices/4/refresh'),
      hasLength(1),
    );
    expect(frame.config['auto_rotate'], isFalse);

    // Nor one that does not get to the frame
    server
      ..calls.clear()
      ..onRead = () => false;
    await provider.updateConfig({'auto_rotate': true});
    await pumpEventQueue();
    expect(
      server.calls.where((c) => c == 'POST /api/devices/4/refresh'),
      hasLength(1),
    );
    expect(sent()!['config'], containsPair('auto_rotate', false));
    expect(frame.config['auto_rotate'], isTrue);
  });

  test('that both fail are both undone', () async {
    server.frames = [];
    frame.refusals['PATCH /api/config'] = 'no';
    final timezone = provider.config!.timezone;
    final saved = [
      provider.updateConfig({'auto_rotate': false}),
      provider.updateConfig({'timezone': 'CET-1'}),
    ];
    expect(provider.config!.timezone, 'CET-1');
    await Future.wait(saved);
    expect(provider.config!.autoRotate, isTrue);
    expect(provider.config!.timezone, timezone);
  });

  test('of a wake module the frame took are not offered any more', () async {
    Future<WakeTarget?> offered() async => SavedDevices.wakeTarget(
      await SharedPreferences.getInstance(),
      frameDevice,
    );
    frame.config.addAll({
      'bt_wake_enabled': true,
      'bt_wake_mode': 'link',
      'bt_wake_mac': 'aa:aa:aa:aa:aa:aa',
      'bt_wake_pins': [1, 2],
    });
    await provider.connectToDevice(frameDevice);
    expect(await offered(), isNotNull);
    server
      ..pushResult = 'offline'
      ..onConfig = (_) => frame.unreachable = true;
    final error = await provider.updateConfig({
      'bt_wake_enabled': true,
      'bt_wake_mac': 'bb:bb:bb:bb:bb:bb',
    });
    // Reading it back failed
    expect(error, isA<NotConnectedException>());
    expect(frame.patches.single, contains('bt_wake_mac'));
    expect(await offered(), isNull);
  });

  test('told to the frame itself are known to the server too', () async {
    server.pushResult = 'offline';
    await provider.updateConfig({'auto_rotate': false});
    await pumpEventQueue();
    expect(server.calls.last, 'POST /api/devices/4/refresh');
    expect(server.frameConfig, containsPair('auto_rotate', false));
  });

  test(
    'stay out of the hands of a server that is not to manage the frame',
    () async {
      frame.config['rotate_schedules'] = [
        {
          'id': '00000001',
          'cron': ['0 8 *'],
          'source': 'url',
          'url': 'http://nas.local:9607/image',
          'manage_config': false,
        },
      ];
      await provider.updateConfig({'auto_rotate': false});
      expect(sent(), isNull);
      expect(frame.patches.single, {'auto_rotate': false});
    },
  );

  test('are kept by a server that took too long to answer', () async {
    final slow = Completer<void>();
    server.configVersion = 1;
    server.gates['PUT /api/devices/4/config'] = slow.future.then((_) {
      // It has stored them, and waits for the frame
      server.configVersion = 2;
      frame.unreachable = true;
      throw TimeoutException('waiting');
    });
    final saved = provider.updateConfig({'auto_rotate': false});
    await pumpEventQueue();
    expect(provider.config!.autoRotate, isFalse, reason: 'shown at once');
    slow.complete();
    expect(await saved, isA<KeptOnServerException>());
    expect(provider.config!.autoRotate, isFalse);
  });

  test('a cleared status update URL is cleared', () async {
    frame.config['status_url'] = 'http://other/status';
    await provider.updateConfig({'auto_rotate': false});
    expect(config(), isNot(contains('status_url')));
    await provider.updateConfig({'status_url': ''});
    expect(config(), containsPair('status_url', ''));
  });

  test('of older firmware do not turn into cron rules', () async {
    frame.config
      ..remove('rotate_cron')
      ..remove('rotate_schedules')
      ..['rotate_interval'] = 3600;
    await provider.updateConfig({
      'rotate_interval': 7200,
      'rotate_cron': ['0 */2 *'],
    });
    expect(provider.config!.supportsCron, isFalse);
    expect(config(), containsPair('rotate_interval', 7200));
    expect(config(), isNot(contains('rotate_cron')));
  });

  test('of another frame do not wait for those of the last one', () async {
    final slow = Completer<void>();
    server.gates['PUT /api/devices/4/config'] = slow.future;
    final first = provider.updateConfig({'auto_rotate': false});
    await pumpEventQueue();
    provider.disconnect();
    await provider.connectToDevice(frameDevice);
    provider.saveSettings = null;
    expect(await provider.updateConfig({'timezone': 'CET-1'}), isNull);
    expect(frame.config['timezone'], 'CET-1');
    slow.complete();
    await first;
  });
}
