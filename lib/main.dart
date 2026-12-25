import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';
import 'package:provider/provider.dart';

import 'providers/device_provider.dart';
import 'providers/server_provider.dart';
import 'screens/bluetooth_wake_dialog.dart';
import 'screens/devices_screen.dart';
import 'screens/gallery_screen.dart';
import 'screens/settings_screen.dart';
import 'screens/splash_screen.dart';
import 'services/device_discovery.dart';

void main() {
  runApp(const PhotoFrameApp());
}

/// The app's routes. Tests build their own, starting past the splash screen
/// and with a fake in place of mDNS discovery.
GoRouter buildRouter({
  String initialLocation = '/',
  DeviceDiscovery Function()? createDiscovery,
}) => GoRouter(
  initialLocation: initialLocation,
  routes: [
    GoRoute(path: '/', builder: (context, state) => const SplashScreen()),
    GoRoute(
      path: '/devices',
      builder: (context, state) =>
          DevicesScreen(createDiscovery: createDiscovery),
    ),
    GoRoute(
      path: '/gallery',
      builder: (context, state) => const GalleryScreen(),
    ),
    GoRoute(
      path: '/settings',
      builder: (context, state) => const SettingsScreen(),
    ),
  ],
);

final _router = buildRouter();

class PhotoFrameApp extends StatelessWidget {
  const PhotoFrameApp({super.key, this.router});

  /// Routes to use instead of the app's own; see [buildRouter].
  final GoRouter? router;

  @override
  Widget build(BuildContext context) {
    return MultiProvider(
      providers: [
        ChangeNotifierProvider(
          create: (_) => DeviceProvider()
            ..wakePrompt = wakePromptOn(
              (router ?? _router).routerDelegate.navigatorKey,
            ),
        ),
        ChangeNotifierProvider(create: (_) => ServerProvider()),
      ],
      child: MaterialApp.router(
        title: 'ESP32 PhotoFrame',
        theme: ThemeData(
          colorScheme: ColorScheme.fromSeed(seedColor: const Color(0xFFCE9160)),
          useMaterial3: true,
        ),
        darkTheme: ThemeData(
          colorScheme: ColorScheme.fromSeed(
            seedColor: const Color(0xFFCE9160),
            brightness: Brightness.dark,
          ),
          useMaterial3: true,
        ),
        routerConfig: router ?? _router,
      ),
    );
  }
}
