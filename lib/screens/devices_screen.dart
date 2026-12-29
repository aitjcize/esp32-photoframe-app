import 'dart:async';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../models/bluetooth_wake.dart';
import '../models/device.dart';
import '../models/server.dart';
import '../providers/device_provider.dart';
import '../providers/server_provider.dart';
import '../services/api_client.dart';
import '../services/bluetooth_wake.dart';
import '../services/device_discovery.dart';
import '../services/frame_details.dart';
import '../services/frame_pictures.dart';
import '../services/saved_devices.dart';
import '../services/server_client.dart';
import '../services/stored_settings.dart';
import '../services/wifi_qr.dart';
import '../widgets/frame_picture.dart';
import '../widgets/frame_tile.dart';
import '../widgets/page_scaffold.dart';
import 'busy_card.dart';
import 'bluetooth_wake_dialog.dart';
import 'hotspot_join_dialog.dart';
import 'provisioning_screen.dart';
import 'server_screen.dart';
import 'wifi_qr_scan_screen.dart';

class DevicesScreen extends StatefulWidget {
  const DevicesScreen({
    super.key,
    this.createDiscovery,
    this.active = true,
    this.bottomBar,
  });

  /// Makes the mDNS discovery this screen runs. Tests swap in a fake.
  final DeviceDiscovery Function()? createDiscovery;

  /// Whether it is on screen, rather than behind another tab
  final bool active;
  final Widget? bottomBar;

  @override
  State<DevicesScreen> createState() => DevicesScreenState();
}

/// What came of connecting to a frame: one of the two is set
typedef _Attempt = ({SystemInfo? info, Object? error});

class DevicesScreenState extends State<DevicesScreen>
    with WidgetsBindingObserver {
  // Another one each time the list comes back from an open frame
  late DeviceDiscovery _discovery;
  List<Device> _discoveredDevices = [];
  // The name of the frame just set up, until it is online
  String? _starting;
  String _startingSsid = '';
  int _setups = 0;
  // Built-in radios in range, by name: this phone's ID for each
  Map<String, String> _radios = {};
  // The search for them under way, and what ends it
  Future<void>? _looking;

  /// The radios of the last search, if it was long enough to miss none
  ({DateTime at, Set<String> names})? _heard;
  Completer<void> _stopLooking = Completer();
  List<Device> _savedDevices = [];

  /// Those on the PhotoFrame server, as last told
  ({Uri? server, List<ServerFrame> frames}) _told = (
    server: null,
    frames: const [],
  );
  final _targets = <Device, WakeTarget>{};

  /// Of their panels; see [FrameTile.shape]
  final _shapes = <Device, double>{};
  final _batteries = <Device, FrameBattery>{};

  /// When a frame said it has no battery: the server may still hold a level
  final _noBattery = <Device, DateTime>{};
  final _firmware = <Device, FrameFirmware>{};
  Set<FrameDetail> _details = const {};
  Set<String> _onlineHosts = {};
  final _pictures = <Device, Uint8List>{};
  // From when each of them is
  final _pictured = <Device, DateTime>{};
  // Whose picture was asked for since the list was opened
  final _asked = <Device>{};
  StreamSubscription<List<Device>>? _sub;
  StreamSubscription<Set<String>>? _onlineSub;
  StreamSubscription<Device>? _redrawnSub;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _redrawnSub = context.read<DeviceProvider>().redrawn.listen(_showRedrawn);
    _startLooking();
  }

  @override
  void didUpdateWidget(DevicesScreen oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.active == oldWidget.active || _frameOpen != null) return;
    if (!widget.active) return _restUnseen();
    unawaited(_loadDetails()); // They may have been changed in the settings
    if (_searching) return;
    _asked.clear();
    _startLooking();
  }

  /// Ends the search while nobody sees it: its checks keep frames awake. A
  /// frame just set up is still waited for.
  void _restUnseen() {
    if (!widget.active && _searching && _starting == null) _quitLooking();
  }

  bool _searching = false;

  void _startLooking() {
    _searching = true;
    _discovery = (widget.createDiscovery?.call() ?? DeviceDiscovery())
      ..askServer = context.read<ServerProvider?>()?.reachable
      ..askReported = context.read<ServerProvider?>()?.reported;
    _sub = _discovery.devices.listen((devices) {
      setState(() => _discoveredDevices = devices);
    });
    _onlineSub = _discovery.onlineHosts.listen((hosts) {
      setState(() => _onlineHosts = hosts);
      _askForPictures();
      _tryServerAgain();
    });
    _loadSavedDevices();
    _startScan();
    _lookForRadios();
  }

  void _quitLooking() {
    _searching = false;
    if (!_stopLooking.isCompleted) _stopLooking.complete();
    _sub?.cancel();
    _onlineSub?.cancel();
    _discovery.dispose();
  }

  // Set while a frame is open, until its screen is gone and disconnected
  Future<void>? _frameOpen;

  /// Shows the connected frame. The list stays below it, but looks for
  /// nothing meanwhile: its checks would keep the other frames awake.
  Future<void> _showFrame(DeviceProvider provider, Uint8List? picture) async {
    if (_searching) _quitLooking();
    // The search for a frame just set up ended too
    _setups++;
    _starting = null;
    _asked.clear();
    final done = Completer<void>();
    _frameOpen = done.future;
    final route = ModalRoute.of(context);
    try {
      await context.push('/frame', extra: picture);
      // It shows the frame until it has slid away, or another page covers it
      final covered = route?.secondaryAnimation;
      if (covered != null && !covered.isDismissed) {
        final gone = Completer<void>();
        void check(AnimationStatus status) {
          if (!status.isAnimating && !gone.isCompleted) gone.complete();
        }

        covered.addStatusListener(check);
        await gone.future.timeout(const Duration(seconds: 1), onTimeout: () {});
        covered.removeStatusListener(check);
      }
    } finally {
      provider.disconnect();
      _frameOpen = null;
      done.complete();
      if (mounted && widget.active) _startLooking();
    }
  }

  /// Shows the picture [device] was still drawing when it was left. With a
  /// frame open, the list reads it when that closes.
  Future<void> _showRedrawn(Device device) async {
    final saved = await FramePictures.load(device);
    if (saved != null) _showIfNewer(device, saved.picture, saved.at);
  }

  Future<void> _askForPictures() async {
    for (final device in _savedDevices) {
      if (!_onlineHosts.contains(device.onlineKey) || !_asked.add(device)) {
        continue;
      }
      unawaited(() async {
        final discovery = _discovery;
        unawaited(() async {
          final told = await discovery.battery(device);
          if (told == null || discovery != _discovery) return;
          final battery = told.toldAt(DateTime.now());
          if (battery != null) {
            _noteBattery(device, battery);
          } else if (!told.batteryConnected) {
            _forgetBattery(device);
          }
        }());
        unawaited(() async {
          final version = await discovery.firmware(device);
          if (version == null || discovery != _discovery) return;
          _noteFirmware(device, FrameFirmware.of(version, DateTime.now()));
        }());
        final picture = await discovery.picture(device);
        // An opened frame has shown newer ones, a removed one needs none
        if (picture == null || discovery != _discovery) {
          return;
        }
        final at = DateTime.now().subtract(FramePictures.drawing);
        if (!_showIfNewer(device, picture, at)) return;
        await FramePictures.save(device, picture, at: at);
      }());
    }
  }

  /// Shows [picture] of [device] unless there is one at least as new.
  bool _showIfNewer(Device device, Uint8List picture, DateTime at) {
    if (!mounted || _frameOpen != null || !_savedDevices.contains(device)) {
      return false;
    }
    if (!at.isAfter(_pictured[device] ?? DateTime(0))) return false;
    setState(() {
      _pictures[device] = picture;
      _pictured[device] = at;
    });
    return true;
  }

  /// It runs without one now.
  void _forgetBattery(Device device) {
    if (!mounted || _frameOpen != null || !_savedDevices.contains(device)) {
      return;
    }
    _noBattery[device] = DateTime.now();
    setState(() => _batteries.remove(device));
    unawaited(SavedDevices.rememberBattery(device, null));
  }

  /// Shows and keeps [battery] of [device] unless a later one is known.
  void _noteBattery(Device device, FrameBattery battery) {
    if (!mounted || _frameOpen != null || !_savedDevices.contains(device)) {
      return;
    }
    final known = _batteries[device]?.at ?? _noBattery[device];
    if (known?.isBefore(battery.at) == false) return;
    setState(() => _batteries[device] = battery);
    unawaited(SavedDevices.rememberBattery(device, battery));
  }

  /// Shows and keeps what [device] runs unless something later is known.
  void _noteFirmware(Device device, FrameFirmware? firmware) {
    if (firmware == null ||
        !mounted ||
        _frameOpen != null ||
        !_savedDevices.contains(device) ||
        _firmware[device]?.at.isBefore(firmware.at) == false) {
      return;
    }
    setState(() => _firmware[device] = firmware);
    unawaited(SavedDevices.rememberFirmware(device, firmware));
  }

  bool _tryingServer = false;

  /// So that its notice goes away once it answers: with a frame online, nothing
  /// else asks it.
  Future<void> _tryServerAgain() async {
    if (_tryingServer || context.read<ServerProvider?>()?.unreachable == null) {
      return;
    }
    _tryingServer = true;
    await _askServerForPictures();
    _tryingServer = false;
  }

  /// Fills in what the server sent to frames since this phone last saw them.
  Future<void> _askServerForPictures() async {
    final server = context.read<ServerProvider?>();
    await server?.ready;
    if (server == null || !server.isConnected || !mounted) return;
    try {
      await server.use((client) async {
        final frames = await client.frames();
        if (mounted) {
          setState(() => _told = (server: client.address, frames: frames));
        }
        for (final device in _savedDevices) {
          final frame = _onServer(frames, device);
          if (frame?.battery case final battery?) _noteBattery(device, battery);
          if (frame?.seenAt case final at?) {
            _noteFirmware(device, FrameFirmware.of(frame!.firmware, at));
          }
          if (frame == null || frame.width <= 0) continue;
          _shapes[device] = frame.aspectRatio;
          await SavedDevices.rememberShape(device, frame.aspectRatio);
        }
        if (mounted) setState(() {});
        await Future.wait([
          for (final device in _savedDevices)
            if (_onServer(frames, device) case final frame?
                when frame.pictureAt?.isAfter(
                      _pictured[device] ?? DateTime(0),
                    ) ??
                    false)
              () async {
                final picture = await client.picture(frame);
                final at = frame.pictureAt!;
                if (picture != null && _showIfNewer(device, picture, at)) {
                  await FramePictures.save(device, picture, at: at);
                }
              }(),
        ]);
      });
    } on ServerException catch (e) {
      debugPrint('Pictures from the server: $e');
    }
  }

  ServerFrame? _onServer(List<ServerFrame> frames, Device device) =>
      serverFrameOf(
        frames,
        device,
        all: _savedDevices,
        wakeId: _targets[device]?.frameId,
      );

  /// Frames on the server that the app has not, and that didn't turn up nearby.
  List<ServerFrame> _newOnServer() {
    final server = context.watch<ServerProvider?>();
    if (server?.isConnected != true || server!.address != _told.server) {
      return const [];
    }
    final frames = _told.frames;
    final known = {
      for (final device in _savedDevices) ?_onServer(frames, device)?.id,
      for (final device in _discoveredDevices)
        if (!device.isHotspot)
          ?matchServerFrame(
            frames,
            frameId: device.id,
            host: device.address,
          )?.id,
    };
    return [
      for (final frame in frames)
        if (frame.host.isNotEmpty &&
            !known.contains(frame.id) &&
            !_radios.keys.any(
              (name) => setupSsidOfRadio(name) == frame.asDevice.setupSsid,
            ))
          frame,
    ];
  }

  Future<void> _addFromServer(List<ServerFrame> frames) async {
    await SavedDevices.addServerFrames(frames);
    if (mounted) await _loadSavedDevices();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state != AppLifecycleState.resumed || !_searching) return;
    _searchAgain();
    _lookForRadios();
    _askServerForPictures();
  }

  /// Looks for frames over Bluetooth, which finds sleeping ones too. Asks for
  /// permission only when the owner [asked] for the search.
  Future<void> _lookForRadios({bool asked = false}) async {
    if (!asked && !await BluetoothWake.allowed()) return;
    // Not while a dialog or another screen uses Bluetooth
    if (!mounted ||
        _looking != null ||
        ModalRoute.of(context)?.isCurrent == false) {
      return;
    }
    final stop = _stopLooking = Completer();
    final search = _findRadios(asked, stop);
    setState(() {
      _looking = search;
    });
    await search;
    _looking = null;
    if (mounted) setState(() {});
  }

  Future<void> _findRadios(bool asked, Completer<void> stop) async {
    final seen = <String, String>{};
    var enough = false;
    _heard = null;
    try {
      await BluetoothWake.findFrames(
        (name, id) {
          seen[name] = id;
          if (mounted && _radios[name] != id) {
            setState(() => _radios = {..._radios, name: id});
            _learnFromRadios();
          }
        },
        cancelled: stop.future,
        onQuiet: () => enough = true,
      );
      // Out of range, or being set up again
      if (!stop.isCompleted) _radios = seen;
      if (enough) _heard = (at: DateTime.now(), names: {...seen.keys});
    } catch (e) {
      debugPrint('Bluetooth search: $e');
      if (!asked || !mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(e is WakeException ? '$e' : 'Bluetooth failed.'),
        ),
      );
    }
  }

  /// Saved frames added from the server never told the app how to wake them;
  /// their radios do.
  Future<void> _learnFromRadios() async {
    for (final device in _savedDevices) {
      final name = _radioOf(device);
      if (name == null || _targets[device]?.name.isNotEmpty == true) continue;
      final target = await SavedDevices.learnWakeRadio(
        device,
        name: name,
        localId: _radios[name]!,
      );
      if (!mounted) return;
      if (target == null || !_savedDevices.contains(device)) continue;
      setState(() => _targets[device] = target);
    }
  }

  /// How to wake [device], or null when nothing can.
  WakeTarget? _targetOf(Device device) =>
      _targets[device] ?? _serverTarget(device);

  /// For a frame only the server knows how to wake, as it says now. Not saved:
  /// that is for the frame to tell.
  WakeTarget? _serverTarget(Device device) {
    final server = context.read<ServerProvider?>();
    if (device.isHotspot ||
        server?.isConnected != true ||
        server!.address != _told.server) {
      return null;
    }
    // Not by its name, which another may have
    final frame = matchServerFrame(
      _told.frames,
      frameId: device.id,
      host: device.address,
    );
    if (frame == null || !frame.canWake) return null;
    return (
      frameId: frame.frameId,
      mac: '',
      localId: '',
      mode: WakeMode.pulse,
      name: '',
    );
  }

  /// Whether the radio [name] was silent in a search that is still telling.
  bool _outOfRange(String name) {
    final heard = _heard;
    return name.isNotEmpty &&
        heard != null &&
        DateTime.now().difference(heard.at) < const Duration(minutes: 1) &&
        !heard.names.any((n) => isRadioName(n, name));
  }

  // A tap is waiting for the search to end
  bool _yielding = false;

  /// Frees Bluetooth for something else. False if that must not open: another
  /// tap came first, or the screen is gone.
  Future<bool> _endLooking() async {
    if (_yielding) return false;
    _yielding = true;
    if (!_stopLooking.isCompleted) _stopLooking.complete();
    await _looking;
    _yielding = false;
    return mounted && ModalRoute.of(context)?.isCurrent != false;
  }

  /// Whether a saved frame, or the one just set up, has the radio [name].
  bool _knownRadio(String name) {
    final ssid = setupSsidOfRadio(name);
    return (_starting != null && ssid == _startingSsid) ||
        _savedDevices.any((d) => d.setupSsid == ssid) ||
        _targets.values.any(
          (t) => t.name == name || hotspotSsidFor(t.frameId) == ssid,
        );
  }

  /// The radio in range of a discovered frame, if any.
  String? _radioOf(Device device) => _radios.keys
      .where((name) => setupSsidOfRadio(name) == device.setupSsid)
      .firstOrNull;

  /// Opens a frame that isn't saved by its radio, waking it unless it is up.
  Future<void> _openRadio(String name) async {
    await _frameOpen;
    final id = _radios[name];
    final ssid = setupSsidOfRadio(name);
    if (id == null || ssid == null) return;
    if (!await _endLooking() || !mounted) return;
    final provider = context.read<DeviceProvider>();
    Device? found;
    _Attempt? first;
    var closed = false;
    final awake = await showDialog<bool>(
      context: context,
      barrierDismissible: false,
      builder: (_) => BluetoothWakeDialog(
        device: Device(name: name, host: ''),
        target: (
          frameId: '',
          mac: '',
          localId: id,
          mode: WakeMode.pulse,
          name: name,
        ),
        isReachable: () async =>
            (found = await _discovery.findAwake(ssid)) != null,
        // Kept once it is saved
        onWoken: (id) => SavedDevices.rememberSetupRadio(ssid, id),
        connect: () async {
          first = await _connectWoken(provider, found!, () => closed);
          return first != null;
        },
      ),
    );
    closed = true;
    if (awake != true || !mounted) {
      provider.disconnect();
      return;
    }
    await _connectToDevice(found!, first: first);
  }

  Future<void> _searchAgain() async {
    try {
      await _discovery.searchAgain();
    } catch (e) {
      debugPrint('Discovery error: $e');
    }
  }

  /// Shows a frame that was just set up as starting until it answers.
  Future<void> _awaitFrame(String name, String setupSsid) async {
    // Blank keeps a name this app doesn't know
    if (name.isEmpty) return;
    final setup = ++_setups;
    setState(() {
      _starting = name;
      _startingSsid = setupSsid;
    });
    final frame = await _discovery.waitForFrame(
      name: name,
      setupSsid: setupSsid,
    );
    if (frame case (:final device, :final info?)) {
      try {
        await SavedDevices.addSetUp(device, info);
        if (mounted) await _loadSavedDevices();
      } catch (e) {
        // Still listed as discovered
        debugPrint('Could not save the new frame: $e');
      }
    }
    // Another setup may have replaced it
    if (!mounted || setup != _setups) return;
    setState(() => _starting = null);
    // It may have come up under another address
    if (frame == null) await _searchAgain();
    if (!mounted) return;
    _restUnseen();
    if (frame != null) return _askAboutServer();
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text('$name is not online yet. Check what its screen says.'),
      ),
    );
  }

  /// Asks once, after a frame was set up, if there is a PhotoFrame server.
  Future<void> _askAboutServer() async {
    final server = context.read<ServerProvider?>();
    if (server == null || !await server.shouldAsk()) return;
    // Next time, if something else is open by now
    if (!mounted || ModalRoute.of(context)?.isCurrent == false) return;
    await server.asked();
    if (!mounted) return;
    final connect = await showDialog<bool>(
      context: context,
      builder: (_) => const ServerQuestionDialog(),
    );
    if (connect == true && mounted) await _openServer();
  }

  Future<void> _openServer() async {
    await Navigator.push(
      context,
      MaterialPageRoute<void>(builder: (_) => const ServerScreen()),
    );
    // Frames may have been added there
    if (mounted) await _loadSavedDevices();
  }

  Future<void> _loadDetails() async {
    final details = await FrameDetail.shown();
    if (mounted) setState(() => _details = details);
  }

  Future<void> _loadSavedDevices() async {
    final devices = await SavedDevices.load();
    await _loadDetails();
    final prefs = await SharedPreferences.getInstance();
    if (mounted) {
      _targets.clear();
      for (final device in devices) {
        final target = SavedDevices.wakeTarget(prefs, device);
        if (target != null) _targets[device] = target;
      }
      _shapes
        ..clear()
        ..addAll({
          for (final device in devices)
            device: ?SavedDevices.shape(prefs, device),
        });
      _batteries
        ..clear()
        ..addAll({
          for (final device in devices)
            device: ?SavedDevices.battery(prefs, device),
        });
      _firmware
        ..clear()
        ..addAll({
          for (final device in devices)
            device: ?SavedDevices.firmware(prefs, device),
        });
      setState(() {
        _savedDevices = devices;
        _pictures.removeWhere((device, _) => !devices.contains(device));
        _pictured.removeWhere((device, _) => !devices.contains(device));
      });
      if (_searching) _discovery.startOnlineCheck(devices);
      unawaited(_learnFromRadios());
      for (final device in devices) {
        final saved = await FramePictures.load(device);
        if (!mounted) return;
        if (saved != null) _showIfNewer(device, saved.picture, saved.at);
      }
      unawaited(_askServerForPictures());
    }
  }

  /// Opens a saved frame, waking it first if it sleeps and has a radio, and
  /// there [picture] to be put on it.
  Future<void> open(Device device, {Uint8List? picture}) async {
    await _frameOpen;
    final known = _targets[device];
    final target = known ?? _serverTarget(device);
    _Attempt? first;
    if (target != null) {
      if (!await _endLooking() || !mounted) return;
      final provider = context.read<DeviceProvider>();
      final server = context.read<ServerProvider?>();
      await server?.ready;
      if (!mounted) return;
      var closed = false, asLeft = false;
      final awake = await showDialog<bool>(
        context: context,
        barrierDismissible: false,
        builder: (_) => BluetoothWakeDialog(
          device: device,
          target: target,
          wakeByServer: serverWakeFor(server, device, target),
          outOfRange: _outOfRange(target.name),
          onlyByServer: known == null,
          onOpenAsleep: picture == null && _mayBeStored(device)
              ? () => asLeft = true
              : null,
          isReachable: () => _discovery.isReachable(device),
          onWoken: (id) async {
            // The configured address needs no remembering
            // The saved one, which an earlier pick in this dialog replaced
            final saved = _targets[device] ?? target;
            if (id == saved.localId || id == saved.mac) return;
            await SavedDevices.rememberModule(device, saved, id);
            if (mounted) await _loadSavedDevices();
          },
          connect: () async {
            first = await _connectWoken(provider, device, () => closed);
            return first != null;
          },
        ),
      );
      closed = true;
      if (awake != true || !mounted) {
        provider.disconnect();
        if (asLeft && mounted) await _openStored(provider, device);
        return;
      }
    }
    await _connectToDevice(device, first: first, picture: picture);
  }

  bool _mayBeStored(Device device) =>
      !device.isHotspot && context.read<ServerProvider?>()?.isConnected == true;

  /// The settings the PhotoFrame server keeps for [device], if any and if it
  /// can be reached.
  Future<StoredSettings?> _storedSettings(Device device) async {
    if (!_mayBeStored(device)) return null;
    try {
      return await StoredSettings.load(
        context.read<ServerProvider>(),
        (frames) => _onServer(frames, device),
      );
    } on ServerException catch (e) {
      debugPrint('Settings from the server: $e');
      return null;
    }
  }

  /// Opens them without trying the frame.
  Future<void> _openStored(DeviceProvider provider, Device device) async {
    _showConnectingDialog();
    final stored = await _storedSettings(device);
    if (!mounted) return;
    Navigator.pop(context); // dismiss spinner
    if (stored == null) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            context.read<ServerProvider>().unreachable?.message ??
                'Your server has no settings of this frame.',
          ),
        ),
      );
      return;
    }
    _showStored(provider, device, stored);
    return _showFrame(provider, null);
  }

  void _showStored(
    DeviceProvider provider,
    Device device,
    StoredSettings stored,
  ) {
    if (stored.frame.battery case final battery?) _noteBattery(device, battery);
    provider.openStored(
      device,
      stored,
      picture: _pictures[device],
      // One that isn't saved has none kept
      battery: _savedDevices.contains(device)
          ? _batteries[device]
          : stored.frame.battery,
    );
  }

  /// Connects to a frame that has just started. It may miss requests while its
  /// network settles, so one without an answer is sent again for a while. Null
  /// when none was answered. A refusal is an answer.
  Future<_Attempt?> _connectWoken(
    DeviceProvider provider,
    Device device,
    bool Function() closed,
  ) async {
    const tries = 4;
    for (var i = 1; !closed(); i++) {
      try {
        return (info: await provider.connectToDevice(device), error: null);
      } on ApiException catch (e) {
        return (info: null, error: e);
      } on WrongHotspotFrameException catch (e) {
        return (info: null, error: e);
      } catch (e) {
        if (closed()) break;
        // Its hotspot can't be joined: the caller offers a scan
        if (provider.hotspotJoinFailed) return (info: null, error: e);
        if (i == tries) {
          provider.disconnect();
          break;
        }
        await Future<void>.delayed(const Duration(seconds: 1));
      }
    }
    return null;
  }

  Future<void> _startScan() async {
    try {
      await _discovery.startDiscovery();
    } catch (e) {
      debugPrint('Discovery error: $e');
    }
  }

  /// [first] is an attempt already made.
  Future<void> _connectToDevice(
    Device device, {
    _Attempt? first,
    Uint8List? picture,
  }) async {
    await _frameOpen;
    // A frame may require a password on its own HTTP API
    // (esp32-photoframe #130). We only learn that from the 401, so connect,
    // and ask for the password when the frame demands one -- also when a
    // saved frame has had a password set (or changed) since it was added.
    var candidate = device;
    while (true) {
      if (!mounted) return;
      final made = first;
      first = null;
      if (made == null) _showConnectingDialog();

      final provider = context.read<DeviceProvider>();
      // Resolves the host and sends one request with the password. The
      // provider sends nothing else until that is answered, so a wrong
      // password costs one refusal, and the frame's lockout (after five of
      // them) is not spent on a single typo.
      SystemInfo sysInfo;
      try {
        if (made?.error case final error?) throw error;
        sysInfo = made?.info ?? await provider.connectToDevice(candidate);
      } catch (e) {
        if (!mounted) return;
        // Without [picture], which the frame itself has to take
        final stored =
            picture == null &&
                e is! ApiException &&
                e is! WrongHotspotFrameException
            ? await _storedSettings(candidate)
            : null;
        if (!mounted) return;
        if (made == null) Navigator.pop(context); // dismiss spinner
        if (stored != null) {
          _showStored(provider, candidate, stored);
          return _showFrame(provider, null);
        }
        if (e is ApiException && e.isUnauthorized) {
          final password = await _promptForPassword(
            candidate,
            rejected: candidate.password.isNotEmpty,
          );
          if (password == null || password.isEmpty) {
            provider.disconnect();
            return;
          }
          candidate = candidate.copyWith(password: password);
          continue;
        }
        if (e is WrongHotspotFrameException) {
          provider.disconnect();
          ScaffoldMessenger.of(
            context,
          ).showSnackBar(SnackBar(content: Text('$e')));
          return;
        }
        // Nothing to hold on to: with no screen watching it, a connection
        // kept here would only keep the frame awake. Tapping again retries.
        final rejoin = candidate.isHotspot && provider.hotspotJoinFailed;
        provider.disconnect();
        if (rejoin && !(e is ApiException && e.isRateLimited)) {
          final updated = await _rescanHotspot(candidate);
          if (updated == null) return;
          candidate = updated;
          continue;
        }
        // It answered, so it is up: a lockout after wrong passwords, or it
        // failed
        if (e is ApiException) {
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(
              content: Text(
                e.isRateLimited
                    ? '${describeLockout(e.retryAfter)} Wait, then try again.'
                    : 'Not connected: $e',
              ),
            ),
          );
          return;
        }
        if (!await _offerAgain(candidate)) return;
        continue;
      }

      if (!mounted) return;
      if (made == null) Navigator.pop(context); // dismiss spinner
      // Save with original host (mDNS name), not resolved IP, and the
      // hotspot a hotspot frame is joined by
      // As the provider holds it: a hotspot frame saved without its hotspot
      // (set up from an iPhone) has learned it from its id
      final connected = provider.device ?? candidate;
      // The unnamed entry opened is this frame, now under its hotspot (from
      // its id, or a QR code scanned meanwhile)
      if (connected != device) await SavedDevices.removeDevice(device);
      await SavedDevices.addDevice(
        connected.copyWith(
          name: sysInfo.deviceName.isNotEmpty
              ? sysInfo.deviceName
              : connected.name,
          id: sysInfo.deviceId.isEmpty ? null : sysInfo.deviceId,
          wakeKey: sysInfo.wakeKey,
        ),
      );
      if (!mounted) return;
      return _showFrame(provider, picture);
    }
  }

  /// Says how to wake a frame that didn't answer. Whether to try again.
  Future<bool> _offerAgain(Device device) async {
    final noServer = device.isHotspot
        ? null
        : context.read<ServerProvider?>()?.unreachable;
    return await showDialog<bool>(
          context: context,
          builder: (context) => AlertDialog(
            title: Text("${device.name} doesn't answer"),
            content: Text(
              'It is asleep${device.isHotspot ? '' : ' or not on your network'}. '
              '${device.wakeHint} Then try again.'
              '${noServer == null ? '' : '\n\n${noServer.message} ${noServer.advice}'}',
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(context, false),
                child: const Text('Cancel'),
              ),
              FilledButton(
                onPressed: () => Navigator.pop(context, true),
                child: const Text('Try again'),
              ),
            ],
          ),
        ) ??
        false;
  }

  // The app couldn't join a hotspot frame: asleep, or its hotspot password
  // changed (switched again from the web UI, or another phone). Its screen
  // shows the new one as a QR code, which updates the saved frame.
  Future<Device?> _rescanHotspot(Device device) async {
    final scan = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text("Couldn't join the frame's hotspot"),
        content: const Text(
          'Wake the frame with its button and try again. If it is awake and '
          'shows a QR code, its hotspot password has changed: scan the code '
          'to update it.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text('Scan QR code'),
          ),
        ],
      ),
    );
    if (scan != true || !mounted) return null;
    final name = device.hotspotSsid.isEmpty ? device.name : device.hotspotSsid;
    final qr = await Navigator.of(context).push<WifiQr>(
      MaterialPageRoute(builder: (_) => WifiQrScanScreen(hotspotName: name)),
    );
    if (qr == null || !mounted) return null;
    if (device.hotspotSsid.isNotEmpty && qr.ssid != device.hotspotSsid) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            'That QR code is for "${qr.ssid}", not "${device.hotspotSsid}".',
          ),
        ),
      );
      return null;
    }
    // Saved once the frame answers
    return Device(
      name: device.name,
      host: device.host,
      port: device.port,
      password: device.password,
      hotspotSsid: qr.ssid,
      hotspotPassword: qr.password,
    );
  }

  void _showConnectingDialog() {
    showDialog(
      context: context,
      barrierDismissible: false,
      builder: (_) =>
          const PopScope(canPop: false, child: BusyCard(text: 'Connecting…')),
    );
  }

  /// Asks for the frame's HTTP API password. Returns null when cancelled. The
  /// field is write-only: the frame never reports the password back, so there
  /// is nothing to prefill even when one is already stored. [rejected] says
  /// the frame refused the one just sent, saved or typed.
  Future<String?> _promptForPassword(Device device, {required bool rejected}) {
    // No controller: nothing to prefill, and the field's own state lasts
    // exactly as long as the dialog. A controller made here would have to be
    // disposed after showDialog returns, while the dialog is still animating
    // out and may rebuild the field with it.
    var password = '';
    return showDialog<String>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Password required'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              rejected
                  ? '${device.name} rejected the password. Enter the '
                        "password set on the frame's own web interface."
                  : '${device.name} is password-protected. Enter the password '
                        "set on the frame's own web interface.",
            ),
            const SizedBox(height: 16),
            TextField(
              autofocus: true,
              obscureText: true,
              decoration: const InputDecoration(
                labelText: 'Frame password',
                border: OutlineInputBorder(),
              ),
              onChanged: (v) => password = v,
              onSubmitted: (v) => Navigator.pop(context, v),
            ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, password),
            child: const Text('Connect'),
          ),
        ],
      ),
    );
  }

  void _connectManual(String host) {
    if (host.isEmpty) return;
    // Reuse the password already saved for this host, so reaching a known
    // frame by typing its address does not mean typing its password too.
    // Not so for the address all hotspot frames share.
    final saved = host == kHotspotHost
        ? -1
        : _savedDevices.indexWhere((d) => d.host == host);
    if (saved >= 0 && _targetOf(_savedDevices[saved]) != null) {
      open(_savedDevices[saved]);
      return;
    }
    _connectToDevice(
      Device(
        name: host,
        host: host,
        password: saved >= 0 ? _savedDevices[saved].password : '',
      ),
    );
  }

  void _showManualConnectDialog() {
    final controller = TextEditingController();
    showDialog(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Enter its address'),
        content: TextField(
          controller: controller,
          autofocus: true,
          decoration: const InputDecoration(
            hintText: 'IP address or hostname',
            border: OutlineInputBorder(),
          ),
          onSubmitted: (v) {
            Navigator.pop(context);
            _connectManual(v.trim());
          },
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () {
              Navigator.pop(context);
              _connectManual(controller.text.trim());
            },
            child: const Text('Connect'),
          ),
        ],
      ),
    );
  }

  Future<void> _removeSavedDevice(Device device) async {
    setState(() {
      _savedDevices = [
        for (final d in _savedDevices)
          if (d != device) d,
      ];
      _pictures.remove(device);
      _pictured.remove(device);
    });
    await SavedDevices.removeDevice(device);
    await _loadSavedDevices();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _redrawnSub?.cancel();
    if (_searching) _quitLooking();
    super.dispose();
  }

  Future<void> _setUp() async {
    await _frameOpen;
    if (!mounted || !await _endLooking() || !mounted) return;
    await Navigator.push(
      context,
      MaterialPageRoute(
        builder: (_) => ProvisioningScreen(onConfigured: _awaitFrame),
      ),
    );
    if (!mounted) return;
    // Setup may have saved a frame (a standalone hotspot one)
    _loadSavedDevices();
    _searchAgain();
    _lookForRadios();
  }

  Future<void> _showOptions(Device device) => showModalBottomSheet<void>(
    context: context,
    builder: (sheet) => SafeArea(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          ListTile(
            title: Text(
              device.name,
              style: Theme.of(context).textTheme.titleLarge,
            ),
            subtitle: Text(
              device.hotspotSsid.isEmpty ? device.host : device.hotspotSsid,
            ),
          ),
          if (device.canJoinHotspot)
            ListTile(
              leading: const Icon(Icons.qr_code),
              title: const Text('Show hotspot details'),
              onTap: () {
                Navigator.pop(sheet);
                showDialog<void>(
                  context: context,
                  builder: (_) => HotspotJoinDialog(
                    ssid: device.hotspotSsid,
                    password: device.hotspotPassword,
                  ),
                );
              },
            ),
          ListTile(
            leading: const Icon(Icons.delete_outline),
            title: const Text('Remove from this app'),
            subtitle: const Text('The frame keeps its photos and settings.'),
            onTap: () {
              Navigator.pop(sheet);
              _removeSavedDevice(device);
            },
          ),
        ],
      ),
    ),
  );

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final empty = _savedDevices.isEmpty && _starting == null;
    final nearby = _nearby(), onServer = _newOnServer();
    final noServer = context.watch<ServerProvider?>()?.unreachable;
    return PageScaffold(
      appBar: AppBar(
        toolbarHeight: 72,
        title: const Text('Frames'),
        titleTextStyle: theme.textTheme.headlineMedium,
        actions: [
          IconButton(
            icon: const Icon(Icons.add),
            tooltip: 'Set up a frame',
            onPressed: _setUp,
          ),
          const SizedBox(width: 4),
        ],
      ),
      body: SafeArea(
        child: CustomScrollView(
          slivers: [
            if (noServer != null)
              SliverPadding(
                padding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
                sliver: SliverToBoxAdapter(
                  child: Card(
                    margin: EdgeInsets.zero,
                    clipBehavior: Clip.antiAlias,
                    child: ListTile(
                      leading: const Icon(Icons.cloud_off),
                      title: Text(noServer.message),
                      subtitle: Text(noServer.advice),
                      trailing: const Icon(Icons.chevron_right),
                      onTap: _openServer,
                    ),
                  ),
                ),
              ),
            if (empty) SliverToBoxAdapter(child: _welcome(theme)) else _wall(),
            if (nearby.isNotEmpty) ..._section('Found nearby', nearby),
            if (onServer.isNotEmpty)
              ..._section(
                'On your server',
                [
                  for (final frame in onServer)
                    ListTile(
                      title: Text(frame.asDevice.name),
                      subtitle: Text(frame.host),
                      trailing: TextButton(
                        onPressed: () => _addFromServer([frame]),
                        child: const Text('Add'),
                      ),
                    ),
                ],
                action: onServer.length == 1
                    ? null
                    : TextButton(
                        onPressed: () => _addFromServer(onServer),
                        child: const Text('Add all'),
                      ),
              ),
            SliverPadding(
              padding: const EdgeInsets.fromLTRB(12, 20, 12, 24),
              sliver: SliverToBoxAdapter(
                child: Wrap(
                  alignment: WrapAlignment.center,
                  children: [
                    TextButton.icon(
                      icon: const Icon(Icons.bluetooth_searching, size: 18),
                      label: Text(
                        _looking == null
                            ? 'Find sleeping frames'
                            : 'Looking for sleeping frames…',
                      ),
                      onPressed: _looking == null
                          ? () => _lookForRadios(asked: true)
                          : null,
                    ),
                    TextButton.icon(
                      icon: const Icon(Icons.keyboard_outlined, size: 18),
                      label: const Text('Enter an address'),
                      onPressed: _showManualConnectDialog,
                    ),
                  ],
                ),
              ),
            ),
          ],
        ),
      ),
      bottomNavigationBar: widget.bottomBar,
    );
  }

  List<Widget> _section(String title, List<Widget> rows, {Widget? action}) => [
    SliverPadding(
      padding: const EdgeInsets.fromLTRB(20, 24, 20, 10),
      sliver: SliverToBoxAdapter(
        child: Row(
          children: [
            Expanded(
              child: Text(
                title,
                style: Theme.of(context).textTheme.titleMedium,
              ),
            ),
            ?action,
          ],
        ),
      ),
    ),
    SliverPadding(
      padding: const EdgeInsets.symmetric(horizontal: 16),
      sliver: SliverToBoxAdapter(
        child: Card(
          margin: EdgeInsets.zero,
          clipBehavior: Clip.antiAlias,
          child: Column(children: rows),
        ),
      ),
    ),
  ];

  Widget _welcome(ThemeData theme) => Padding(
    padding: const EdgeInsets.fromLTRB(32, 24, 32, 12),
    child: Column(
      children: [
        const SizedBox(height: 170, child: FramePicture()),
        const SizedBox(height: 28),
        Text('No frames here yet', style: theme.textTheme.titleLarge),
        const SizedBox(height: 8),
        Text(
          'Set up a new frame, or open one that is already on your WiFi.',
          textAlign: TextAlign.center,
          style: theme.textTheme.bodyMedium?.copyWith(
            color: theme.colorScheme.onSurfaceVariant,
          ),
        ),
        const SizedBox(height: 20),
        FilledButton(onPressed: _setUp, child: const Text('Set up a frame')),
      ],
    ),
  );

  /// The saved frames: one alone hangs large, more hang side by side.
  Widget _wall() {
    final count = _savedDevices.length + (_starting == null ? 0 : 1);
    return SliverPadding(
      padding: const EdgeInsets.symmetric(horizontal: 12),
      sliver: SliverLayoutBuilder(
        builder: (context, sliver) {
          // In columns, not rows: upright and wide pictures hang at one width
          final columns = count == 1
              ? 1
              : math.max(2, (sliver.crossAxisExtent / 240).ceil());
          return SliverToBoxAdapter(
            child: Center(
              child: ConstrainedBox(
                constraints: BoxConstraints(
                  maxWidth: count == 1 ? 480 : double.infinity,
                ),
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  spacing: 8,
                  children: [
                    for (var column = 0; column < columns; column++)
                      Expanded(
                        child: Column(
                          spacing: 12,
                          children: [
                            for (var i = column; i < count; i += columns)
                              _tile(i),
                          ],
                        ),
                      ),
                  ],
                ),
              ),
            ),
          );
        },
      ),
    );
  }

  Widget _tile(int index) {
    if (index == _savedDevices.length) {
      return FrameTile(name: _starting!, status: FrameStatus.starting);
    }
    final device = _savedDevices[index];
    return FrameTile(
      key: ValueKey(device),
      name: device.name,
      status: _onlineHosts.contains(device.onlineKey)
          ? FrameStatus.online
          : _targetOf(device) != null
          ? FrameStatus.canWake
          : FrameStatus.away,
      picture: _pictures[device],
      shape: _shapes[device],
      battery: _details.contains(FrameDetail.battery)
          ? _batteries[device]
          : null,
      firmware: _details.contains(FrameDetail.firmware)
          ? _firmware[device]?.version
          : null,
      heroTag: framePictureTag(device),
      onTap: () => open(device),
      onOptions: () => _showOptions(device),
    );
  }

  /// Frames that aren't saved: on the network, then by their radio.
  List<Widget> _nearby() {
    final savedHosts = _savedDevices.map((d) => d.host).toSet();
    return [
      for (final device in _discoveredDevices)
        // Hotspot frames share one address: told apart by their hotspot
        if (device.isHotspot
            ? !_savedDevices.contains(device)
            : !savedHosts.contains(device.host))
          ListTile(
            title: Text(device.name),
            subtitle: Text(device.address),
            trailing: const Icon(Icons.chevron_right),
            // Listed until the search starts over, so it may have gone to
            // sleep
            onTap: () => switch (_radioOf(device)) {
              final radio? => _openRadio(radio),
              null => _connectToDevice(device),
            },
          ),
      for (final name in _radios.keys)
        if (!_knownRadio(name) &&
            !_discoveredDevices.any((d) => _radioOf(d) == name))
          ListTile(
            title: Text(name),
            subtitle: const Text('Asleep, tap to wake'),
            trailing: const Icon(Icons.bluetooth),
            onTap: () => _openRadio(name),
          ),
    ];
  }
}
