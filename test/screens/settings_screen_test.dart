import 'dart:async';
import 'dart:convert';

import 'package:esp32_photoframe_app/models/bluetooth_wake.dart';
import 'package:esp32_photoframe_app/models/device.dart';
import 'package:esp32_photoframe_app/services/stored_settings.dart';
import 'package:esp32_photoframe_app/services/api_client.dart';
import 'package:esp32_photoframe_app/services/saved_devices.dart';
import 'package:esp32_photoframe_app/providers/device_provider.dart';
import 'package:esp32_photoframe_app/screens/rotation_schedule_screen.dart';
import 'package:esp32_photoframe_app/screens/settings/firmware_page.dart';
import 'package:esp32_photoframe_app/screens/settings_screen.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:qr_flutter/qr_flutter.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:universal_ble/universal_ble.dart';

import '../support/fake_ble.dart';
import '../support/fake_frame.dart';
import '../support/harness.dart';

void main() {
  late FakeFrame frame;

  setUp(() {
    resetStorage();
    frame = FakeFrame();
  });

  /// Settings for [frame], connected and with everything loaded, at [page].
  Future<DeviceProvider> open(WidgetTester tester, [String? page]) async {
    final provider = await connectedProvider(frame);
    await provider.refreshAll();
    // Tall enough for the whole list, which builds only what is near the screen
    await pumpScreen(
      tester,
      provider,
      const SettingsScreen(),
      size: const Size(420, 4000),
    );
    await tester.pumpAndSettle();
    if (page != null) await openSettingsPage(tester, page);
    return provider;
  }

  /// The schedule editor's dropdowns are 140px wide: enough for "minutes" in
  /// the platform font, not in the test font's square glyphs.
  void shrinkText(WidgetTester tester) {
    tester.platformDispatcher.textScaleFactorTestValue = 0.6;
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
  }

  /// Taps the setting [title], on its page.
  Future<void> tapTile(WidgetTester tester, String title) async {
    await openSettingsPage(tester, settingsPageOf(title));
    // Not the page title, which can have the same words
    final inPage = find.byType(ListView);
    await scrollToAndTap(
      tester,
      find.descendant(of: inPage, matching: find.text(title)),
    );
  }

  testWidgets('waits for the config with a spinner', (tester) async {
    await pumpScreen(tester, providerFor(frame), const SettingsScreen());
    expect(find.byType(CircularProgressIndicator), findsOneWidget);
    expect(find.text('Frame name'), findsNothing);
  });

  testWidgets('the first page says how each part is set', (tester) async {
    frame.config['auto_update'] = true;
    await open(tester);
    String summary(String title) =>
        ((tester
                    .widget<ListTile>(
                      find.ancestor(
                        of: find.text(title),
                        matching: find.byType(ListTile),
                      ),
                    )
                    .subtitle)!
                as Text)
            .data!;
    expect(summary('Auto rotate'), 'Rotate every 12 hours, every day');
    expect(summary('Picture'), 'Landscape');
    expect(summary('Network'), 'HomeNet');
    expect(summary('Power'), 'Battery 80% \u2022 Sleeps between pictures');
    expect(summary('AI generation'), 'No API key');
    expect(summary('Firmware'), 'v2.21.0 \u2022 Updates automatically');
    expect(summary('About this frame'), 'Study \u2022 reTerminal E1002');

    await tester.pumpWidget(const SizedBox());
    frame.config.addAll({
      'auto_rotate': false,
      'display_orientation': 'portrait',
      'display_rotation_deg': 180,
      'wifi_mode': 'hotspot',
      'deep_sleep_enabled': false,
      'openai_api_key': 'a',
      'google_api_key': 'b',
      'auto_update': false,
    });
    frame.battery = null;
    await open(tester);
    expect(summary('Auto rotate'), 'Off');
    expect(summary('Picture'), 'Portrait, upside down');
    expect(summary('Network'), 'Its own hotspot');
    expect(summary('Power'), 'Always on');
    expect(summary('AI generation'), 'OpenAI and Google Gemini');
    // Which finds none from there
    expect(summary('Firmware'), 'v2.21.0');
  });

  testWidgets('shows what the frame reports', (tester) async {
    await open(tester, 'Auto rotate');
    expect(find.text('UTC'), findsOneWidget);
    expect(find.text('Rotate every 12 hours, every day'), findsOneWidget);
    await openSettingsPage(tester, 'Power');
    expect(find.text('Battery 80%'), findsOneWidget);
    expect(find.text('3.90V'), findsOneWidget);
    await openSettingsPage(tester, 'About this frame');
    expect(find.text('Study'), findsOneWidget);
    expect(find.text('reTerminal E1002'), findsOneWidget);
    expect(find.text('800\u00D7480'), findsOneWidget);
    expect(find.text('aa:bb:cc'), findsOneWidget);
  });

  testWidgets('a low, charging battery on USB says so', (tester) async {
    frame.battery!
      ..['battery_level'] = 15
      ..['charging'] = true
      ..['usb_connected'] = true;
    await open(tester, 'Power');
    expect(find.text('Battery 15%'), findsOneWidget);
    expect(find.text('3.90V • Charging • USB'), findsOneWidget);
    expect(find.byIcon(Icons.battery_charging_full), findsOneWidget);
  });

  testWidgets('a frame left asleep is offered the change again', (
    tester,
  ) async {
    final ble = FakeBle()..on = false;
    UniversalBle.setInstance(ble);
    ble.onPress = (_) => frame.unreachable = false;
    frame.systemInfo.addAll(fakeRadioInfo);
    await open(tester, 'Power');
    // Nothing to configure on a radio that is always on
    expect(find.text('Bluetooth wake'), findsNothing);
    await openSettingsPage(tester, 'About this frame');
    frame.unreachable = true;
    await tester.tap(find.text('Frame name'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField), 'Kitchen');
    await tester.tap(find.text('Save'));
    await tester.pumpAndSettle();
    expect(find.text('Turn on Bluetooth and try again.'), findsOneWidget);
    await tester.tap(find.text('Cancel'));
    await tester.pumpAndSettle();
    expect(find.text('Not saved: The frame is still asleep.'), findsOneWidget);
    ble.on = true;
    await tester.tap(find.text('Try again'));
    for (var i = 0; i < 10; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
    await tester.pumpAndSettle();
    expect(frame.config['device_name'], 'Kitchen');
    expect(find.text('Kitchen'), findsOneWidget);
  });

  testWidgets('an update check left asleep says so', (tester) async {
    UniversalBle.setInstance(FakeBle()..on = false);
    frame.systemInfo.addAll(fakeRadioInfo);
    await open(tester);
    await openSettingsPage(tester, 'Firmware');
    await tester.pumpAndSettle();
    frame.unreachable = true;
    await tester.tap(find.text('Check'));
    for (var i = 0; i < 5; i++) {
      await tester.pump(const Duration(milliseconds: 200));
    }
    await tester.tap(find.text('Cancel'));
    await tester.pumpAndSettle();
    expect(
      find.text('Failed to check: The frame is still asleep.'),
      findsOneWidget,
    );
  });

  testWidgets('editing the device name saves it to the frame', (tester) async {
    await open(tester);
    await tapTile(tester, 'Frame name');
    expect(find.widgetWithText(AlertDialog, 'Frame name'), findsOneWidget);
    await tester.enterText(find.byType(TextField), '  Hall  ');
    await tester.tap(find.text('Save'));
    await tester.pumpAndSettle();
    expect(frame.patches.last, {'device_name': 'Hall'});
    expect(find.text('Hall'), findsOneWidget);
  });

  testWidgets("a refused change says why, in the frame's words", (
    tester,
  ) async {
    frame.refusals['PATCH /api/config'] = 'Invalid DNS server address';
    await open(tester);
    await tapTile(tester, 'Orientation');
    await tester.tap(find.text('Portrait'));
    await tester.pumpAndSettle();
    expect(find.text('Not saved: Invalid DNS server address'), findsOne);
    // Which it would refuse again
    expect(find.text('Try again'), findsNothing);
  });

  testWidgets('a change without an answer can be tried again', (tester) async {
    frame.lostReplies.add('PATCH /api/config');
    await open(tester);
    await tapTile(tester, 'Orientation');
    await tester.tap(find.text('Portrait'));
    await tester.pumpAndSettle();
    expect(find.textContaining('did not confirm the change'), findsOne);
    frame.lostReplies.clear();
    await tester.tap(find.text('Try again'));
    await tester.pumpAndSettle();
    expect(frame.config['display_orientation'], 'portrait');
    expect(find.text('Portrait'), findsOne);
  });

  testWidgets('cancelling an edit sends nothing', (tester) async {
    await open(tester);
    await tapTile(tester, 'Frame name');
    await tester.enterText(find.byType(TextField), 'Kitchen');
    await tester.tap(find.text('Cancel'));
    await tester.pumpAndSettle();
    expect(frame.patches, isEmpty);
    expect(find.text('Study'), findsOneWidget);
  });

  testWidgets(
    'Bluetooth wake follows the firmware pins and caches only enabled targets',
    (tester) async {
      frame.config.addAll({
        'bt_wake_pins': [6, 7],
        'bt_wake_gpio': 6,
        'bt_wake_enabled': false,
      });
      final provider = await open(tester);
      await tapTile(tester, 'Bluetooth wake');
      expect(find.text('Newbit module'), findsNothing);
      expect(find.textContaining('hardware inversion'), findsOneWidget);
      await tester.tap(find.text('Enable XY-MBO26A'));
      await tester.tap(find.text('GPIO 6 (Wake)'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('GPIO 7').last);
      await tester.pumpAndSettle();
      expect(find.textContaining('active-high'), findsOneWidget);
      await tester.enterText(find.byType(TextField), '00:00:00:00:00:00');
      await tester.tap(find.text('Save'));
      await tester.pumpAndSettle();
      expect(find.text('Enter a valid module MAC'), findsOneWidget);
      expect(frame.patches, isEmpty);
      await tester.enterText(find.byType(TextField), 'aa:bb:cc:dd:ee:ff');
      await tester.tap(find.text('Save'));
      await tester.pumpAndSettle();
      expect(frame.patches.single, {
        'bt_wake_enabled': true,
        'bt_wake_gpio': 7,
        'bt_wake_mac': 'AA:BB:CC:DD:EE:FF',
      });
      final prefs = await SharedPreferences.getInstance();
      expect(
        SavedDevices.wakeTarget(prefs, provider.device!)!.mac,
        'AA:BB:CC:DD:EE:FF',
      );
      await tapTile(tester, 'Bluetooth wake');
      await tester.tap(find.text('Enable XY-MBO26A'));
      await tester.tap(find.text('Save'));
      await tester.pumpAndSettle();
      expect(SavedDevices.wakeTarget(prefs, provider.device!), isNull);
    },
  );

  testWidgets('a built-in radio offers no module or mode to choose', (
    tester,
  ) async {
    frame.systemInfo['device_id'] = fakeRadioInfo['device_id'];
    frame.config.addAll({
      'bt_wake_builtin': true,
      'bt_wake_pins': [3],
      'bt_wake_gpio': 3,
      'bt_wake_enabled': false,
      'bt_wake_mac': fakeRadioMac,
    });
    await open(tester);
    await tapTile(tester, 'Bluetooth wake');
    expect(find.textContaining('XY-MBO'), findsNothing);
    expect(find.text('Newbit module'), findsNothing);
    expect(find.byType(DropdownButton<WakeMode>), findsNothing);
    await tester.tap(find.text('Enable wake'));
    // On, the frame reports the radio
    frame.systemInfo.addAll(fakeRadioInfo);
    await tester.tap(find.text('Save'));
    await tester.pumpAndSettle();
    expect(frame.patches.single['bt_wake_enabled'], isTrue);
    expect(frame.patches.single, isNot(contains('bt_wake_mode')));
    final prefs = await SharedPreferences.getInstance();
    expect(SavedDevices.wakeTarget(prefs, frameDevice)!.name, isNotEmpty);
  });

  testWidgets(
    'choose LINK alongside GPIO and save it while the frame is awake',
    (tester) async {
      frame.config.addAll({
        'bt_wake_pins': [6, 7],
        'bt_wake_gpio': 7,
        'bt_wake_enabled': false,
        'bt_wake_mode': 'pulse',
        'bt_wake_mac': 'AA:BB:CC:DD:EE:FF',
      });
      final provider = await open(tester);
      await tapTile(tester, 'Bluetooth wake');
      await tester.tap(find.text('Enable wake'));
      await tester.tap(find.text('XY-MBO26A'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('XY-MBO6BA').last);
      await tester.pumpAndSettle();
      expect(find.textContaining('Any connection'), findsOneWidget);
      expect(
        tester.widget<TextField>(find.byType(TextField)).controller!.text,
        isEmpty,
      );
      expect(find.textContaining('Enter the new module MAC'), findsOneWidget);
      await tester.tap(find.text('Save'));
      await tester.pumpAndSettle();
      expect(frame.patches.single, {
        'bt_wake_enabled': true,
        'bt_wake_gpio': 7,
        'bt_wake_mode': 'link',
        'bt_wake_mac': '',
      });
      final prefs = await SharedPreferences.getInstance();
      expect(
        SavedDevices.wakeTarget(prefs, provider.device!)!.mode.name,
        'link',
      );
      expect(find.textContaining('XY-MBO6BA · GPIO 7'), findsOneWidget);
    },
  );

  group('standalone hotspot (esp32-photoframe #90)', () {
    Future<void> connectWithWake(WidgetTester tester, String wifiMode) async {
      frame.config.addAll({
        'wifi_mode': wifiMode,
        'bt_wake_pins': [6],
        'bt_wake_gpio': 6,
        'bt_wake_enabled': true,
        'bt_wake_mode': 'link',
      });
      await open(tester);
      final prefs = await SharedPreferences.getInstance();
      final target = SavedDevices.wakeTarget(prefs, frameDevice)!;
      await SavedDevices.rememberModule(frameDevice, target, 'phone-id');
    }

    Future<void> expectMovedWake() async {
      final prefs = await SharedPreferences.getInstance();
      final saved = (await SavedDevices.load()).single;
      expect(SavedDevices.wakeTarget(prefs, frameDevice), isNull);
      expect(SavedDevices.wakeTarget(prefs, saved)?.localId, 'phone-id');
      expect(SavedDevices.wakeTarget(prefs, saved)?.mode.name, 'link');
    }

    testWidgets('older firmware offers no switch', (tester) async {
      await open(tester);
      expect(find.text('Hotspot'), findsNothing);
    });

    testWidgets('a frame on WiFi switches once confirmed, then the app '
        'goes back to the device list', (tester) async {
      // Android only: the phone saves it, to rejoin by itself
      final saves = <MethodCall>[];
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        const MethodChannel('espframe/wifi'),
        (call) async {
          if (call.method == 'sdkInt') return 33;
          saves.add(call);
          return true;
        },
      );
      addTearDown(
        () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
          const MethodChannel('espframe/wifi'),
          null,
        ),
      );
      await connectWithWake(tester, 'sta');
      await tapTile(tester, 'Hotspot');
      await tester.tap(find.text('Cancel'));
      await tester.pumpAndSettle();
      expect(frame.requestsTo('POST', '/api/wifi/mode'), isEmpty);

      await tapTile(tester, 'Hotspot');
      await tester.tap(find.text('Switch'));
      await tester.pumpAndSettle();
      expect(
        jsonDecode(frame.requestsTo('POST', '/api/wifi/mode').single.body),
        {'mode': 'hotspot'},
      );
      // The hotspot's network and new password, with a QR code to join it
      expect(find.text("Join the frame's hotspot"), findsOneWidget);
      expect(find.text('PhotoFrame - 1A2B'), findsOneWidget);
      expect(find.text('newpassword1'), findsOneWidget);
      expect(find.byType(QrImageView), findsOneWidget);
      await tester.tap(find.text('Save on this phone'));
      await tester.pumpAndSettle();
      expect(saves.single.arguments, {
        'ssid': 'PhotoFrame - 1A2B',
        'password': 'newpassword1',
      });
      await tester.tap(find.text('Done'));
      await tester.pumpAndSettle();
      expect(find.text(routeMarker('/devices')), findsOneWidget);
      // Saved with its hotspot, which the app joins to reach it
      final saved = (await SavedDevices.load()).single;
      await expectMovedWake();
      expect(saved.host, kHotspotHost);
      expect(saved.id, isNotEmpty);
      expect(
        (saved.hotspotSsid, saved.hotspotPassword),
        ('PhotoFrame - 1A2B', 'newpassword1'),
      );
    });

    testWidgets('a network name is sent as typed, spaces and all', (
      tester,
    ) async {
      frame.config['wifi_mode'] = 'hotspot';
      frame.joinable[' Cafe '] = '';
      await open(tester);
      await tapTile(tester, 'WiFi: Hotspot');
      await tester.enterText(
        find.widgetWithText(TextField, 'HomeNet'),
        ' Cafe ',
      );
      await tester.pumpAndSettle();
      await tester.tap(find.widgetWithText(FilledButton, 'Switch'));
      await tester.pumpAndSettle();
      expect(
        jsonDecode(frame.requestsTo('POST', '/api/wifi/mode').single.body),
        {'mode': 'sta', 'ssid': ' Cafe '},
      );
    });

    testWidgets('a frame that stops answering mid-switch lets the dialog '
        'go', (tester) async {
      frame.config['wifi_mode'] = 'hotspot';
      await open(tester);
      await tapTile(tester, 'WiFi: Hotspot');
      ApiClient.wifiModeTimeout = const Duration(seconds: 1);
      addTearDown(
        () => ApiClient.wifiModeTimeout = const Duration(seconds: 45),
      );
      frame.gate = Completer<void>().future;
      await tester.tap(find.widgetWithText(FilledButton, 'Switch'));
      await tester.pump(const Duration(seconds: 2));
      await tester.pumpAndSettle();
      expect(find.textContaining("The frame didn't answer"), findsOneWidget);
      // Cancel works again
      await tester.tap(find.text('Cancel'));
      await tester.pumpAndSettle();
      expect(find.textContaining("The frame didn't answer"), findsNothing);
    });

    testWidgets('a hotspot frame is not offered what needs a network', (
      tester,
    ) async {
      frame.systemInfo['tailscale_supported'] = true;
      frame.config.addAll({
        'wifi_mode': 'hotspot',
        'ip_mode': 'dhcp',
        'auto_update': true,
      });
      await open(tester, 'Network');
      expect(find.text('Password protection'), findsOne);
      for (final gone in [
        'IP address',
        'DNS server',
        'NTP server',
        'Tailscale',
        'Home Assistant URL',
      ]) {
        expect(find.text(gone), findsNothing, reason: gone);
      }
      await openSettingsPage(tester, 'Firmware');
      expect(find.text('v2.21.0'), findsOne);
      expect(find.text('Check'), findsNothing);
      expect(find.text('Update firmware automatically'), findsNothing);
    });

    for (final url in [null, 'http://nas/x']) {
      testWidgets('the status update URL is for firmware that has it: $url', (
        tester,
      ) async {
        if (url != null) frame.config['status_url'] = url;
        await open(tester, 'Network');
        expect(find.text('Home Assistant URL'), findsOne);
        final shown = url == null ? findsNothing : findsOne;
        expect(find.text('Status update URL'), shown);
        expect(find.text('http://nas/x'), shown);
      });
    }

    testWidgets('a hotspot frame joins a network: the saved one by default, '
        'with its saved password', (tester) async {
      await connectWithWake(tester, 'hotspot');
      expect(find.text('WiFi network'), findsNothing);
      await tapTile(tester, 'WiFi: Hotspot');
      expect(find.widgetWithText(TextField, 'HomeNet'), findsOneWidget);
      expect(find.text('Leave empty to use the saved password'), findsOne);
      // The frame's scan, in the menu
      await tester.tap(find.byType(DropdownMenu<String>));
      await tester.pumpAndSettle();
      expect(find.text('-70 dBm'), findsWidgets);
      await tester.tap(find.text('HomeNet').last);
      await tester.pumpAndSettle();
      await tester.tap(find.widgetWithText(FilledButton, 'Switch'));
      await tester.pumpAndSettle();
      expect(
        jsonDecode(frame.requestsTo('POST', '/api/wifi/mode').single.body),
        {'mode': 'sta', 'ssid': 'HomeNet'},
      );
      expect(find.text(routeMarker('/devices')), findsOneWidget);
      await expectMovedWake();
      // Saved where it will be: its name on the network
      expect((await SavedDevices.load()).map((d) => d.host), ['study.local']);
    });

    testWidgets('the dialog stays while the frame tries the network', (
      tester,
    ) async {
      frame.config['wifi_mode'] = 'hotspot';
      await open(tester);
      await tapTile(tester, 'WiFi: Hotspot');
      final held = Completer<void>();
      frame.gate = held.future;
      await tester.tap(find.widgetWithText(FilledButton, 'Switch'));
      await tester.pump();
      await tester.tapAt(const Offset(5, 5)); // the barrier
      await tester.pump();
      expect(find.text('Switch to home WiFi'), findsOneWidget);
      held.complete();
      await tester.pumpAndSettle();
      expect(find.text(routeMarker('/devices')), findsOneWidget);
    });

    testWidgets('a network the frame can\'t join keeps the dialog open with '
        'the frame\'s reason', (tester) async {
      frame.config['wifi_mode'] = 'hotspot';
      await open(tester);
      await tapTile(tester, 'WiFi: Hotspot');
      await tester.tap(find.byType(DropdownMenu<String>));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Cafe').last);
      await tester.pumpAndSettle();
      await tester.enterText(find.widgetWithText(TextField, 'Password'), 'x');
      await tester.tap(find.widgetWithText(FilledButton, 'Switch'));
      await tester.pumpAndSettle();
      expect(find.text('Could not join that network.'), findsOneWidget);
      expect(find.text('Switch to home WiFi'), findsOneWidget);
      expect(frame.config['wifi_mode'], 'hotspot');
    });
  });

  testWidgets('another WiFi network is picked from those the frame sees', (
    tester,
  ) async {
    await open(tester);
    await tapTile(tester, 'WiFi network');
    final connect = find.widgetWithText(FilledButton, 'Connect');
    bool enabled() => tester.widget<FilledButton>(connect).onPressed != null;
    expect(enabled(), isFalse); // the same network, without a new password

    await tester.tap(find.byType(DropdownMenu<String>));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Cafe').last);
    await tester.pumpAndSettle();
    expect(find.textContaining('only move to a network with a'), findsOne);
    expect(enabled(), isFalse);
    await tester.enterText(find.widgetWithText(TextField, 'Password'), 'nope');
    await tester.pumpAndSettle();
    frame.refusals['PATCH /api/config'] = 'Failed to connect to WiFi network.';
    await tester.tap(connect);
    await tester.pumpAndSettle();
    expect(find.text('Failed to connect to WiFi network.'), findsOne);

    frame.refusals.clear();
    await tester.tap(connect);
    await tester.pumpAndSettle();
    expect(frame.patches.last, {'wifi_ssid': 'Cafe', 'wifi_password': 'nope'});
    expect(find.text('The frame is on "Cafe"'), findsOne);
    expect(find.byType(AlertDialog), findsNothing);
  });

  testWidgets('a frame that moves without a word may have moved', (
    tester,
  ) async {
    await open(tester);
    await tapTile(tester, 'WiFi network');
    await tester.enterText(find.widgetWithText(TextField, 'Password'), 'new');
    await tester.pumpAndSettle();
    frame.lostReplies.add('PATCH /api/config');
    await tester.tap(find.widgetWithText(FilledButton, 'Connect'));
    await tester.pumpAndSettle();
    expect(find.textContaining('may be on the network already'), findsOne);
  });

  testWidgets('pickers send the chosen value', (tester) async {
    await open(tester);
    await tapTile(tester, 'Orientation');
    await tester.tap(find.text('Portrait'));
    await tester.pumpAndSettle();
    expect(frame.patches.last, {'display_orientation': 'portrait'});
    expect(find.text('Portrait'), findsOneWidget);

    await tapTile(tester, 'Upside down');
    expect(frame.patches.last, {'display_rotation_deg': 180});
    await tapTile(tester, 'Upside down');
    expect(frame.patches.last, {'display_rotation_deg': 0});

    await tapTile(tester, 'Order');
    await tester.tap(find.text('Random'));
    await tester.pumpAndSettle();
    expect(frame.patches.last, {'sd_rotation_mode': 'random'});
  });

  testWidgets('upside down is from how the board is meant to hang', (
    tester,
  ) async {
    // Its picture is turned when it hangs the usual way
    frame.systemInfo['board_name'] = 'waveshare_photopainter_73';
    frame.config['display_rotation_deg'] = 180;
    await open(tester);
    expect(find.text('Landscape'), findsOneWidget);
    await tapTile(tester, 'Upside down');
    expect(frame.patches.last, {'display_rotation_deg': 0});
    await tapTile(tester, 'Upside down');
    expect(frame.patches.last, {'display_rotation_deg': 180});
  });

  testWidgets('the time zone of a city is saved', (tester) async {
    await open(tester);
    await tapTile(tester, 'Time zone');
    await tester.enterText(find.byType(TextField), 'Taipei');
    await tester.pumpAndSettle();
    await tester.tap(find.text('Taipei').last);
    await tester.pumpAndSettle();
    expect(frame.patches.single, {'timezone': 'CST-8'});
    expect(find.text('UTC+8'), findsOne);
  });

  testWidgets('switches send their new state', (tester) async {
    frame.config['auto_update'] = false;
    await open(tester);
    await tapTile(tester, 'Auto rotate');
    expect(frame.patches.last, {'auto_rotate': false});
    await tapTile(tester, 'Deep sleep');
    expect(frame.patches.last, {'deep_sleep_enabled': false});
    await tapTile(tester, 'Update firmware automatically');
    expect(frame.patches.last, {'auto_update': true});
  });

  testWidgets('the low battery badge and when it shows', (tester) async {
    await open(tester, 'Power');
    expect(find.text('Low battery badge'), findsNothing); // older firmware
    await tester.pumpWidget(const SizedBox());

    frame.config.addAll({
      'low_battery_indicator': true,
      'low_battery_threshold': 10,
    });
    await open(tester);
    await tapTile(tester, 'Low battery threshold');
    await tester.tap(find.text('25% or less'));
    await tester.pumpAndSettle();
    expect(frame.patches.last, {'low_battery_threshold': 25});
    expect(find.text('25% or less'), findsOne);
    await tapTile(tester, 'Low battery badge');
    expect(frame.patches.last, {'low_battery_indicator': false});
    expect(find.text('Low battery threshold'), findsNothing);
  });

  testWidgets('a frame kept awake is warned about', (tester) async {
    await open(tester);
    await tapTile(tester, 'Deep sleep');
    expect(find.textContaining('empties a battery'), findsOne);
    await tapTile(tester, 'Deep sleep');
    expect(find.textContaining('empties a battery'), findsNothing);
  });

  testWidgets('firmware without auto update hides it', (tester) async {
    await open(tester, 'Firmware');
    expect(find.text('IP configuration'), findsNothing);
    expect(find.text('Update firmware automatically'), findsNothing);
  });

  group('network', () {
    testWidgets('address and DNS server are automatic by default', (
      tester,
    ) async {
      frame.config['ip_mode'] = 'dhcp';
      await open(tester, 'Network');
      expect(find.text('Automatic'), findsNWidgets(2));
    });

    testWidgets('a fixed address is sent whole, once all of it is valid', (
      tester,
    ) async {
      frame.config['ip_mode'] = 'dhcp';
      await open(tester, 'Network');
      await tapTile(tester, 'IP address');
      await tester.tap(find.text('Static'));
      await tester.pumpAndSettle();
      Finder field(String label) => find.widgetWithText(TextFormField, label);
      await tester.enterText(field('Address'), '192.168.1.500');
      await tester.tap(find.text('Save'));
      await tester.pumpAndSettle();
      expect(find.text('Enter an address like 192.168.1.50'), findsOne);
      expect(find.text('Enter an address like 192.168.1.1'), findsOne);
      expect(frame.patches, isEmpty);
      await tester.enterText(field('Address'), ' 192.168.1.50 ');
      await tester.enterText(field('Gateway'), '192.168.1.1');
      await tester.tap(find.text('Save'));
      await tester.pumpAndSettle();
      expect(frame.patches.single, {
        'ip_mode': 'static',
        'static_ip': '192.168.1.50',
        'static_netmask': '255.255.255.0',
        'static_gateway': '192.168.1.1',
      });
      expect(find.text('192.168.1.50'), findsOne);
      expect(find.text('Same as the gateway'), findsOne);
    });

    testWidgets('back to an automatic address', (tester) async {
      frame.config.addAll({
        'ip_mode': 'static',
        'static_ip': '192.168.1.50',
        'static_gateway': '192.168.1.1',
      });
      await open(tester, 'Network');
      await tapTile(tester, 'IP address');
      await tester.tap(find.text('Automatic (DHCP)'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Save'));
      await tester.pumpAndSettle();
      expect(frame.patches.single, {'ip_mode': 'dhcp'});
    });
  });

  group('URL source', () {
    setUp(() {
      frame.config.addAll({
        'rotation_mode': 'url',
        'image_url': 'https://example.com/img.jpg',
        'access_token': 'tok',
        'http_header_key': 'X-Key',
        'http_header_value': 'v',
      });
    });

    testWidgets('shows the URL settings with secrets masked', (tester) async {
      await open(tester, 'Auto rotate');
      expect(find.text('URL'), findsOneWidget);
      expect(find.text('https://example.com/img.jpg'), findsOneWidget);
      expect(find.text('•' * 8), findsWidgets);
      expect(find.text('tok'), findsNothing);
      expect(find.text('X-Key: v'), findsOneWidget);
      expect(find.text('Order'), findsNothing);
    });

    testWidgets('the custom header is saved as key and value', (tester) async {
      await open(tester, 'Auto rotate');
      await tapTile(tester, 'Custom header');
      await tester.enterText(
        find.widgetWithText(TextField, 'Custom header name'),
        ' Authorization ',
      );
      await tester.enterText(
        find.widgetWithText(TextField, 'Custom header value'),
        'Bearer x',
      );
      await tester.tap(find.text('Save'));
      await tester.pumpAndSettle();
      expect(frame.patches.last, {
        'http_header_key': 'Authorization',
        'http_header_value': 'Bearer x',
      });
    });

    testWidgets('saving downloaded images toggles', (tester) async {
      await open(tester, 'Auto rotate');
      await scrollToAndTap(
        tester,
        find.widgetWithText(
          SwitchListTile,
          'Save downloaded images to Downloads album',
        ),
      );
      expect(frame.patches.last, {'save_downloaded_images': true});
    });
  });

  group('legacy sleep schedule', () {
    setUp(() {
      frame.config
        ..remove('rotate_cron')
        ..['rotate_interval'] = 3600
        ..['sleep_schedule_enabled'] = true
        ..['sleep_schedule_start'] = 22 * 60 + 30
        ..['sleep_schedule_end'] = 7 * 60;
    });

    testWidgets('pre-cron firmware shows quiet hours', (tester) async {
      await open(tester, 'Auto rotate');
      expect(find.text('22:30 – 07:00'), findsOneWidget);
      expect(find.text('22:30'), findsOneWidget);
      expect(find.text('07:00'), findsOneWidget);
    });

    testWidgets('picking a time sends minutes from midnight', (tester) async {
      await open(tester, 'Auto rotate');
      await tapTile(tester, 'To');
      await tester.tap(find.text('OK'));
      await tester.pumpAndSettle();
      expect(frame.patches.last, {'sleep_schedule_end': 7 * 60});
    });

    testWidgets('the schedule editor offers only an interval and sends '
        'rotate_interval too', (tester) async {
      shrinkText(tester);
      await open(tester, 'Auto rotate');
      await tapTile(tester, 'Rotation schedule');
      final screen = tester.widget<RotationScheduleScreen>(
        find.byType(RotationScheduleScreen),
      );
      expect(screen.supportsCron, isFalse);
      expect(screen.sleep!.start, 22 * 60 + 30);
      await tester.tap(
        find.widgetWithText(DropdownButtonFormField<int>, 'Every'),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('2').last);
      await tester.pumpAndSettle();
      await tester.tap(find.text('Save'));
      await tester.pumpAndSettle();
      expect(frame.patches.last, {
        'rotate_cron': ['0 */2 *'],
        'rotate_interval': 7200,
      });
    });

    testWidgets('turning quiet hours off hides the times', (tester) async {
      await open(tester, 'Auto rotate');
      await scrollToAndTap(
        tester,
        find.widgetWithText(SwitchListTile, 'Sleep schedule'),
      );
      expect(frame.patches.last, {'sleep_schedule_enabled': false});
      expect(find.text('From'), findsNothing);
    });
  });

  group('per-schedule sources (#180)', () {
    setUp(() {
      frame.config['rotate_schedules'] = [
        {
          'id': '00000000',
          'cron': ['0 */12 *'],
          'source': 'storage',
          'order': 'random',
        },
        {
          'id': '3f9a12c4',
          'cron': ['*/15 7-9 1-5'],
          'source': 'url',
          'url': 'http://ha.local/dash.png',
          'access_token': 'tok',
          'http_header_value': 'v',
        },
      ];
    });

    testWidgets('no device-wide source; each schedule shows its own', (
      tester,
    ) async {
      await open(tester, 'Auto rotate');
      expect(find.textContaining('Frame storage, random'), findsOneWidget);
      expect(find.textContaining('URL: ha.local'), findsOneWidget);
      expect(find.text('Order'), findsNothing);
      expect(find.text('Image URL'), findsNothing);
      expect(find.text('Custom header'), findsNothing);
    });

    testWidgets('the editor saves rotate_schedules alone', (tester) async {
      shrinkText(tester);
      await open(tester, 'Auto rotate');
      await tapTile(tester, 'Rotation schedule');
      await tester.tap(find.text('Schedule 1'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Weekends'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Save'));
      await tester.pumpAndSettle();
      expect(frame.patches.last.keys, ['rotate_schedules']);
      final sent = (frame.patches.last['rotate_schedules'] as List)
          .cast<Map<String, dynamic>>();
      expect(sent.map((s) => s['id']), ['00000000', '3f9a12c4']);
      expect(sent[1], containsPair('access_token', 'tok'));
    });

    testWidgets('export leaves out the schedules\' secrets', (tester) async {
      final clipboard = <String>[];
      await open(tester, 'Auto rotate');
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        SystemChannels.platform,
        (call) async {
          if (call.method == 'Clipboard.setData') {
            clipboard.add((call.arguments as Map)['text'] as String);
          }
          return null;
        },
      );
      addTearDown(
        () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
          SystemChannels.platform,
          null,
        ),
      );
      await tapTile(tester, 'Export settings');
      final exported =
          (jsonDecode(clipboard.single) as Map<String, dynamic>)['config']
              as Map<String, dynamic>;
      final url = (exported['rotate_schedules'] as List)[1] as Map;
      expect(url['url'], 'http://ha.local/dash.png');
      expect(url.containsKey('access_token'), isFalse);
      expect(url.containsKey('http_header_value'), isFalse);
    });
  });

  testWidgets('a cron schedule is saved as edited', (tester) async {
    shrinkText(tester);
    await open(tester);
    await tapTile(tester, 'Rotation schedule');
    await tester.tap(find.text('Schedule 1'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('At specific times'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Save'));
    await tester.pumpAndSettle();
    // The times builder starts at 08:00.
    expect(frame.patches.last, {
      'rotate_cron': ['0 8 *'],
    });
  });

  testWidgets('backing out of the schedule editor sends nothing', (
    tester,
  ) async {
    shrinkText(tester);
    await open(tester);
    await tapTile(tester, 'Rotation schedule');
    await tester.pageBack();
    await tester.pumpAndSettle();
    expect(frame.patches, isEmpty);
  });

  group('export and import', () {
    late List<String> clipboard;

    setUp(() => clipboard = []);

    void captureClipboard(WidgetTester tester) {
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        SystemChannels.platform,
        (call) async {
          if (call.method == 'Clipboard.setData') {
            clipboard.add((call.arguments as Map)['text'] as String);
          }
          return null;
        },
      );
      addTearDown(
        () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
          SystemChannels.platform,
          null,
        ),
      );
    }

    testWidgets('export copies the config without its secrets', (tester) async {
      frame.config.addAll({
        'bt_wake_pins': [6],
        'bt_wake_enabled': true,
        'bt_wake_gpio': 6,
        'bt_wake_mac': 'AA:BB:CC:DD:EE:FF',
        'openai_api_key': 'sk-1',
        'access_token': 'tok',
        'wifi_password': 'pw',
      });
      await open(tester);
      captureClipboard(tester);
      await tapTile(tester, 'Export settings');
      final file = jsonDecode(clipboard.single) as Map<String, dynamic>;
      expect(file['processing'], frame.processingSettings);
      expect(file['palette'], isNotNull);
      expect(file['system_info'], {
        'board_name': 'reTerminal E1002',
        'display_type': 'spectra6',
        'width': 800,
        'height': 480,
        'version': 'v2.21.0',
      });
      final exported = file['config'] as Map<String, dynamic>;
      expect(exported['device_name'], 'Study');
      expect(exported['timezone'], 'UTC0');
      expect(clipboard.single, isNot(contains('bt_wake_')));
      for (final secret in [
        'openai_api_key',
        'google_api_key',
        'access_token',
        'http_header_value',
        'wifi_password',
      ]) {
        expect(exported.containsKey(secret), isFalse, reason: secret);
      }
      expect(find.textContaining('Settings copied'), findsOneWidget);
    });

    testWidgets('a failed export says so', (tester) async {
      await open(tester);
      frame.failures['GET /api/config'] = 500;
      await tapTile(tester, 'Export settings');
      expect(find.textContaining('Export failed'), findsOneWidget);
    });

    testWidgets('import posts the pasted config and reloads', (tester) async {
      final provider = await open(tester);
      final saved = <SettingsChange>[];
      provider.saveSettings = (_, _, change, tell) async {
        saved.add(change);
        return null;
      };
      await tapTile(tester, 'Import settings');
      await tester.enterText(
        find.byType(TextField),
        '{"timezone": "JST-9", "deep_sleep_enabled": false, "bt_wake_enabled": true, "BT_WAKE_MAC": "", "BT_Wake_Mode": "link"}',
      );
      await tester.tap(find.text('Import'));
      await tester.pumpAndSettle();
      expect(frame.rawConfigs.single, {
        'timezone': 'JST-9',
        'deep_sleep_enabled': false,
      });
      expect(find.text('Settings imported'), findsOneWidget);
      expect(provider.config!.timezone, 'JST-9');
      // For the server to read the frame
      expect(saved.single.isEmpty, isTrue);
    });

    Future<void> import(WidgetTester tester, Object text) async {
      await tapTile(tester, 'Import settings');
      await tester.enterText(
        find.byType(TextField),
        text is String ? text : jsonEncode(text),
      );
      await tester.tap(find.text('Import'));
      await tester.pumpAndSettle();
    }

    testWidgets("the web page's export goes where each part belongs", (
      tester,
    ) async {
      final provider = await open(tester);
      final processing = {...FakeFrame.defaultProcessing, 'exposure': 1.2};
      await import(tester, {
        'config': {
          'timezone': 'JST-9',
          'bt_wake_enabled': true,
          // Of the frame it is from: this one has no password for it
          'wifi_ssid': 'Other',
        },
        'processing': processing,
        'palette': {'black_y': 0.01, 'white_y': 0.6, 'gamma': 1.4},
        'system_info': {'board_name': 'x'},
      });
      expect(find.text('Settings imported'), findsOne);
      expect(frame.rawConfigs.single, {'timezone': 'JST-9'});
      expect(frame.processingSettings, processing);
      expect(provider.processingSettings, processing);
      expect(provider.paletteSettings!['white_y'], 0.6);
    });

    testWidgets('a password in it is used from then on', (tester) async {
      final provider = await open(tester);
      await import(tester, {
        'config': {'timezone': 'JST-9', 'http_password': 'new'},
      });
      expect(find.text('Settings imported'), findsOne);
      expect(frame.password, 'new');
      expect(provider.device!.password, 'new');
      expect(provider.config!.timezone, 'JST-9');
      expect(provider.needsPassword, isFalse);
    });

    testWidgets('says what the frame did not take', (tester) async {
      await open(tester);
      frame.keeps.add('deep_sleep_enabled');
      await import(tester, {
        'config': {
          'display_rotation_deg': 90,
          'deep_sleep_enabled': 'yes',
          'timezone': 'JST-9',
        },
      });
      expect(
        find.textContaining('Display rotation must be 0 or 180 degrees.'),
        findsOne,
      );
      expect(
        find.textContaining('display rotation deg, deep sleep enabled.'),
        findsOne,
      );
      expect(frame.config['timezone'], 'JST-9');
    });

    testWidgets('text without settings is refused before sending', (
      tester,
    ) async {
      await open(tester);
      await import(tester, '{not json');
      expect(find.textContaining('not the whole text'), findsOne);
      for (final text in ['[]', '7', '{}', '{"name": "x"}', '{"config": 1}']) {
        await tester.enterText(find.byType(TextField), text);
        await tester.tap(find.text('Import'));
        await tester.pumpAndSettle();
        expect(find.textContaining('no frame settings'), findsOne);
      }
      expect(frame.requests.where((r) => r.method != 'GET'), isEmpty);
    });

    testWidgets('a frame that fails during import says so', (tester) async {
      await open(tester);
      frame.failures['POST /api/config'] = 500;
      await import(tester, '{"timezone": "JST-9"}');
      expect(find.text('Import failed: injected failure'), findsOne);
    });

    testWidgets('an empty or cancelled import sends nothing', (tester) async {
      await open(tester);
      await tapTile(tester, 'Import settings');
      await tester.tap(find.text('Import'));
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextField), '{}');
      await tester.tap(find.text('Cancel'));
      await tester.pumpAndSettle();
      expect(frame.rawConfigs, isEmpty);
    });
  });

  group('device actions', () {
    testWidgets('sleep, once confirmed, sends the frame to sleep and leaves', (
      tester,
    ) async {
      final provider = await open(tester);
      await tapTile(tester, 'Put the frame to sleep');
      await tester.tap(find.widgetWithText(FilledButton, 'Sleep'));
      await tester.pumpAndSettle();
      expect(frame.asleep, isTrue);
      expect(provider.device, isNull);
      expect(find.text(routeMarker('/devices')), findsOneWidget);
      expect(find.text('The frame goes to sleep'), findsOneWidget);
    });

    testWidgets('cancelled sleep sends nothing', (tester) async {
      await open(tester);
      await tapTile(tester, 'Put the frame to sleep');
      await tester.tap(find.text('Cancel'));
      await tester.pumpAndSettle();
      expect(frame.asleep, isFalse);
    });

    testWidgets('a refused sleep stays and says why', (tester) async {
      await open(tester);
      frame.failures['POST /api/sleep'] = 500;
      await tapTile(tester, 'Put the frame to sleep');
      await tester.tap(find.widgetWithText(FilledButton, 'Sleep'));
      await tester.pumpAndSettle();
      expect(find.text('Failed: injected failure'), findsOneWidget);
      expect(find.text('Deep sleep'), findsOneWidget);
    });

    testWidgets('factory reset, once confirmed, resets and leaves', (
      tester,
    ) async {
      frame.config.addAll({
        'bt_wake_pins': [6],
        'bt_wake_enabled': true,
        'bt_wake_gpio': 6,
      });
      await open(tester);
      final prefs = await SharedPreferences.getInstance();
      expect(SavedDevices.wakeTarget(prefs, frameDevice), isNotNull);
      const other = Device(name: 'Other', host: 'other.local');
      await SavedDevices.addDevice(frameDevice);
      await SavedDevices.addDevice(other);
      await tapTile(tester, 'Factory reset');
      expect(find.textContaining('cannot be undone'), findsOneWidget);
      await tester.tap(find.widgetWithText(FilledButton, 'Reset'));
      await tester.pumpAndSettle();
      expect(frame.factoryReset, isTrue);
      expect(SavedDevices.wakeTarget(prefs, frameDevice), isNull);
      expect(await SavedDevices.load(), [other]);
      expect(find.textContaining('The frame was reset'), findsOneWidget);
    });

    testWidgets('a refused factory reset stays', (tester) async {
      await open(tester);
      await SavedDevices.addDevice(frameDevice);
      frame.failures['POST /api/factory-reset'] = 500;
      await tapTile(tester, 'Factory reset');
      await tester.tap(find.widgetWithText(FilledButton, 'Reset'));
      await tester.pumpAndSettle();
      expect(frame.factoryReset, isFalse);
      expect(await SavedDevices.load(), [frameDevice]);
      expect(find.textContaining('Failed:'), findsOneWidget);
    });
  });

  group('firmware update', () {
    Future<void> poll(WidgetTester tester, int seconds) async {
      for (var i = 0; i < seconds; i++) {
        await tester.pump(const Duration(seconds: 1));
      }
    }

    const stableOffer = {
      'state': 'update_available',
      'current_version': 'v2.21.0',
      'latest_version': 'v2.22.0',
      'channel': 'stable',
    };

    testWidgets('switching to Dev clears the old offer and pins the new one', (
      tester,
    ) async {
      frame.otaStatus = [stableOffer];
      frame.otaAfterCheck = [
        {...stableOffer, 'latest_version': 'dev-42ba790', 'channel': 'dev'},
      ];
      await open(tester, 'Firmware');
      await tapTile(tester, 'Release channel');
      expect(find.textContaining('unstable'), findsOneWidget);
      await tester.tap(find.text('Dev'));
      await tester.pumpAndSettle();
      final request = frame.requestsTo('PUT', '/api/ota/channel').single;
      expect(jsonDecode(request.body), {'channel': 'dev'});
      expect(frame.requestsTo('PATCH', '/api/config'), isEmpty);
      expect(find.text('Dev'), findsOneWidget);
      expect(find.text('Install'), findsNothing);
      expect(find.text('v2.22.0'), findsNothing);

      await tapTile(tester, 'Check');
      await tapTile(tester, 'Install');
      expect(find.textContaining('dev-42ba790 (Dev)'), findsOneWidget);
      await tester.tap(find.widgetWithText(FilledButton, 'Install').last);
      await poll(tester, 3);
      final headers = frame
          .requestsTo('POST', '/api/ota/update')
          .single
          .headers;
      expect(headers['x-ota-channel'], 'dev');
      expect(headers['x-ota-version'], 'dev-42ba790');
    });

    testWidgets(
      'a busy frame keeps the selected channel and drops the stale offer',
      (tester) async {
        frame.otaStatus = [
          {...stableOffer, 'channel': 'dev'},
        ];
        frame.failures['PUT /api/ota/channel'] = 409;
        await open(tester, 'Firmware');
        await tapTile(tester, 'Release channel');
        await tester.tap(find.text('Stable'));
        await tester.pumpAndSettle();
        expect(find.text('Dev'), findsOneWidget);
        expect(find.textContaining('in progress'), findsOneWidget);
        expect(find.text('Install'), findsNothing);
      },
    );

    testWidgets('switching back to Stable needs a fresh check', (tester) async {
      frame.otaStatus = [
        {...stableOffer, 'channel': 'dev', 'current_version': 'dev-42ba790'},
      ];
      await open(tester, 'Firmware');
      await tapTile(tester, 'Release channel');
      expect(find.textContaining('Check, then Install'), findsOneWidget);
      await tester.tap(find.text('Stable'));
      await tester.pumpAndSettle();
      expect(find.text('Stable'), findsOneWidget);
      expect(find.text('dev-42ba790'), findsOneWidget);
      expect(find.text('Install'), findsNothing);
      expect(
        jsonDecode(frame.requestsTo('PUT', '/api/ota/channel').single.body),
        {'channel': 'stable'},
      );
    });

    testWidgets('a changed offer is rejected without an unguarded retry', (
      tester,
    ) async {
      frame.otaStatus = [stableOffer];
      await open(tester, 'Firmware');
      await tapTile(tester, 'Install');
      frame.otaStatus = [
        {...stableOffer, 'channel': 'dev', 'latest_version': 'dev-81230fe'},
      ];
      await tester.tap(find.widgetWithText(FilledButton, 'Install').last);
      await tester.pumpAndSettle();
      expect(find.text('Failed to install: Check again.'), findsOneWidget);
      expect(find.text('Dev'), findsOneWidget);
      expect(find.text('Stable'), findsNothing);
      expect(find.text('Install'), findsNothing);
      final headers = frame
          .requestsTo('POST', '/api/ota/update')
          .single
          .headers;
      expect(headers['x-ota-channel'], 'stable');
      expect(headers['x-ota-version'], 'v2.22.0');
    });

    testWidgets('OTA waits for the frame to accept a replacement password', (
      tester,
    ) async {
      frame.otaStatus = [stableOffer];
      final provider = await open(tester, 'Firmware');
      await tester.scrollUntilVisible(find.text('Release channel'), 200);
      await tester.pumpAndSettle();
      frame.password = 'changed';
      final before = frame.requests.length;
      final gate = Completer<void>();
      frame.gate = gate.future;
      await provider.setPassword('typo');
      await tester.pump();
      gate.complete();
      await tester.pumpAndSettle();
      expect(frame.requests.skip(before).map((r) => r.url.path), [
        '/api/config',
      ]);
      expect(provider.needsPassword, isTrue);
      await provider.setPassword('changed');
      await tester.pumpAndSettle();
      expect(provider.needsPassword, isFalse);
      expect(find.text('Release channel'), findsOneWidget);
    });

    testWidgets('a lost channel reply reads back the committed choice', (
      tester,
    ) async {
      frame.otaStatus = [stableOffer];
      final reply = Completer<void>();
      frame.channelReply = reply.future;
      await open(tester, 'Firmware');
      await tapTile(tester, 'Release channel');
      await tester.tap(find.text('Dev'));
      await tester.pumpAndSettle();
      reply.completeError(Exception('lost reply'));
      await tester.pumpAndSettle();
      expect(find.text('Dev'), findsOneWidget);
      expect(find.text('Install'), findsNothing);
      expect(find.textContaining('Failed to change'), findsNothing);
      frame.channelReply = null;
      await tapTile(tester, 'Release channel');
      await tester.tap(find.text('Stable'));
      await tester.pumpAndSettle();
      expect(find.text('Stable'), findsOneWidget);
      expect(frame.requestsTo('PUT', '/api/ota/channel'), hasLength(2));
    });

    testWidgets(
      'a stalled channel write with a failed read hides the selection',
      (tester) async {
        frame.otaStatus = [stableOffer];
        final reply = Completer<void>();
        frame.channelReply = reply.future;
        await open(tester, 'Firmware');
        await tapTile(tester, 'Release channel');
        frame.failures['GET /api/ota/status'] = 500;
        await tester.tap(find.text('Dev'));
        await tester.pumpAndSettle();
        await tester.pump(const Duration(seconds: 11));
        await tester.pumpAndSettle();
        expect(find.text('Release channel'), findsNothing);
        expect(find.textContaining('change release channel'), findsOneWidget);
        reply.complete();
        await tester.pumpAndSettle();
        expect(find.text('Stable'), findsNothing);
      },
    );

    testWidgets('a busy channel refusal polls until the install finishes', (
      tester,
    ) async {
      frame.otaStatus = [
        stableOffer, // asked on connecting
        stableOffer,
        {...stableOffer, 'state': 'downloading'},
        {...stableOffer, 'state': 'idle'},
      ];
      frame.failures['PUT /api/ota/channel'] = 409;
      await open(tester, 'Firmware');
      await tapTile(tester, 'Release channel');
      await tester.tap(find.text('Dev'));
      await tester.pumpAndSettle();
      final tile = find.widgetWithText(ListTile, 'Release channel');
      expect(tester.widget<ListTile>(tile).enabled, isFalse);
      expect(find.textContaining('in progress'), findsOneWidget);
      await poll(tester, 2);
      expect(tester.widget<ListTile>(tile).enabled, isTrue);
      expect(find.text('Install'), findsNothing);
    });

    testWidgets(
      'a refused switch keeps a competing check from offering Install',
      (tester) async {
        frame.otaStatus = [
          stableOffer,
          {...stableOffer, 'state': 'checking'},
          stableOffer,
        ];
        frame.failures['PUT /api/ota/channel'] = 409;
        await open(tester, 'Firmware');
        await tapTile(tester, 'Release channel');
        await tester.tap(find.text('Dev'));
        await poll(tester, 3);
        await tester.pumpAndSettle();
        expect(find.textContaining('in progress'), findsOneWidget);
        expect(find.text('Install'), findsNothing);
        expect(find.text('Stable'), findsOneWidget);
      },
    );

    for (final result in ['success', 'error']) {
      testWidgets('a refused switch preserves install $result', (tester) async {
        frame.otaStatus = [
          stableOffer, // asked on connecting
          stableOffer,
          {...stableOffer, 'state': 'installing'},
          {
            ...stableOffer,
            'state': result,
            if (result == 'error') 'error_message': 'Signature mismatch',
          },
        ];
        frame.failures['PUT /api/ota/channel'] = 409;
        await open(tester, 'Firmware');
        await tapTile(tester, 'Release channel');
        await tester.tap(find.text('Dev'));
        await poll(tester, 3);
        await tester.pumpAndSettle();
        expect(find.textContaining('in progress'), findsOneWidget);
        expect(
          find.text(
            result == 'success'
                ? 'Installed. The frame restarts now.'
                : 'Signature mismatch',
          ),
          findsOneWidget,
        );
        expect(find.text('Install'), findsNothing);
      });
    }

    testWidgets('the new version shows after the restart', (tester) async {
      frame.otaStatus = [stableOffer];
      await open(tester, 'Firmware');
      await tapTile(tester, 'Install');
      await tester.tap(find.widgetWithText(FilledButton, 'Install').last);
      await poll(tester, 4);
      expect(find.text('Installed. The frame restarts now.'), findsOneWidget);

      frame.unreachable = true;
      await poll(tester, 20);
      frame
        ..unreachable = false
        ..otaStatus = [
          {
            'state': 'idle',
            'current_version': 'v2.22.0',
            'latest_version': '',
            'channel': 'stable',
          },
        ];
      await poll(tester, 4);
      expect(find.text('v2.22.0'), findsOneWidget);
      expect(find.text('Installed. The frame restarts now.'), findsNothing);
    });

    testWidgets('a request the restart swallowed does not leave an error', (
      tester,
    ) async {
      frame.otaStatus = [
        {...stableOffer, 'state': 'installing'},
      ];
      final provider = await connectedProvider(frame);
      await pumpScreen(tester, provider, const FirmwarePage());
      await poll(tester, 2);
      expect(find.text('Installing firmware…'), findsOneWidget);

      final swallowed = Completer<void>();
      frame.gate = swallowed.future;
      await poll(tester, 1);
      frame
        ..gate = null
        ..otaStatus = [
          {...stableOffer, 'state': 'idle', 'current_version': 'v2.22.0'},
        ];
      await poll(tester, 2);
      expect(provider.firmwareUpdate, isNull);
      await poll(tester, 10);
      expect(find.textContaining('Failed to load'), findsNothing);
      expect(find.text('v2.22.0'), findsWidgets);
      expect(find.text('Installing firmware…'), findsNothing);
      swallowed.complete();
      await tester.pumpAndSettle();
    });

    for (final cause in ['timeout', 'disconnect']) {
      testWidgets('install $cause polls status without repeating the POST', (
        tester,
      ) async {
        frame.otaStatus = [stableOffer];
        frame.otaAfterUpdate = [
          {...stableOffer, 'state': 'downloading'},
          {...stableOffer, 'state': 'success'},
        ];
        final reply = Completer<void>();
        frame.installReply = reply.future;
        await open(tester, 'Firmware');
        await tapTile(tester, 'Install');
        await tester.tap(find.widgetWithText(FilledButton, 'Install').last);
        await tester.pumpAndSettle();
        if (cause == 'disconnect') {
          reply.completeError(Exception('Connection closed'));
          await tester.pump();
        } else {
          await tester.pump(const Duration(seconds: 11));
        }
        await poll(tester, 3);
        expect(find.text('Installed. The frame restarts now.'), findsOneWidget);
        expect(frame.requestsTo('POST', '/api/ota/update'), hasLength(1));
        if (!reply.isCompleted) reply.complete();
        await tester.pumpAndSettle();
      });
    }

    testWidgets('a stalled status refresh cannot hide an OTA refusal', (
      tester,
    ) async {
      frame.otaStatus = [stableOffer];
      frame.failures['PUT /api/ota/channel'] = 409;
      await open(tester, 'Firmware');
      await tapTile(tester, 'Release channel');
      final put = Completer<void>();
      frame.gate = put.future;
      await tester.tap(find.text('Dev'));
      await tester.pumpAndSettle();
      final refresh = Completer<void>();
      frame.gate = refresh.future;
      put.complete();
      await tester.pump();
      await tester.pump(const Duration(seconds: 11));
      expect(find.textContaining('in progress'), findsOneWidget);
      expect(find.text('Install'), findsNothing);
      refresh.complete();
      await tester.pumpAndSettle();
      expect(find.text('Install'), findsNothing);
      await tapTile(tester, 'Check');
      await poll(tester, 3);
      expect(frame.requestsTo('POST', '/api/ota/check'), hasLength(1));
    });

    testWidgets('a channel change cannot race a new check', (tester) async {
      frame.otaStatus = [stableOffer];
      await open(tester, 'Firmware');
      await tester.scrollUntilVisible(find.text('Check'), 200);
      await tester.ensureVisible(find.text('Check'));
      await tester.pumpAndSettle();
      final gate = Completer<void>();
      frame.gate = gate.future;
      await tester.tap(find.text('Check'));
      await tester.pump();
      final tile = tester.widget<ListTile>(
        find.widgetWithText(ListTile, 'Release channel'),
      );
      expect(tile.enabled, isFalse);
      expect(find.text('Install'), findsNothing);
      gate.complete();
      await poll(tester, 3);
    });

    testWidgets('check reports up to date', (tester) async {
      await open(tester, 'Firmware');
      await openSettingsPage(tester, 'Firmware');
      expect(find.text('v2.21.0'), findsOneWidget);
      // It says idle before, too
      expect(find.text('The frame has the latest version.'), findsNothing);
      await tester.tap(find.text('Check'));
      await poll(tester, 3);
      expect(frame.requestsTo('POST', '/api/ota/check'), hasLength(1));
      expect(find.text('The frame has the latest version.'), findsOneWidget);
    });

    testWidgets('names the versions that the frame went back from', (
      tester,
    ) async {
      frame.otaStatus = [
        {
          'state': 'idle',
          'current_version': 'v2.21.0',
          'rolled_back_version': 'v2.22.0',
          'other_rolled_back_version': 'dev-abcdef0',
        },
      ];
      await open(tester, 'Firmware');
      expect(find.textContaining("v2.22.0 didn't start"), findsOne);
      expect(find.textContaining("dev-abcdef0 didn't start"), findsOne);
    });

    testWidgets("says why an automatic update didn't go through", (
      tester,
    ) async {
      frame.otaStatus = [
        {
          'state': 'idle',
          'current_version': 'v2.21.0',
          'auto_update_error': 'Battery too low to update (3510 mV)',
        },
      ];
      await open(tester, 'Firmware');
      expect(
        find.textContaining("didn't go through: Battery too low to update"),
        findsOne,
      );
    });

    testWidgets('an available update installs after confirmation', (
      tester,
    ) async {
      frame.otaAfterCheck = [
        {
          'state': 'update_available',
          'current_version': 'v2.21.0',
          'latest_version': 'v2.22.0',
        },
      ];
      await open(tester, 'Firmware');
      await openSettingsPage(tester, 'Firmware');
      await tester.tap(find.text('Check'));
      await poll(tester, 2);
      expect(find.text('Update available: v2.22.0'), findsOneWidget);
      expect(find.text('New'), findsOneWidget);
      expect(find.text('Release channel'), findsNothing);

      await tester.tap(find.text('Install'));
      await tester.pumpAndSettle();
      expect(find.textContaining('Install firmware v2.22.0?'), findsOneWidget);
      await tester.tap(find.widgetWithText(FilledButton, 'Install').last);
      await tester.pump();
      await tester.pump();
      final headers = frame
          .requestsTo('POST', '/api/ota/update')
          .single
          .headers;
      expect(headers.containsKey('x-ota-channel'), isFalse);
      expect(headers.containsKey('x-ota-version'), isFalse);
      expect(find.text('Downloading firmware…'), findsOneWidget);
      expect(find.text('40%'), findsOneWidget);
      await poll(tester, 2);
      expect(find.text('Installed. The frame restarts now.'), findsOneWidget);
    });

    testWidgets('a cancelled install sends nothing', (tester) async {
      frame.otaStatus = [
        {
          'state': 'update_available',
          'current_version': 'v2.21.0',
          'latest_version': 'v2.22.0',
        },
      ];
      await open(tester, 'Firmware');
      await tester.scrollUntilVisible(find.text('Install'), 300);
      await tester.tap(find.text('Install'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Cancel'));
      await tester.pumpAndSettle();
      expect(frame.requestsTo('POST', '/api/ota/update'), isEmpty);
    });

    testWidgets('failures show the error', (tester) async {
      frame.otaStatus = [
        {
          'state': 'update_available',
          'current_version': 'v2.21.0',
          'latest_version': 'v2.22.0',
        },
      ];
      frame.failures['POST /api/ota/update'] = 500;
      await open(tester, 'Firmware');
      await tester.scrollUntilVisible(find.text('Install'), 300);
      await tester.tap(find.text('Install'));
      await tester.pumpAndSettle();
      await tester.tap(find.widgetWithText(FilledButton, 'Install').last);
      await tester.pumpAndSettle();
      expect(find.textContaining('Failed to install:'), findsOneWidget);

      frame.failures['POST /api/ota/check'] = 500;
      await tester.tap(find.text('Check'));
      await tester.pumpAndSettle();
      expect(find.textContaining('Failed to check:'), findsOneWidget);
    });

    testWidgets('an error state from the frame is shown', (tester) async {
      frame.otaStatus = [
        {
          'state': 'error',
          'current_version': 'v2.21.0',
          'error_message': 'Signature mismatch',
        },
      ];
      await open(tester, 'Firmware');
      await tester.scrollUntilVisible(find.text('Signature mismatch'), 300);
      expect(find.text('Signature mismatch'), findsOneWidget);
    });
  });

  group('password protection', () {
    Future<void> openProtection(WidgetTester tester) async {
      await tapTile(tester, 'Password protection');
    }

    testWidgets('firmware without the setting hides it', (tester) async {
      frame.config.remove('http_auth_enabled');
      await open(tester, 'Network');
      expect(find.text('Password protection'), findsNothing);
    });

    testWidgets('shows whether it is on and a password is saved', (
      tester,
    ) async {
      await open(tester, 'Network');
      expect(find.text('Off • no password saved in this app'), findsOneWidget);
    });

    testWidgets('turning it on validates the passwords before sending', (
      tester,
    ) async {
      await open(tester, 'Network');
      await openProtection(tester);
      expect(find.text('Turn off'), findsNothing); // only when on
      await tester.tap(find.text('Turn on'));
      await tester.pumpAndSettle();
      expect(find.text('Turn on password protection'), findsOneWidget);

      Future<void> submit(String a, String b) async {
        await tester.enterText(
          find.widgetWithText(TextField, 'New password'),
          a,
        );
        await tester.enterText(
          find.widgetWithText(TextField, 'Repeat new password'),
          b,
        );
        await tester.tap(find.text('Save'));
        await tester.pumpAndSettle();
      }

      await submit('', '');
      expect(find.text('Enter a password.'), findsOneWidget);
      await submit('abc', 'abd');
      expect(find.text('The passwords do not match.'), findsOneWidget);
      await submit('a' * 64, 'a' * 64);
      expect(
        find.text('Too long: the frame accepts at most 63 bytes (this is 64).'),
        findsOneWidget,
      );
      await submit('a\u0000b', 'a\u0000b');
      expect(
        find.text('The password cannot contain a NUL character.'),
        findsOneWidget,
      );
      expect(frame.patches, isEmpty);

      await submit('s3cret', 's3cret');
      expect(frame.password, 's3cret');
      expect(find.text('Password protection is on'), findsOneWidget);
      await tester.tap(find.text('OK'));
      await tester.pumpAndSettle();
      expect(find.text('On • password saved in this app'), findsOneWidget);
    });

    testWidgets('turning it off removes the password from the frame', (
      tester,
    ) async {
      frame = FakeFrame(password: 'pw');
      final provider = await connectedProvider(
        frame,
        device: frameDevice.copyWith(password: 'pw'),
      );
      await pumpScreen(tester, provider, const SettingsScreen());
      await tester.pumpAndSettle();
      await openProtection(tester);
      await tester.tap(find.text('Turn off'));
      await tester.pumpAndSettle();
      expect(find.text('Turn off password protection?'), findsOneWidget);
      await tester.tap(find.widgetWithText(FilledButton, 'Turn off'));
      await tester.pumpAndSettle();
      expect(frame.password, '');
      expect(find.text('Password protection is off'), findsOneWidget);
      expect(provider.hasPassword, isFalse);
    });

    testWidgets('a refused change keeps the dialog open with the reason', (
      tester,
    ) async {
      await open(tester, 'Network');
      frame.failures['PATCH /api/config'] = 429;
      await openProtection(tester);
      await tester.tap(find.text('Turn on'));
      await tester.pumpAndSettle();
      await tester.enterText(
        find.widgetWithText(TextField, 'New password'),
        'x',
      );
      await tester.enterText(
        find.widgetWithText(TextField, 'Repeat new password'),
        'x',
      );
      await tester.tap(find.text('Save'));
      await tester.pumpAndSettle();
      expect(find.textContaining('refusing requests'), findsOneWidget);
      expect(find.text('Turn on password protection'), findsOneWidget);
      await tester.tap(find.text('Cancel'));
      await tester.pumpAndSettle();
      expect(find.text('Turn on password protection'), findsNothing);
    });

    testWidgets('"I already know" saves the password in the app only', (
      tester,
    ) async {
      final provider = await open(tester, 'Network');
      await openProtection(tester);
      await tester.tap(find.text("I already know the frame's password"));
      await tester.pumpAndSettle();
      expect(find.text('Clear'), findsNothing); // nothing saved yet
      await tester.enterText(find.byType(TextField), 'known');
      await tester.tap(find.text('Save'));
      await tester.pumpAndSettle();
      expect(provider.device!.password, 'known');
      expect(frame.patches, isEmpty);
    });

    testWidgets('a frame that wants a password shows a banner to enter it', (
      tester,
    ) async {
      final provider = await open(tester);
      frame.password = 'changed';
      await provider.refreshAll();
      await tester.pumpAndSettle();
      expect(find.textContaining('The frame wants a password'), findsOneWidget);
      await tester.tap(find.text('Enter'));
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextField), 'changed');
      await tester.tap(find.text('Save'));
      await tester.pumpAndSettle();
      expect(provider.needsPassword, isFalse);
      expect(find.textContaining('The frame wants a password'), findsNothing);
    });

    testWidgets('a saved password can be cleared', (tester) async {
      final provider = await connectedProvider(
        frame,
        device: frameDevice.copyWith(password: 'stale'),
      );
      await pumpScreen(tester, provider, const SettingsScreen());
      await tester.pumpAndSettle();
      await openProtection(tester);
      await tester.tap(find.text("I already know the frame's password"));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Clear'));
      await tester.pumpAndSettle();
      expect(provider.hasPassword, isFalse);
    });

    testWidgets('a lockout shows a banner without an action', (tester) async {
      final provider = await open(tester);
      frame.failures['GET /api/system-info'] = 429;
      await provider.refreshAll();
      await tester.pumpAndSettle();
      expect(
        find.textContaining('The frame is refusing requests for a while'),
        findsOneWidget,
      );
      expect(find.text('Enter'), findsNothing);
    });
  });
}
