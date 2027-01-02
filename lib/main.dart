import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';
import 'package:provider/provider.dart';

import 'providers/device_provider.dart';
import 'providers/server_provider.dart';
import 'screens/bluetooth_wake_dialog.dart';
import 'screens/frame_screen.dart';
import 'screens/home_screen.dart';
import 'services/device_discovery.dart';
import 'services/epaper/face_crop.dart';
import 'theme.dart';

void main() {
  registerFaceDetectorLicense();
  runApp(const PhotoFrameApp());
}

/// The app's routes. Tests build their own, with a fake in place of mDNS
/// discovery.
GoRouter buildRouter({DeviceDiscovery Function()? createDiscovery}) => GoRouter(
  initialLocation: '/devices',
  routes: [
    GoRoute(
      path: '/devices',
      builder: (context, state) => HomeScreen(createDiscovery: createDiscovery),
    ),
    GoRoute(
      path: '/frame',
      builder: (context, state) => FrameScreen(
        picture: switch (state.extra) {
          final Uint8List picture => picture,
          _ => null,
        },
      ),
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
        ChangeNotifierProvider(create: (_) => ServerProvider(), lazy: false),
        ChangeNotifierProvider(
          create: (context) => DeviceProvider()
            ..findServerRoute = context.read<ServerProvider>().routeTo
            ..reportsUp = context.read<ServerProvider>().reportsUp
            ..saveSettings = context.read<ServerProvider>().saveSettings
            ..wakePrompt = wakePromptOn(
              (router ?? _router).routerDelegate.navigatorKey,
            ),
        ),
      ],
      child: MaterialApp.router(
        title: 'ESP Frame',
        theme: appTheme(Brightness.light),
        darkTheme: appTheme(Brightness.dark),
        routerConfig: router ?? _router,
      ),
    );
  }
}
