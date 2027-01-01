import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../providers/server_provider.dart';
import '../services/device_discovery.dart';
import '../widgets/page_scaffold.dart';
import 'app_settings_screen.dart';
import 'create_screen.dart';
import 'devices_screen.dart';
import 'pages_screen.dart';
import 'server_gallery.dart';

enum _Tab { frames, photos, pages, create, settings }

/// Where the app opens: the frames, the photos and pages on the server if there
/// is one, making pictures, and the app's settings. Each keeps its place while another shows.
class HomeScreen extends StatefulWidget {
  const HomeScreen({super.key, this.createDiscovery});

  final DeviceDiscovery Function()? createDiscovery;

  @override
  State<HomeScreen> createState() => _HomeScreenState();
}

class _HomeScreenState extends State<HomeScreen> {
  final _frames = GlobalKey<DevicesScreenState>();
  _Tab _tab = _Tab.frames;

  /// Those opened so far: the others ask the server for nothing yet
  final _opened = {_Tab.frames};

  static const _ofServer = {_Tab.photos, _Tab.pages};

  final _photos = GlobalKey<ServerGalleryState>();

  void _select(_Tab tab) => setState(() {
    _tab = tab;
    _opened.add(tab);
  });

  @override
  Widget build(BuildContext context) {
    final server = context.watch<ServerProvider?>();
    final hasServer = server?.address != null;
    // To sign in again, under Settings
    final ended = server?.needsSignIn == true;
    final tabs = [
      for (final tab in _Tab.values)
        if (hasServer || !_ofServer.contains(tab)) tab,
    ];
    // The server was forgotten
    if (!tabs.contains(_tab)) _tab = _Tab.frames;
    if (!hasServer) _opened.removeAll(_ofServer);
    final bar = NavigationBar(
      selectedIndex: tabs.indexOf(_tab),
      onDestinationSelected: (i) => _select(tabs[i]),
      destinations: [
        for (final tab in tabs)
          switch (tab) {
            _Tab.frames => const NavigationDestination(
              icon: Icon(Icons.filter_frames_outlined),
              selectedIcon: Icon(Icons.filter_frames),
              label: 'Frames',
            ),
            _Tab.photos => const NavigationDestination(
              icon: Icon(Icons.photo_library_outlined),
              selectedIcon: Icon(Icons.photo_library),
              label: 'Photos',
            ),
            _Tab.pages => const NavigationDestination(
              icon: Icon(Icons.dashboard_outlined),
              selectedIcon: Icon(Icons.dashboard),
              label: 'Pages',
            ),
            _Tab.create => const NavigationDestination(
              icon: Icon(Icons.auto_awesome_outlined),
              selectedIcon: Icon(Icons.auto_awesome),
              label: 'Create',
            ),
            _Tab.settings => NavigationDestination(
              icon: Badge(
                isLabelVisible: ended,
                child: const Icon(Icons.settings_outlined),
              ),
              selectedIcon: Badge(
                isLabelVisible: ended,
                child: const Icon(Icons.settings),
              ),
              label: 'Settings',
            ),
          },
      ],
    );
    return PopScope(
      canPop: _tab == _Tab.frames,
      onPopInvokedWithResult: (popped, _) {
        if (popped) return;
        if (_tab == _Tab.photos && _photos.currentState?.back() == true) return;
        _select(_Tab.frames);
      },
      child: IndexedStack(
        index: _tab.index,
        children: [
          for (final tab in _Tab.values)
            // Each has messages and photos whose heroes would clash
            HeroMode(
              enabled: tab == _tab,
              child: !_opened.contains(tab)
                  ? const SizedBox.shrink()
                  : switch (tab) {
                      _Tab.frames => DevicesScreen(
                        key: _frames,
                        createDiscovery: widget.createDiscovery,
                        active: tab == _tab,
                        bottomBar: bar,
                      ),
                      _Tab.photos => _PhotosScreen(
                        gallery: _photos,
                        active: tab == _tab,
                        bottomBar: bar,
                      ),
                      _Tab.pages => PagesScreen(
                        active: tab == _tab,
                        bottomBar: bar,
                      ),
                      _Tab.settings => AppSettingsScreen(bottomBar: bar),
                      _Tab.create => CreateScreen(
                        active: tab == _tab,
                        bottomBar: bar,
                        onShow: (frame, picture) {
                          _select(_Tab.frames);
                          // Once the list looks for frames again
                          WidgetsBinding.instance.addPostFrameCallback(
                            (_) => _frames.currentState?.open(
                              frame,
                              picture: picture,
                            ),
                          );
                        },
                      ),
                    },
            ),
        ],
      ),
    );
  }
}

/// The photos of every source on the server.
class _PhotosScreen extends StatelessWidget {
  const _PhotosScreen({
    required this.gallery,
    required this.active,
    required this.bottomBar,
  });

  final GlobalKey<ServerGalleryState> gallery;
  final bool active;
  final Widget bottomBar;

  @override
  Widget build(BuildContext context) => PageScaffold(
    appBar: AppBar(
      toolbarHeight: 72,
      title: const Text('Photos'),
      titleTextStyle: Theme.of(context).textTheme.headlineMedium,
    ),
    body: ServerGallery(key: gallery, active: active),
    bottomNavigationBar: bottomBar,
  );
}
