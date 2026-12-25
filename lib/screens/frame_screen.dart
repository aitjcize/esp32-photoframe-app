import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';
import 'package:provider/provider.dart';

import '../providers/device_provider.dart';
import 'gallery_screen.dart';
import 'settings_screen.dart';

/// An open frame: its gallery and its settings, side by side so that each
/// keeps its place while the other shows. Of one that doesn't answer, what the
/// PhotoFrame server has.
class FrameScreen extends StatefulWidget {
  const FrameScreen({super.key, this.picture});

  /// One to put on the frame, once it is open
  final Uint8List? picture;

  @override
  State<FrameScreen> createState() => _FrameScreenState();
}

class _FrameScreenState extends State<FrameScreen> {
  int _tab = 0;
  // Settings ask the frame for more, so not before they are opened
  bool _settingsOpened = false;

  void _select(int tab) {
    if (tab == 1) {
      // Nothing to show there yet: it fell asleep before saying
      final provider = context.read<DeviceProvider>();
      if (provider.config == null) provider.refreshConfig(wake: true);
    }
    setState(() {
      _tab = tab;
      _settingsOpened |= tab == 1;
    });
  }

  @override
  Widget build(BuildContext context) {
    final bar = NavigationBar(
      selectedIndex: _tab,
      onDestinationSelected: _select,
      destinations: const [
        NavigationDestination(
          icon: Icon(Icons.photo_library_outlined),
          selectedIcon: Icon(Icons.photo_library),
          label: 'Gallery',
        ),
        NavigationDestination(
          icon: Icon(Icons.settings_outlined),
          selectedIcon: Icon(Icons.settings),
          label: 'Settings',
        ),
      ],
    );
    return IndexedStack(
      index: _tab,
      children: [
        // Both show the same messages, whose heroes would clash
        HeroMode(
          enabled: _tab == 0,
          child: GalleryScreen(
            bottomBar: bar,
            active: _tab == 0,
            picture: widget.picture,
          ),
        ),
        HeroMode(
          enabled: _tab == 1,
          child: _settingsOpened
              ? SettingsScreen(bottomBar: bar)
              : const SizedBox.shrink(),
        ),
      ],
    );
  }
}

/// Goes back to the list of frames, closing whatever is open above the frame
/// that [context] is in or, as a page of its settings, over. The list
/// disconnects from it.
void leaveFrame(BuildContext context) {
  final route = ModalRoute.of(context);
  // On its way out already, below whatever was opened since
  if (route != null && !route.isActive) return;
  final router = GoRouter.of(context);
  var first = route == null;
  if (route != null) {
    // Only the router's own screens are pages to it
    final own = route.settings is Page;
    Navigator.of(context).popUntil((r) {
      if (own ? r != route : r.settings is! Page) return false;
      first = r.isFirst;
      return true;
    });
  }
  first ? router.go('/devices') : router.pop();
}
