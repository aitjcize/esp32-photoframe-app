import 'dart:async';
import 'package:esp32_photoframe_app/models/device.dart';
import 'package:esp32_photoframe_app/screens/provisioning_screen.dart';
import 'package:esp32_photoframe_app/screens/wifi_qr_scan_screen.dart';
import 'package:esp32_photoframe_app/services/bluetooth_setup.dart';
import 'package:esp32_photoframe_app/services/saved_devices.dart';
import 'package:esp32_photoframe_app/services/wifi_qr.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:esp32_photoframe_app/services/wifi_binding.dart';
import 'package:http/http.dart' as http;

import '../support/fake_frame.dart';
import '../support/harness.dart';

Map<String, Object?> accessPoint(String ssid, int level) => {
  'ssid': ssid,
  'bssid': '00:11:22:33:44:55',
  'capabilities': '[WPA2-PSK-CCMP][ESS]',
  'frequency': 2412,
  'level': level,
  'timestamp': 0,
  'standard': 4,
  'centerFrequency0': null,
  'centerFrequency1': null,
  'channelWidth': 0,
  'isPasspoint': false,
  'operatorFriendlyName': null,
  'venueName': null,
  'is80211mcResponder': false,
};

/// The phone's Wi-Fi as the wifi_scan and wifi_iot plugins report it.
class FakePhoneWifi {
  /// wifi_scan's code for canStartScan: 1 is yes.
  int canStartScan = 1;
  List<Map<String, Object?>> hotspots = [
    accessPoint('PhotoFrame - 1A2B', -40),
    accessPoint('HomeNet', -50),
  ];
  bool wifiEnabled = true;
  bool connectResult = true;
  final List<MethodCall> iotCalls = [];

  /// The app's WiFi bindings, in order (true: bound to WiFi)
  final List<bool> bindings = [];

  /// What Android answers when asked to save a network (espframe/wifi)
  bool saveResult = true;

  /// The phone's Android API level, and the network it is on
  int sdkInt = 33;
  String? currentSsid = 'PhotoFrame - 1A2B';
  final List<MethodCall> saveCalls = [];

  /// wifi_iot and espframe/wifi calls, in order
  final List<String> calls = [];

  void install(WidgetTester tester) {
    final messenger = tester.binding.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(const MethodChannel('wifi_scan'), (
      call,
    ) async {
      switch (call.method) {
        case 'canStartScan':
        case 'canGetScannedResults':
          return canStartScan;
        case 'startScan':
          return true;
        case 'getScannedResults':
          return hotspots;
      }
      return null;
    });
    messenger.setMockMethodCallHandler(const MethodChannel('espframe/wifi'), (
      call,
    ) async {
      if (call.method == 'sdkInt') return sdkInt;
      calls.add(call.method);
      saveCalls.add(call);
      return saveResult;
    });
    messenger.setMockMethodCallHandler(const MethodChannel('wifi_iot'), (
      call,
    ) async {
      iotCalls.add(call);
      calls.add(call.method);
      return switch (call.method) {
        'isEnabled' => wifiEnabled,
        'connect' => connectResult,
        'getSSID' => currentSsid,
        _ => true,
      };
    });
    addTearDown(() {
      messenger.setMockMethodCallHandler(
        const MethodChannel('wifi_scan'),
        null,
      );
      messenger.setMockMethodCallHandler(const MethodChannel('wifi_iot'), null);
      messenger.setMockMethodCallHandler(
        const MethodChannel('espframe/wifi'),
        null,
      );
    });
  }
}

class FakeSetupBle implements BluetoothSetup {
  static const qr = WifiQr(
    ssid: 'PhotoFrame - 01ABC',
    password: 'abcdefghijkl',
    type: 'WPA',
  );
  final commands = <String>[];
  bool denied = false;
  bool nothingNear = false;
  bool dropSave = false;
  bool unreachable = false;
  bool asleep = false;
  bool closed = false;
  @override
  Future<List<SetupFrame>> scan() async {
    if (denied) throw StateError('Denied');
    if (nothingNear) return [];
    return [
      asleep
          ? SetupFrame(qr.ssid, -70, wakeId: 'n32')
          : SetupFrame(qr.ssid, -70, bleId: 'id'),
    ];
  }

  @override
  Future<void> connect(
    SetupFrame frame,
    WifiQr code, {
    void Function()? onWake,
  }) async {
    expect(frame.wakeId ?? frame.bleId, asleep ? 'n32' : 'id');
    if (asleep) onWake?.call();
    if (unreachable) throw TimeoutException('No answer');
    expect(code, qr);
  }

  @override
  Future<String> request(String command) async {
    commands.add(command);
    if (command == 'info') {
      return '{"device_name":"Hall","wifi_mode":"sta","hotspot_ssid":"PhotoFrame - 01ABC"}';
    }
    if (command == 'scan') return '[{"ssid":"Home & Cafe","rssi":-55}]';
    if (dropSave) throw StateError('Connection lost');
    return 'ok';
  }

  @override
  Future<void> close() async {
    closed = true;
  }
}

void main() {
  late FakeSetupAp ap;
  late FakePhoneWifi wifi;

  /// Frames the screen reported as set up
  late List<(String, String)> configured;

  /// Leaves the name step to the test
  late bool stopAtName;

  setUp(() {
    stopAtName = false;
    resetStorage();
    configured = [];
    ap = FakeSetupAp();
    wifi = FakePhoneWifi();
    // scan() answers the scan screen; the camera view would never settle.
    WifiQrScanScreen.testScanner = (_) => const SizedBox();
  });

  tearDown(() => WifiQrScanScreen.testScanner = null);

  /// Runs [body] with the screen open and every top-level http call going
  /// to the setup hotspot [ap].
  Future<void> withScreen(
    WidgetTester tester,
    Future<void> Function() body, {
    required bool isIOS,
    FakeSetupBle? ble,
  }) async {
    wifi.install(tester);
    await http.runWithClient(() async {
      // Pushed, as the device list does, so Done and Cancel can pop it.
      await pumpPushed<Object>(
        tester,
        providerFor(FakeFrame()),
        ProvisioningScreen(
          isIOS: isIOS,
          onConfigured: (name, ssid) {
            configured.add((name, ssid));
            wifi.calls.add('configured');
          },
          bluetooth: ble == null ? null : () => ble,
          wifiBinding: WifiBinding((wifiOnly) async {
            wifi.bindings.add(wifiOnly);
          }),
        ),
        [],
      );
      await body();
    }, () => ap.client);
  }

  /// Goes past the name step, when it is showing.
  Future<void> passName(WidgetTester tester) async {
    if (stopAtName || find.text('Continue').evaluate().isEmpty) return;
    await scrollToAndTap(tester, find.text('Continue'));
    await tester.pumpAndSettle();
  }

  /// Goes back from the last step to change the name.
  Future<void> rename(WidgetTester tester, String name) async {
    await tester.tap(find.byTooltip('Rename'));
    await tester.pumpAndSettle();
    await tester.enterText(find.widgetWithText(TextField, 'Device Name'), name);
    await tester.pumpAndSettle();
    await passName(tester);
  }

  /// Waits out the scan's and the connection's fixed delays.
  Future<void> wait(WidgetTester tester) async {
    for (var i = 0; i < 4; i++) {
      await tester.pump(const Duration(seconds: 1));
    }
    await tester.pumpAndSettle();
    await passName(tester);
  }

  /// Answers the QR scan screen the connection flow pushes.
  Future<void> scan(WidgetTester tester, WifiQr? qr) async {
    expect(find.byType(WifiQrScanScreen), findsOneWidget);
    Navigator.of(tester.element(find.byType(WifiQrScanScreen))).pop(qr);
    await tester.pump();
    await tester.pump();
  }

  Future<void> configure(WidgetTester tester, String ssid) async {
    await tester.tap(find.text(ssid));
    await tester.pumpAndSettle();
    await tester.enterText(
      find.widgetWithText(TextField, 'WiFi Password'),
      'hunter22',
    );
  }

  Future<void> submit(WidgetTester tester) async {
    await scrollToAndTap(tester, find.text('Configure Device'));
    await tester.pumpAndSettle();
  }

  Future<void> openBle(WidgetTester tester, {bool asleep = false}) async {
    await wait(tester);
    expect(
      find.text(asleep ? 'Bluetooth setup \u2022 Asleep' : 'Bluetooth setup'),
      findsOneWidget,
    );
    await tester.tap(find.text(FakeSetupBle.qr.ssid));
    await tester.pumpAndSettle();
    await scan(tester, FakeSetupBle.qr);
    await tester.pumpAndSettle();
    await passName(tester);
  }

  group('naming', () {
    setUp(() => stopAtName = true);

    void phoneIn(WidgetTester tester, String zone) {
      const channel = MethodChannel('espframe/timezone');
      final messenger = tester.binding.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(channel, (_) async => zone);
      addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
    }

    Future<void> connected(WidgetTester tester) async {
      await tester.tap(find.text("I've Connected"));
      await tester.pumpAndSettle();
    }

    Future<void> toWifi(WidgetTester tester) async {
      await scrollToAndTap(tester, find.text('Continue'));
      await tester.pumpAndSettle();
    }

    testWidgets('shows every step, and suggests rooms not taken yet', (
      tester,
    ) async {
      await SavedDevices.addDevice(
        Device(name: 'Bedroom PhotoFrame', host: 'bedroom.local', port: 80),
      );
      await withScreen(tester, isIOS: true, () async {
        expect(find.text('Find your frame'), findsOneWidget);
        expect(find.text('Name it'), findsOneWidget);
        expect(find.text('Connect it'), findsOneWidget);

        await connected(tester);
        expect(find.text('Bedroom'), findsNothing);
        await tester.tap(find.text('Living Room'));
        await tester.pumpAndSettle();
        expect(
          find.text('On your network: living-room-photoframe.local'),
          findsOneWidget,
        );
        final name = find.widgetWithText(TextField, 'Device Name');
        await tester.enterText(name, 'Bedroom PhotoFrame');
        await tester.pumpAndSettle();
        expect(find.textContaining('already have a frame'), findsOneWidget);
        await tester.enterText(name, ' ');
        await tester.pumpAndSettle();
        await toWifi(tester);
        expect(find.text('Name it'), findsOneWidget); // a name is needed

        await tester.tap(find.text('Living Room'));
        await tester.pumpAndSettle();
        await toWifi(tester);
        expect(find.text('Name: Living Room PhotoFrame'), findsOneWidget);
        await configure(tester, 'HomeNet');
        await submit(tester);
        expect(ap.saves.single['deviceName'], 'Living Room PhotoFrame');
        expect(find.text('Connection: HomeNet'), findsOneWidget);
      });
    });

    testWidgets('a slow network scan does not hold the name up', (
      tester,
    ) async {
      ap.scanGate = Completer();
      await withScreen(tester, isIOS: true, () async {
        await connected(tester);
        await tester.tap(find.text('Continue')); // its spinner never settles
        await tester.pump();
        expect(find.text('Scanning WiFi networks...'), findsOneWidget);
        ap.scanGate!.complete();
        await tester.pumpAndSettle();
        expect(find.text('HomeNet'), findsOneWidget);
      });
    });

    testWidgets('a new frame gets the phone\'s time zone, in either mode', (
      tester,
    ) async {
      phoneIn(tester, 'Asia/Calcutta');
      ap.info = {'timezone': 'UTC0', 'wifi_mode': 'sta'};
      await withScreen(tester, isIOS: true, () async {
        await connected(tester);
        expect(find.text('Asia/Kolkata'), findsOneWidget);
        await toWifi(tester);
        await tester.tap(find.text('Hotspot'));
        await tester.pumpAndSettle();
        await scrollToAndTap(tester, find.text('Use Hotspot'));
        await tester.pumpAndSettle();
        expect(ap.saves.single['timezone'], 'IST-5:30');
      });
    });

    testWidgets('a frame with a time zone keeps it until another is picked', (
      tester,
    ) async {
      phoneIn(tester, 'Asia/Taipei');
      ap.info = {'timezone': 'EST5EDT,M3.2.0,M11.1.0'};
      ap.saveReply = 'error';
      await withScreen(tester, isIOS: true, () async {
        await connected(tester);
        await toWifi(tester);
        await configure(tester, 'HomeNet');
        await submit(tester);
        expect(ap.saves.single, isNot(contains('timezone')));

        await tester.tap(find.text('Retry'));
        await tester.pumpAndSettle();
        await connected(tester);
        await scrollToAndTap(tester, find.text('Time zone'));
        await tester.pumpAndSettle();
        await tester.enterText(
          find.widgetWithText(TextField, 'Search for a city'),
          'los ang',
        );
        await tester.pumpAndSettle();
        await tester.tap(find.text('America/Los Angeles'));
        await tester.pumpAndSettle();
        await toWifi(tester);
        await configure(tester, 'HomeNet');
        await submit(tester);
        expect(ap.saves.last['timezone'], 'PST8PDT,M3.2.0,M11.1.0');
      });
    });

    testWidgets('older firmware is asked for no time zone', (tester) async {
      phoneIn(tester, 'Asia/Taipei');
      await withScreen(tester, isIOS: true, () async {
        await connected(tester);
        expect(find.text('Time zone'), findsNothing);
      });
    });
  });

  testWidgets('a frame asleep during setup is listed and woken', (
    tester,
  ) async {
    final ble = FakeSetupBle()..asleep = true;
    await withScreen(tester, isIOS: true, ble: ble, () async {
      await openBle(tester, asleep: true);
      expect(ble.commands, ['info', 'scan']);
      expect(find.text('Home & Cafe'), findsOneWidget);
      // Only a finished setup ties the radio to the frame
      final prefs = await SharedPreferences.getInstance();
      expect(prefs.getString('setup_radio:${FakeSetupBle.qr.ssid}'), isNull);
      await configure(tester, 'Home & Cafe');
      await submit(tester);
      expect(prefs.getString('setup_radio:${FakeSetupBle.qr.ssid}'), 'n32');
    });
  });

  testWidgets('choosing from a long list brings the fields into view', (
    tester,
  ) async {
    ap = FakeSetupAp(
      networks: [
        for (var i = 0; i < 20; i++)
          {'ssid': 'Net $i', 'rssi': -40 - i, 'authmode': 3},
      ],
    );
    await withScreen(tester, isIOS: false, () async {
      await wait(tester);
      await tester.tap(find.text('PhotoFrame - 1A2B'));
      await tester.pumpAndSettle();
      await scan(
        tester,
        const WifiQr(ssid: 'PhotoFrame - 1A2B', password: 'p', type: 'WPA'),
      );
      await wait(tester);

      final password = find.widgetWithText(TextField, 'WiFi Password');
      await scrollToAndTap(tester, find.text('Net 15'));
      expect(find.text('Net 14'), findsNothing);
      expect(find.text('Net 15').hitTestable(), findsOneWidget);
      expect(password.hitTestable(), findsOneWidget);
      await tester.enterText(password, 'for15');

      await tester.tap(find.text('Change'));
      await tester.pumpAndSettle();
      expect(password, findsNothing);
      await tester.tap(find.text('Net 0'));
      await tester.pumpAndSettle();
      expect(find.text('for15'), findsNothing);
      await tester.enterText(password, 'for0');
      await submit(tester);
      expect(ap.saves.single['ssid'], 'Net 0');
      expect(ap.saves.single['password'], 'for0');
    });
  });

  testWidgets('a frame never reached is not reported as a lost connection', (
    tester,
  ) async {
    final ble = FakeSetupBle()..unreachable = true;
    await withScreen(tester, isIOS: true, ble: ble, () async {
      await openBle(tester);
      expect(find.textContaining('Could not connect'), findsOneWidget);
      expect(find.textContaining('Lost the Bluetooth'), findsNothing);
    });
  });

  testWidgets('one row prefers Bluetooth and saves without joining the AP', (
    tester,
  ) async {
    final ble = FakeSetupBle();
    wifi.hotspots = [
      accessPoint(FakeSetupBle.qr.ssid, -35),
      accessPoint(FakeSetupBle.qr.ssid, -40),
    ];
    await withScreen(tester, isIOS: false, ble: ble, () async {
      await wait(tester);
      expect(find.text('Found 1 device(s)'), findsOneWidget);
      await openBle(tester);
      await configure(tester, 'Home & Cafe');
      await submit(tester);
      expect(ble.commands.take(2), ['info', 'scan']);
      expect(configured, [('Hall', FakeSetupBle.qr.ssid)]);
      expect(Uri.splitQueryString(ble.commands.last.substring(5)), {
        'ssid': 'Home & Cafe',
        'password': 'hunter22',
        'deviceName': 'Hall',
        'ipMode': 'dhcp',
        'dnsServer': '',
      });
      expect(ble.closed, isTrue);
      expect(wifi.iotCalls, isEmpty);
      expect(wifi.bindings, isEmpty);
      expect(ap.saves, isEmpty);
      expect(find.textContaining('configured successfully'), findsOneWidget);
    });
  });

  testWidgets(
    'Bluetooth still works without WiFi scan, lost save needs confirmation',
    (tester) async {
      final ble = FakeSetupBle()..dropSave = true;
      wifi.canStartScan = 0;
      await withScreen(tester, isIOS: false, ble: ble, () async {
        await openBle(tester);
        await configure(tester, 'Home & Cafe');
        await submit(tester);
        expect(find.textContaining('could not be confirmed'), findsOneWidget);
        expect(find.text('Use WiFi hotspot instead'), findsOneWidget);
        expect(ap.saves, isEmpty);
        expect(wifi.iotCalls, isEmpty);
      });
    },
  );

  testWidgets('says when only Bluetooth could be searched', (tester) async {
    wifi.canStartScan = 5; // location services off
    await withScreen(tester, isIOS: false, ble: FakeSetupBle(), () async {
      await wait(tester);
      final note = find.textContaining('older firmware may be missing');
      expect(find.text(FakeSetupBle.qr.ssid), findsOneWidget);
      expect(note, findsOneWidget);

      wifi.canStartScan = 1;
      await tester.tap(find.text('Search again'));
      await wait(tester);
      expect(note, findsNothing);
      // Both kinds in one list
      expect(find.text(FakeSetupBle.qr.ssid), findsOneWidget);
      expect(find.text('PhotoFrame - 1A2B'), findsOneWidget);
    });
  });

  for (final denied in [false, true]) {
    testWidgets('iOS with nothing over Bluetooth offers the hotspot, '
        'denied = $denied', (tester) async {
      final ble = FakeSetupBle()
        ..denied = denied
        ..nothingNear = true;
      await withScreen(tester, isIOS: true, ble: ble, () async {
        await wait(tester);
        expect(find.textContaining('found over Bluetooth'), findsOneWidget);
        await tester.tap(find.text('Use WiFi hotspot instead'));
        await tester.pumpAndSettle();
        expect(find.text("I've Connected"), findsOneWidget);
      });
    });
  }

  testWidgets('iOS retries a failed hotspot setup over the hotspot', (
    tester,
  ) async {
    ap.saveReply = 'error';
    final ble = FakeSetupBle()..nothingNear = true;
    await withScreen(tester, isIOS: true, ble: ble, () async {
      await wait(tester);
      await tester.tap(find.text('Use WiFi hotspot instead'));
      await tester.pumpAndSettle();
      await tester.tap(find.text("I've Connected"));
      await tester.pumpAndSettle();
      await passName(tester);
      await configure(tester, 'HomeNet');
      await submit(tester);
      expect(find.textContaining('returned an error'), findsOneWidget);
      await tester.tap(find.text('Retry'));
      await tester.pumpAndSettle();
      expect(find.text("I've Connected"), findsOneWidget);
    });
  });

  testWidgets('iOS finds a frame on a second search', (tester) async {
    final ble = FakeSetupBle()..nothingNear = true;
    await withScreen(tester, isIOS: true, ble: ble, () async {
      await wait(tester);
      ble.nothingNear = false;
      await tester.tap(find.text('Retry'));
      await wait(tester);
      expect(find.text(FakeSetupBle.qr.ssid), findsOneWidget);
    });
  });

  testWidgets('iOS has no hotspot search to miss', (tester) async {
    wifi.canStartScan = 0;
    await withScreen(tester, isIOS: true, ble: FakeSetupBle(), () async {
      await wait(tester);
      expect(find.text(FakeSetupBle.qr.ssid), findsOneWidget);
      expect(find.textContaining('may be missing'), findsNothing);
    });
  });

  testWidgets(
    'Bluetooth permission denied leaves Android hotspot setup available',
    (tester) async {
      await withScreen(
        tester,
        isIOS: false,
        ble: FakeSetupBle()..denied = true,
        () async {
          await wait(tester);
          expect(find.text('PhotoFrame - 1A2B'), findsOneWidget);
        },
      );
    },
  );

  testWidgets('iOS can explicitly choose manual joining', (tester) async {
    await withScreen(tester, isIOS: true, ble: FakeSetupBle(), () async {
      await wait(tester);
      await tester.tap(find.text('Use WiFi hotspot instead'));
      await tester.pumpAndSettle();
      expect(find.text("I've Connected"), findsOneWidget);
    });
  });

  testWidgets('iOS can keep the hotspot over BLE without having joined it', (
    tester,
  ) async {
    final ble = FakeSetupBle();
    await withScreen(tester, isIOS: true, ble: ble, () async {
      await openBle(tester);
      await tester.tap(find.text('Hotspot'));
      await tester.pumpAndSettle();
      await scrollToAndTap(tester, find.text('Use Hotspot'));
      await tester.pumpAndSettle();
      expect(ble.commands.last, 'save:mode=hotspot&deviceName=Hall');
      expect(
        (await SavedDevices.load()).single.hotspotPassword,
        FakeSetupBle.qr.password,
      );
      expect(find.textContaining('Your phone knows'), findsNothing);
      await tester.tap(find.text('Show hotspot details'));
      await tester.pumpAndSettle();
      expect(find.text(FakeSetupBle.qr.password), findsOneWidget);
    });
  });

  testWidgets(
    'Android with WiFi off can provision over BLE but must join later',
    (tester) async {
      wifi.wifiEnabled = false;
      wifi.sdkInt = 29;
      await withScreen(tester, isIOS: false, ble: FakeSetupBle(), () async {
        await openBle(tester);
        await tester.tap(find.text('Hotspot'));
        await tester.pumpAndSettle();
        await scrollToAndTap(tester, find.text('Use Hotspot'));
        await tester.pumpAndSettle();
        expect(find.textContaining('enable WiFi'), findsOneWidget);
        expect(find.textContaining('the app joins'), findsNothing);
        await tester.tap(find.text('Show hotspot details'));
        await tester.pumpAndSettle();
        expect(find.text('Save on this phone'), findsNothing);
        expect(
          find.textContaining('location access and location services'),
          findsOneWidget,
        );
        expect(find.textContaining('http://192.168.4.1'), findsOneWidget);
      });
    },
  );

  for (final dropped in [true, false]) {
    testWidgets('BLE hotspot without location, confirmation lost = $dropped', (
      tester,
    ) async {
      final ble = FakeSetupBle()..dropSave = dropped;
      wifi.canStartScan = 5;
      await withScreen(tester, isIOS: false, ble: ble, () async {
        await openBle(tester);
        await tester.tap(find.text('Hotspot'));
        await tester.pumpAndSettle();
        expect(find.textContaining('allow location access'), findsOneWidget);
        await scrollToAndTap(tester, find.text('Use Hotspot'));
        await tester.pumpAndSettle();
        expect(ble.commands.where((e) => e.startsWith('save:')).length, 1);
        if (dropped) {
          expect(find.textContaining('could not be confirmed'), findsOneWidget);
          expect(await SavedDevices.load(), isEmpty);
        } else {
          expect(find.textContaining('allow location access'), findsOneWidget);
          expect(find.textContaining('the app joins'), findsNothing);
        }
        await tester.tap(find.text('Show hotspot details'));
        await tester.pumpAndSettle();
        expect(find.text(FakeSetupBle.qr.password), findsOneWidget);
      });
    });
  }

  group('Android', () {
    testWidgets('lists only the frames\' setup hotspots', (tester) async {
      await withScreen(tester, isIOS: false, () async {
        await wait(tester);
        expect(find.text('Found 1 device(s)'), findsOneWidget);
        expect(find.text('PhotoFrame - 1A2B'), findsOneWidget);
        expect(find.text('Signal: -40 dBm'), findsOneWidget);
        expect(find.text('HomeNet'), findsNothing);
      });
    });

    testWidgets('no hotspots says how to put a frame in setup mode', (
      tester,
    ) async {
      wifi.hotspots = [accessPoint('HomeNet', -50)];
      await withScreen(tester, isIOS: false, () async {
        await wait(tester);
        expect(find.textContaining('No PhotoFrame setup hotspots'), findsOne);
        // Retry scans again.
        wifi.hotspots = [accessPoint('PhotoFrame - 9', -40)];
        await tester.tap(find.text('Retry'));
        await wait(tester);
        expect(find.text('PhotoFrame - 9'), findsOneWidget);
      });
    });

    testWidgets('a phone that cannot scan says what to enable', (tester) async {
      wifi.canStartScan = 5; // location services off
      await withScreen(tester, isIOS: false, () async {
        await tester.pumpAndSettle();
        expect(find.textContaining('enable WiFi and location'), findsOne);
      });
    });

    testWidgets('joins with the QR password, then sends the credentials', (
      tester,
    ) async {
      ap.info = {'device_name': 'Kitchen'};
      await withScreen(tester, isIOS: false, () async {
        await wait(tester);
        await tester.tap(find.text('PhotoFrame - 1A2B'));
        await tester.pumpAndSettle();
        await scan(
          tester,
          const WifiQr(
            ssid: 'PhotoFrame - 1A2B',
            password: 'setup123',
            type: 'WPA',
          ),
        );
        expect(find.text('Connecting to PhotoFrame - 1A2B...'), findsOneWidget);
        await wait(tester);

        final connect = wifi.iotCalls.firstWhere((c) => c.method == 'connect');
        expect((connect.arguments as Map)['ssid'], 'PhotoFrame - 1A2B');
        expect((connect.arguments as Map)['password'], 'setup123');
        expect(wifi.bindings, [true]);

        // Networks strongest first, the hidden one left out.
        expect(find.text('Select your WiFi network'), findsNothing);
        final titles = tester
            .widgetList<ListTile>(find.byType(ListTile))
            .map((t) => ((t.title as Text?)?.data))
            .toList();
        expect(titles, ['HomeNet', 'Cafe', 'Weak']);
        expect(find.text('-50 dBm • Secured'), findsOneWidget);
        expect(find.text('-65 dBm'), findsOneWidget);

        await configure(tester, 'HomeNet');
        // The frame's current name is the starting point.
        expect(find.text('Name: Kitchen'), findsOneWidget);
        await submit(tester);
        expect(ap.saves.single, {
          'ssid': 'HomeNet',
          'password': 'hunter22',
          'deviceName': 'Kitchen',
          'ipMode': 'dhcp',
          'dnsServer': '',
        });
        expect(find.textContaining('configured successfully'), findsOneWidget);
        // The phone goes back to its own network, where the frame will be.
        expect(
          wifi.calls.where((m) => m == 'disconnect' || m == 'configured'),
          ['disconnect', 'configured'],
        );
        expect(wifi.bindings, [true, false]);
      });
    });

    testWidgets('setup closed before it joined a frame leaves the phone\'s '
        'WiFi alone', (tester) async {
      await withScreen(tester, isIOS: false, () async {
        await wait(tester);
        await tester.pageBack();
        await tester.pumpAndSettle();
        expect(
          wifi.iotCalls.map((c) => c.method),
          isNot(contains('disconnect')),
        );
        expect(wifi.bindings, isEmpty);
      });
    });

    testWidgets('before Android 10, setup leaves a network the phone moved '
        'on to', (tester) async {
      wifi.sdkInt = 28;
      wifi.currentSsid = 'HomeNet';
      await withScreen(tester, isIOS: false, () async {
        await wait(tester);
        await tester.tap(find.text('PhotoFrame - 1A2B'));
        await tester.pumpAndSettle();
        await scan(
          tester,
          const WifiQr(ssid: 'PhotoFrame - 1A2B', password: 'p', type: 'WPA'),
        );
        await wait(tester);
        Navigator.of(tester.element(find.byType(ProvisioningScreen))).pop();
        await tester.pumpAndSettle();
        expect(wifi.iotCalls.map((c) => c.method), contains('getSSID'));
        expect(
          wifi.iotCalls.map((c) => c.method),
          isNot(contains('disconnect')),
        );
      });
    });

    testWidgets('setup closed while waiting on the frame takes no binding', (
      tester,
    ) async {
      await withScreen(tester, isIOS: false, () async {
        await wait(tester);
        await tester.tap(find.text('PhotoFrame - 1A2B'));
        await tester.pumpAndSettle();
        await scan(
          tester,
          const WifiQr(ssid: 'PhotoFrame - 1A2B', password: 'p', type: 'WPA'),
        );
        await tester.pump(); // joined; waiting for the frame
        Navigator.of(tester.element(find.byType(ProvisioningScreen))).pop();
        await tester.pumpAndSettle(); // closed, before the wait ends
        expect(find.byType(ProvisioningScreen), findsNothing);
        await tester.pump(const Duration(seconds: 4));
        await tester.pumpAndSettle();
        expect(wifi.bindings, isEmpty);
        expect(wifi.iotCalls.last.method, 'disconnect');
      });
    });

    testWidgets('standalone hotspot mode sends only the name and saves the '
        'frame at the hotspot address (esp32-photoframe #90)', (tester) async {
      ap.info = {'device_name': 'Kitchen'};
      await withScreen(tester, isIOS: false, () async {
        await wait(tester);
        await tester.tap(find.text('PhotoFrame - 1A2B'));
        await tester.pumpAndSettle();
        await scan(
          tester,
          const WifiQr(ssid: 'PhotoFrame - 1A2B', password: 'p', type: 'WPA'),
        );
        await wait(tester);

        await rename(tester, 'Booth');
        await tester.tap(find.text('Hotspot'));
        await tester.pumpAndSettle();
        expect(find.text('HomeNet'), findsNothing);
        expect(find.widgetWithText(TextField, 'WiFi Password'), findsNothing);
        await scrollToAndTap(tester, find.text('Use Hotspot'));
        await tester.pumpAndSettle();

        expect(ap.saves.single, {'mode': 'hotspot', 'deviceName': 'Booth'});
        expect(configured, isEmpty); // saved already
        expect(find.textContaining('Hotspot mode set!'), findsOneWidget);
        // Android joined only for setup: the hotspot is saved, with the QR's
        // password, since no later wake shows the QR
        final save = wifi.saveCalls.single;
        expect(save.method, 'saveNetwork');
        expect(save.arguments, {'ssid': 'PhotoFrame - 1A2B', 'password': 'p'});
        expect(
          find.textContaining('the app joins its hotspot'),
          findsOneWidget,
        );
        expect(find.textContaining('outside the app'), findsNothing);
        // Saved with its hotspot, which the app joins to reach it
        final saved = await SavedDevices.load();
        expect(saved.single.host, kHotspotHost);
        expect(saved.single.name, 'Booth');
        expect(saved.single.hotspotSsid, 'PhotoFrame - 1A2B');
        expect(saved.single.hotspotPassword, 'p');
        expect(wifi.bindings, [true, false]);

        // The setup connection is dropped before the save: while joined,
        // Android counts it as saved and skips its prompt. The phone returns
        // to its own networks; the next bind finds the restarted hotspot.
        expect(
          wifi.calls.where((m) => m == 'disconnect' || m == 'saveNetwork'),
          ['disconnect', 'saveNetwork'],
        );
        await tester.tap(find.text('Done'));
        await tester.pumpAndSettle();
        expect(
          wifi.iotCalls.where((c) => c.method == 'disconnect'),
          hasLength(1),
        );
      });
    });

    testWidgets('a hotspot network the phone did not save is named, with its '
        'password, for joining by hand', (tester) async {
      wifi.saveResult = false;
      await withScreen(tester, isIOS: false, () async {
        await wait(tester);
        await tester.tap(find.text('PhotoFrame - 1A2B'));
        await tester.pumpAndSettle();
        await scan(
          tester,
          const WifiQr(ssid: 'PhotoFrame - 1A2B', password: 'p', type: 'WPA'),
        );
        await wait(tester);
        await tester.tap(find.text('Hotspot'));
        await tester.pumpAndSettle();
        await scrollToAndTap(tester, find.text('Use Hotspot'));
        await tester.pumpAndSettle();

        expect(
          find.textContaining('"PhotoFrame - 1A2B", password "p"'),
          findsOneWidget,
        );
        expect(
          find.textContaining('the app joins its hotspot'),
          findsOneWidget,
        );
      });
    });

    testWidgets('a frame already in hotspot mode is added as it is, with '
        'the password of the QR code it shows', (tester) async {
      ap.hotspotFrame = {'device_name': 'Booth', 'device_id': '907069115790'};
      wifi.hotspots = [accessPoint('PhotoFrame - 15790', -40)];
      await withScreen(tester, isIOS: false, () async {
        await wait(tester);
        await tester.tap(find.text('PhotoFrame - 15790'));
        await tester.pumpAndSettle();
        await scan(
          tester,
          const WifiQr(ssid: 'PhotoFrame - 15790', password: 'p', type: 'WPA'),
        );
        await wait(tester);

        // Not set up again: it serves its web UI, which has no /save
        expect(find.textContaining('already in hotspot mode'), findsOneWidget);
        expect(ap.saves, isEmpty);
        final saved = (await SavedDevices.load()).single;
        expect(saved.name, 'Booth');
        expect(
          (saved.host, saved.hotspotSsid, saved.hotspotPassword),
          (kHotspotHost, 'PhotoFrame - 15790', 'p'),
        );
      });
    });

    testWidgets('a hotspot frame added again keeps its saved API password', (
      tester,
    ) async {
      await SavedDevices.addDevice(
        const Device(
          name: 'Booth',
          host: kHotspotHost,
          password: 'api',
          hotspotSsid: 'PhotoFrame - 1A2B',
          hotspotPassword: 'old',
        ),
      );
      // Its password hides its id from the probe
      ap.hotspotFrame = {};
      ap.hotspotFrameLocked = true;
      await withScreen(tester, isIOS: false, () async {
        await wait(tester);
        await tester.tap(find.text('PhotoFrame - 1A2B'));
        await tester.pumpAndSettle();
        await scan(
          tester,
          const WifiQr(ssid: 'PhotoFrame - 1A2B', password: 'p', type: 'WPA'),
        );
        await wait(tester);
        final saved = (await SavedDevices.load()).single;
        expect((saved.password, saved.hotspotPassword), ('api', 'p'));
      });
    });

    testWidgets('a hotspot setup the frame refuses says so', (tester) async {
      ap.saveStatus = 400;
      await withScreen(tester, isIOS: false, () async {
        await wait(tester);
        await tester.tap(find.text('PhotoFrame - 1A2B'));
        await tester.pumpAndSettle();
        await scan(
          tester,
          const WifiQr(ssid: 'PhotoFrame - 1A2B', password: 'p', type: 'WPA'),
        );
        await wait(tester);
        await tester.tap(find.text('Hotspot'));
        await tester.pumpAndSettle();
        await scrollToAndTap(tester, find.text('Use Hotspot'));
        await tester.pumpAndSettle();
        expect(find.textContaining('answered 400'), findsOneWidget);
        expect(await SavedDevices.load(), isEmpty);
      });
    });

    testWidgets('an open hotspot is joined without a password', (tester) async {
      await withScreen(tester, isIOS: false, () async {
        await wait(tester);
        await tester.tap(find.text('PhotoFrame - 1A2B'));
        await tester.pumpAndSettle();
        await scan(
          tester,
          const WifiQr(ssid: 'PhotoFrame - 1A2B', password: '', type: 'nopass'),
        );
        await wait(tester);
        final connect = wifi.iotCalls.firstWhere((c) => c.method == 'connect');
        expect((connect.arguments as Map)['password'], isNull);
      });
    });

    testWidgets('a QR code for another frame is refused', (tester) async {
      await withScreen(tester, isIOS: false, () async {
        await wait(tester);
        await tester.tap(find.text('PhotoFrame - 1A2B'));
        await tester.pumpAndSettle();
        await scan(
          tester,
          const WifiQr(ssid: 'PhotoFrame - FFFF', password: 'x', type: 'WPA'),
        );
        expect(
          find.textContaining('That QR code is for "PhotoFrame - FFFF"'),
          findsOneWidget,
        );
        expect(wifi.iotCalls, isEmpty);
      });
    });

    testWidgets('backing out of the scan stays on the list', (tester) async {
      await withScreen(tester, isIOS: false, () async {
        await wait(tester);
        await tester.tap(find.text('PhotoFrame - 1A2B'));
        await tester.pumpAndSettle();
        await scan(tester, null);
        expect(find.text('PhotoFrame - 1A2B'), findsOneWidget);
        expect(wifi.iotCalls, isEmpty);
      });
    });

    testWidgets('a failed join is reported', (tester) async {
      wifi.connectResult = false;
      await withScreen(tester, isIOS: false, () async {
        await wait(tester);
        await tester.tap(find.text('PhotoFrame - 1A2B'));
        await tester.pumpAndSettle();
        await scan(
          tester,
          const WifiQr(ssid: 'PhotoFrame - 1A2B', password: 'p', type: 'WPA'),
        );
        await wait(tester);
        expect(find.text('Failed to connect to PhotoFrame - 1A2B'), findsOne);
      });
    });

    testWidgets('a frame that cannot list networks is reported', (
      tester,
    ) async {
      ap.unreachable.add('/api/wifi/scan');
      await withScreen(tester, isIOS: false, () async {
        await wait(tester);
        await tester.tap(find.text('PhotoFrame - 1A2B'));
        await tester.pumpAndSettle();
        await scan(
          tester,
          const WifiQr(ssid: 'PhotoFrame - 1A2B', password: 'p', type: 'WPA'),
        );
        await wait(tester);
        expect(
          find.textContaining('Failed to fetch WiFi networks from device'),
          findsOneWidget,
        );
      });
    });
  });

  group('iOS', () {
    Future<void> joined(WidgetTester tester) async {
      await tester.tap(find.text("I've Connected"));
      await tester.pumpAndSettle();
      await passName(tester);
    }

    testWidgets('a frame already in hotspot mode is added under the '
        'hotspot its id names', (tester) async {
      ap.hotspotFrame = {'device_name': 'Booth', 'device_id': '907069115790'};
      await withScreen(tester, isIOS: true, () async {
        await joined(tester);
        expect(find.textContaining('already in hotspot mode'), findsOneWidget);
        expect(
          (await SavedDevices.load()).single.hotspotSsid,
          'PhotoFrame - 15790',
        );
      });
    });

    testWidgets('asks to join the hotspot from the Camera app', (tester) async {
      await withScreen(tester, isIOS: true, () async {
        expect(
          find.text("Connect to your PhotoFrame's WiFi hotspot"),
          findsOneWidget,
        );
        expect(find.textContaining('with the Camera app'), findsOneWidget);
        expect(wifi.iotCalls, isEmpty);
      });
    });

    testWidgets('not on the hotspot yet says so and keeps waiting', (
      tester,
    ) async {
      ap.unreachable.add('/api/keep_alive');
      await withScreen(tester, isIOS: true, () async {
        await joined(tester);
        expect(
          find.text('Not connected to a PhotoFrame hotspot yet'),
          findsOneWidget,
        );
        expect(find.text("I've Connected"), findsOneWidget);
      });
    });

    testWidgets('a hotspot frame set up from here is saved under the '
        'hotspot the frame names', (tester) async {
      ap.info = {
        'device_name': 'Kitchen',
        'hotspot_ssid': 'PhotoFrame - 15790',
      };
      await withScreen(tester, isIOS: true, () async {
        await joined(tester);
        await tester.tap(find.text('Hotspot'));
        await tester.pumpAndSettle();
        await scrollToAndTap(tester, find.text('Use Hotspot'));
        await tester.pumpAndSettle();
        expect(
          (await SavedDevices.load()).single.hotspotSsid,
          'PhotoFrame - 15790',
        );
      });
    });

    testWidgets('a retry with another frame forgets the first one\'s '
        'hotspot', (tester) async {
      ap.info = {'hotspot_ssid': 'PhotoFrame - AAAAA'};
      ap.unreachable.add('/api/wifi/scan');
      await withScreen(tester, isIOS: true, () async {
        await joined(tester);
        await tester.tap(find.text('Retry'));
        await tester.pumpAndSettle();

        // The second frame names no hotspot
        ap.info = {};
        ap.unreachable.clear();
        await joined(tester);
        await tester.tap(find.text('Hotspot'));
        await tester.pumpAndSettle();
        await scrollToAndTap(tester, find.text('Use Hotspot'));
        await tester.pumpAndSettle();
        expect((await SavedDevices.load()).single.hotspotSsid, '');
      });
    });

    testWidgets('a retry reaching a frame already in hotspot mode saves it '
        'under its own hotspot, not the last frame\'s', (tester) async {
      ap.info = {'hotspot_ssid': 'PhotoFrame - AAAAA'};
      ap.unreachable.add('/api/wifi/scan');
      await withScreen(tester, isIOS: true, () async {
        await joined(tester);
        await tester.tap(find.text('Retry'));
        await tester.pumpAndSettle();

        ap.unreachable.clear();
        ap.hotspotFrame = {'device_name': 'B', 'device_id': '907069115790'};
        await joined(tester);
        expect(
          (await SavedDevices.load()).single.hotspotSsid,
          'PhotoFrame - 15790',
        );
      });
    });

    testWidgets('a retry after choosing the hotspot starts from home WiFi', (
      tester,
    ) async {
      ap.saveStatus = 500;
      await withScreen(tester, isIOS: true, () async {
        await joined(tester);
        await tester.tap(find.text('Hotspot'));
        await tester.pumpAndSettle();
        await scrollToAndTap(tester, find.text('Use Hotspot'));
        await tester.pumpAndSettle();
        await tester.tap(find.text('Retry'));
        await tester.pumpAndSettle();

        // The next frame is older firmware: home WiFi only
        ap.info = null;
        await joined(tester);
        expect(find.text('Use Hotspot'), findsNothing);
        expect(find.text('HomeNet'), findsOneWidget);
      });
    });

    testWidgets('older firmware is offered no hotspot mode', (tester) async {
      ap.info = null;
      await withScreen(tester, isIOS: true, () async {
        await joined(tester);
        expect(find.text('Hotspot'), findsNothing);
        expect(find.text('HomeNet'), findsOneWidget);
      });
    });

    testWidgets('standalone hotspot mode: the phone knows the hotspot', (
      tester,
    ) async {
      await withScreen(tester, isIOS: true, () async {
        await joined(tester);
        await tester.tap(find.text('Hotspot'));
        await tester.pumpAndSettle();
        await scrollToAndTap(tester, find.text('Use Hotspot'));
        await tester.pumpAndSettle();
        expect(ap.saves.single['mode'], 'hotspot');
        expect(
          find.textContaining('Your phone knows its hotspot'),
          findsOneWidget,
        );
      });
    });

    testWidgets('returning from Settings checks the connection', (
      tester,
    ) async {
      await withScreen(tester, isIOS: true, () async {
        tester.binding.handleAppLifecycleStateChanged(
          AppLifecycleState.resumed,
        );
        await tester.pumpAndSettle();
        await passName(tester);
        expect(find.text('HomeNet'), findsOneWidget);
      });
    });

    testWidgets('static IP settings from the frame are kept and sent', (
      tester,
    ) async {
      ap.info = {
        'device_name': 'Hall',
        'ip_mode': 'static',
        'static_ip': '192.168.1.50',
        'static_netmask': '255.255.255.0',
        'static_gateway': '192.168.1.1',
        'dns_server': '1.1.1.1',
      };
      await withScreen(tester, isIOS: true, () async {
        await joined(tester);
        await configure(tester, 'Cafe');
        // Advanced opens itself for a frame with static settings.
        final ip = tester.widget<TextField>(
          find.widgetWithText(TextField, 'IP Address'),
        );
        expect(ip.controller!.text, '192.168.1.50');
        await tester.enterText(
          find.widgetWithText(TextField, 'IP Address'),
          ' 192.168.1.60 ',
        );
        await submit(tester);
        expect(ap.saves.single, {
          'ssid': 'Cafe',
          'password': 'hunter22',
          'deviceName': 'Hall',
          'ipMode': 'static',
          'staticIp': '192.168.1.60',
          'staticNetmask': '255.255.255.0',
          'staticGateway': '192.168.1.1',
          'dnsServer': '1.1.1.1',
        });
        // iOS never forced the phone onto Wi-Fi, so never releases it.
        expect(wifi.iotCalls, isEmpty);
      });
    });

    testWidgets('advanced settings can be opened and set to static', (
      tester,
    ) async {
      await withScreen(tester, isIOS: true, () async {
        await joined(tester);
        await configure(tester, 'HomeNet');
        expect(find.text('IP Configuration'), findsNothing);
        await tester.tap(find.text('Advanced network settings'));
        await tester.pumpAndSettle();
        await tester.tap(find.text('Automatic (DHCP)'));
        await tester.pumpAndSettle();
        await tester.tap(find.text('Static IP').last);
        await tester.pumpAndSettle();
        await tester.enterText(
          find.widgetWithText(TextField, 'IP Address'),
          '10.0.0.9',
        );
        // The password can be shown while typing.
        await tester.tap(find.byIcon(Icons.visibility));
        await tester.pumpAndSettle();
        expect(find.byIcon(Icons.visibility_off), findsOneWidget);
        await submit(tester);
        expect(ap.saves.single['ipMode'], 'static');
        expect(ap.saves.single['staticIp'], '10.0.0.9');
      });
    });

    testWidgets('a frame that answers with an error is reported', (
      tester,
    ) async {
      ap.saveReply = 'error: bad password';
      await withScreen(tester, isIOS: true, () async {
        await joined(tester);
        await configure(tester, 'HomeNet');
        await submit(tester);
        expect(find.textContaining('Device returned an error'), findsOne);
      });
    });

    testWidgets('a frame that drops the connection while restarting is '
        'taken as done', (tester) async {
      ap.unreachable.add('/save');
      await withScreen(tester, isIOS: true, () async {
        await joined(tester);
        await configure(tester, 'HomeNet');
        await submit(tester);
        expect(find.textContaining('Credentials sent!'), findsOneWidget);
        await tester.tap(find.text('Done'));
        await tester.pumpAndSettle();
        expect(find.byType(ProvisioningScreen), findsNothing);
      });
    });

    testWidgets('a retry with another frame forgets the first one\'s '
        'settings', (tester) async {
      ap.info = {
        'device_name': 'First',
        'ip_mode': 'static',
        'static_ip': '192.168.1.50',
      };
      ap.unreachable.add('/api/wifi/scan');
      await withScreen(tester, isIOS: true, () async {
        await joined(tester);
        expect(find.textContaining('Failed to fetch WiFi networks'), findsOne);
        await tester.tap(find.text('Retry'));
        await tester.pumpAndSettle();

        // The second frame runs older firmware without provision info.
        ap.info = null;
        ap.unreachable.clear();
        await joined(tester);
        await configure(tester, 'HomeNet');
        await submit(tester);
        expect(ap.saves.single, {
          'ssid': 'HomeNet',
          'password': 'hunter22',
          'deviceName': 'PhotoFrame',
          'ipMode': 'dhcp',
          'dnsServer': '',
        });
      });
    });
  });
}
