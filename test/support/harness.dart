import 'package:cached_network_image/cached_network_image.dart';
import 'package:esp32_photoframe_app/services/background.dart';
import 'package:esp32_photoframe_app/models/device.dart';
import 'package:esp32_photoframe_app/providers/device_provider.dart';
import 'package:esp32_photoframe_app/providers/server_provider.dart';
import 'package:esp32_photoframe_app/screens/bluetooth_wake_dialog.dart';
import 'package:esp32_photoframe_app/services/api_client.dart';
import 'package:esp32_photoframe_app/services/hotspot_wifi.dart';
import 'package:esp32_photoframe_app/services/wifi_binding.dart';
import 'package:flutter/material.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'fake_frame.dart';
import 'fake_image_cache.dart';
import 'fake_picture_files.dart';

/// The image cache of the screen [pumpScreen] mounted last.
late FakeImageCache imageLoads;

/// The saved frame the tests connect to. Not a .local name, so connecting
/// needs no DNS lookup.
const frameDevice = Device(name: 'Study', host: 'frame');

/// Empty preferences and secure storage, as on a fresh install.
void resetStorage([Map<String, Object> prefs = const {}]) {
  useMemoryForFramePictures();
  // What a test before this one didn't wait for never ends
  backgroundWork.clear();
  SharedPreferences.setMockInitialValues(prefs);
  FlutterSecureStorage.setMockInitialValues({});
}

/// The phone's side of frames' hotspots, recorded in [calls] rather than done
class FakeHotspotWifi implements HotspotWifi {
  @override
  bool canJoin = true;
  bool joins = true;

  /// What a WiFi scan sees; null: the phone can't scan
  Set<String>? visible;

  /// The network the phone is on
  String? currentSsid;

  @override
  Future<bool> isOn(String ssid) async => currentSsid == ssid;
  final calls = <String>[];

  /// While set, joining waits for it.
  Future<void>? gate;

  @override
  Future<bool> join(String ssid, String password) async {
    calls.add('join $ssid $password');
    await gate;
    return joins;
  }

  @override
  Future<void> leave(String? ssid) async => calls.add('leave $ssid');

  @override
  Future<Set<String>?> visibleSsids() async => visible;
}

/// A provider whose clients talk to [frame]. WiFi binding is recorded in
/// [wifiBindings] rather than done, and hotspots joined in [hotspotWifi].
DeviceProvider providerFor(
  FakeFrame frame, {
  List<bool>? wifiBindings,
  HotspotWifi? hotspotWifi,
  DateTime Function()? now,
}) => DeviceProvider(
  apiClientFactory: ({required baseUrl, required password}) =>
      ApiClient(baseUrl: baseUrl, password: password, client: frame.client),
  wifiBinding: WifiBinding((wifiOnly) async => wifiBindings?.add(wifiOnly)),
  hotspotWifi: hotspotWifi ?? FakeHotspotWifi(),
  now: now ?? DateTime.now,
);

/// A provider connected to [frame], with its first settings refresh done.
Future<DeviceProvider> connectedProvider(
  FakeFrame frame, {
  Device device = frameDevice,
  List<bool>? wifiBindings,
}) async {
  final provider = providerFor(frame, wifiBindings: wifiBindings);
  await provider.connectToDevice(device);
  await settle();
  return provider;
}

/// Lets work the provider started without awaiting it (the settings refresh
/// after connecting, say) run out. Microtasks only, so it also works under
/// a widget test's fake clock, where a zero-length timer would never fire.
Future<void> settle() async {
  for (var i = 0; i < 100; i++) {
    await Future<void>.microtask(() {});
  }
}

/// Text that the stub page for [path] shows, see [pumpScreen].
String routeMarker(String path) => 'route:$path';

/// Mounts [screen] with [provider] above it, under a router whose other
/// routes are stub pages showing [routeMarker]. The tree owns [provider]
/// and disposes it, with its timers, when the test unmounts it.
Future<void> pumpScreen(
  WidgetTester tester,
  DeviceProvider provider,
  Widget screen, {
  Size size = const Size(420, 900),
  ServerProvider? server,
}) async {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.reset);
  // Written, never read: reading would first build the real cache, which
  // goes looking for directories through a plugin tests do not have.
  CachedNetworkImageProvider.defaultCacheManager = imageLoads =
      FakeImageCache();
  final router = GoRouter(
    initialLocation: '/screen',
    routes: [
      GoRoute(path: '/screen', builder: (_, _) => screen),
      for (final path in ['/devices', '/frame'])
        GoRoute(
          path: path,
          builder: (_, _) => Scaffold(body: Text(routeMarker(path))),
        ),
    ],
  );
  provider.wakePrompt = wakePromptOn(router.routerDelegate.navigatorKey);
  await tester.pumpWidget(
    MultiProvider(
      providers: [
        ChangeNotifierProvider<DeviceProvider>(create: (_) => provider),
        if (server != null)
          ChangeNotifierProvider<ServerProvider>(create: (_) => server),
      ],
      child: MaterialApp.router(routerConfig: router),
    ),
  );
}

/// Shows [screen] pushed on top of a home page, so that popping it with a
/// result can be observed through [results].
Future<void> pumpPushed<T>(
  WidgetTester tester,
  DeviceProvider provider,
  Widget screen,
  List<T?> results, {
  Size size = const Size(420, 900),
}) async {
  await pumpScreen(
    tester,
    provider,
    Builder(
      builder: (context) => Scaffold(
        body: Center(
          child: FilledButton(
            onPressed: () async {
              results.add(
                await Navigator.of(
                  context,
                ).push<T>(MaterialPageRoute(builder: (_) => screen)),
              );
            },
            child: const Text('open'),
          ),
        ),
      ),
    ),
    size: size,
  );
  await tester.tap(find.text('open'));
  await tester.pumpAndSettle();
}

/// Shows the page [name] of the open settings, from their first or another.
Future<void> openSettingsPage(WidgetTester tester, String name) async {
  if (find.widgetWithText(AppBar, name).evaluate().isNotEmpty) return;
  if (find.widgetWithText(AppBar, 'Settings').evaluate().isEmpty) {
    await tester.pageBack();
    await tester.pumpAndSettle();
  }
  await scrollToAndTap(tester, find.widgetWithText(ListTile, name));
  expect(find.widgetWithText(AppBar, name), findsOneWidget);
}

/// The page of the settings that has the one called [title].
String settingsPageOf(String title) => const {
  'Auto rotate': 'Auto rotate',
  'Rotation schedule': 'Auto rotate',
  'Time zone': 'Auto rotate',
  'Source': 'Auto rotate',
  'Order': 'Auto rotate',
  'Custom header': 'Auto rotate',
  'Save downloaded images to Downloads album': 'Auto rotate',
  'Sleep schedule': 'Auto rotate',
  'To': 'Auto rotate',
  'Orientation': 'Picture',
  'Upside down': 'Picture',
  'WiFi network': 'Network',
  'WiFi: Hotspot': 'Network',
  'Hotspot': 'Network',
  'IP address': 'Network',
  'DNS server': 'Network',
  'Password protection': 'Network',
  'Tailscale': 'Network',
  'Home Assistant URL': 'Network',
  'Deep sleep': 'Power',
  'Low battery badge': 'Power',
  'Low battery threshold': 'Power',
  'Bluetooth wake': 'Power',
  'Put the frame to sleep': 'Power',
  'Check': 'Firmware',
  'Install': 'Firmware',
  'Release channel': 'Firmware',
  'Update firmware automatically': 'Firmware',
  'Frame name': 'About this frame',
  'Export settings': 'About this frame',
  'Import settings': 'About this frame',
  'Factory reset': 'About this frame',
}[title]!;

/// Scrolls the first scrollable until [finder] is in view, then taps it.
Future<void> scrollToAndTap(WidgetTester tester, Finder finder) async {
  await tester.scrollUntilVisible(
    finder,
    200,
    scrollable: find.byType(Scrollable).first,
  );
  // Built is not enough: it may still sit under the navigation bar.
  await tester.ensureVisible(finder);
  await tester.pumpAndSettle();
  await tester.tap(finder);
  await tester.pumpAndSettle();
}

/// Pumps, letting the engine decode images and the isolates run, until [done]
/// or nothing has run in the background for [steps] times.
Future<void> letWork(
  WidgetTester tester, {
  int steps = 40,
  Duration step = const Duration(milliseconds: 50),
  bool Function()? done,
  VoidCallback? each,
}) async {
  final waited = Stopwatch()..start();
  for (var quiet = 0; quiet < steps && !(done?.call() ?? false); quiet++) {
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 15)),
    );
    await tester.pump(step);
    each?.call();
    if (backgroundWork.isNotEmpty && waited.elapsed.inMinutes < 2) quiet = -1;
  }
}
