import 'package:esp32_photoframe_app/screens/provisioning_screen.dart';
import 'package:esp32_photoframe_app/screens/wifi_qr_scan_screen.dart';
import 'package:esp32_photoframe_app/services/wifi_qr.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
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
  bool connectResult = true;
  final List<MethodCall> iotCalls = [];

  void install(WidgetTester tester) {
    final messenger = tester.binding.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(const MethodChannel('wifi_scan'), (
      call,
    ) async {
      switch (call.method) {
        case 'canStartScan':
          return canStartScan;
        case 'startScan':
          return true;
        case 'getScannedResults':
          return hotspots;
      }
      return null;
    });
    messenger.setMockMethodCallHandler(const MethodChannel('wifi_iot'), (
      call,
    ) async {
      iotCalls.add(call);
      return call.method == 'connect' ? connectResult : true;
    });
    addTearDown(() {
      messenger.setMockMethodCallHandler(
        const MethodChannel('wifi_scan'),
        null,
      );
      messenger.setMockMethodCallHandler(const MethodChannel('wifi_iot'), null);
    });
  }
}

void main() {
  late FakeSetupAp ap;
  late FakePhoneWifi wifi;

  setUp(() {
    resetStorage();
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
  }) async {
    wifi.install(tester);
    await http.runWithClient(() async {
      // Pushed, as the device list does, so Done and Cancel can pop it.
      await pumpPushed<Object>(
        tester,
        providerFor(FakeFrame()),
        ProvisioningScreen(isIOS: isIOS),
        [],
      );
      await body();
    }, () => ap.client);
  }

  /// Waits out the scan's and the connection's fixed delays.
  Future<void> wait(WidgetTester tester) async {
    for (var i = 0; i < 4; i++) {
      await tester.pump(const Duration(seconds: 1));
    }
    await tester.pumpAndSettle();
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
        expect(wifi.iotCalls.map((c) => c.method), contains('forceWifiUsage'));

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
        expect(find.text('Kitchen'), findsOneWidget);
        await submit(tester);
        expect(ap.saves.single, {
          'ssid': 'HomeNet',
          'password': 'hunter22',
          'deviceName': 'Kitchen',
          'ipMode': 'dhcp',
          'dnsServer': '',
        });
        expect(find.textContaining('configured successfully'), findsOneWidget);
        // The phone goes back to its own network.
        final last = wifi.iotCalls.last;
        expect(last.method, 'forceWifiUsage');
        expect((last.arguments as Map)['useWifi'], isFalse);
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
    }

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

    testWidgets('returning from Settings checks the connection', (
      tester,
    ) async {
      await withScreen(tester, isIOS: true, () async {
        tester.binding.handleAppLifecycleStateChanged(
          AppLifecycleState.resumed,
        );
        await tester.pumpAndSettle();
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
        await tester.enterText(
          find.widgetWithText(TextField, 'Device Name'),
          '',
        );
        // The password can be shown while typing.
        await tester.tap(find.byIcon(Icons.visibility));
        await tester.pumpAndSettle();
        expect(find.byIcon(Icons.visibility_off), findsOneWidget);
        await submit(tester);
        expect(ap.saves.single['ipMode'], 'static');
        expect(ap.saves.single['staticIp'], '10.0.0.9');
        // Blank keeps the frame's current name.
        expect(ap.saves.single['deviceName'], '');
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
