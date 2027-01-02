import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../models/album.dart';
import '../models/bluetooth_wake.dart';
import '../models/config.dart';
import '../models/device.dart';
import '../models/firmware_update.dart';
import '../models/wifi_network.dart';
import '../services/api_client.dart';
import '../services/frame_http_client.dart';
import '../services/frame_panel.dart';
import '../services/frame_pictures.dart';
import '../services/hotspot_wifi.dart';
import '../services/saved_devices.dart';
import '../services/server_client.dart';
import '../services/epaper/panel.dart';
import '../services/stored_settings.dart';
import '../services/wifi_binding.dart';

/// Builds the client for a frame. Tests swap in one backed by a mock.
typedef ApiClientFactory =
    ApiClient Function({required String baseUrl, required String password});

ApiClient _defaultApiClient({
  required String baseUrl,
  required String password,
}) => ApiClient(baseUrl: baseUrl, password: password);

/// For the user: how long the frame said to wait, from the Retry-After of
/// its refusal, or 'a while' when it did not say.
String describeWait(Duration? wait) {
  if (wait == null) return 'a while';
  final seconds = wait.inSeconds;
  if (seconds < 90) return '$seconds second${seconds == 1 ? '' : 's'}';
  return '${(seconds / 60).ceil()} minutes';
}

/// For the user: the frame answered 429 (esp32-photoframe #130). Too many
/// wrong passwords came from this phone's address, and the frame refuses
/// every request, right password or not, until [wait] is over.
String describeLockout(Duration? wait) =>
    'The frame is refusing requests for ${describeWait(wait)} after wrong '
    'passwords.';

/// Why changing the frame's own password failed. [message] is written for the
/// user. [applied] is true when the frame did take the new password and only
/// confirming it afterwards failed: the app then holds the new password, since
/// the old one no longer works.
class FramePasswordException implements Exception {
  const FramePasswordException(this.message, {this.applied = false});

  final String message;
  final bool applied;

  @override
  String toString() => message;
}

/// The frame that answered at the hotspot address is another hotspot frame:
/// the phone is on [reached]'s hotspot, not [expected]'s
class WrongHotspotFrameException implements Exception {
  const WrongHotspotFrameException(this.reached, this.expected);

  final String reached;
  final String expected;

  @override
  String toString() =>
      'The phone is on "$reached", not "$expected". Join "$expected" in '
      'WiFi settings, then try again.';
}

/// The phone could not join the hotspot frame's hotspot: nothing is sent to
/// whatever answers at the shared address, which may be another frame
class HotspotJoinFailedException implements Exception {
  const HotspotJoinFailedException(this.ssid);

  final String ssid;

  @override
  String toString() => 'Could not join "$ssid"';
}

/// The connection was given up, or replaced by another, while it was being made.
class ConnectionReplacedException implements Exception {
  const ConnectionReplacedException();

  @override
  String toString() => 'The connection was cancelled';
}

/// Wakes [target], the radio of [device], and waits until the frame answers.
/// False when the user gave up.
typedef WakePrompt =
    Future<bool> Function({
      required Device device,
      required WakeTarget target,
      required Future<bool?> Function() isReachable,
      required Future<void> Function(String id) onWoken,
    });

/// Asks the user's server for a way to [device], for when the phone is not on
/// the frame's network. Null at once if there is no server to ask.
typedef FindServerRoute = Future<ServerRoute?>? Function(Device device);

/// See `ServerProvider.saveSettings`.
typedef SaveSettings =
    Future<Future<void> Function()?> Function(
      Device device,
      String frameId,
      SettingsChange change,
      Future<void> Function(SettingsChange) tell,
    );

/// The changes to a frame under way: each starts from what the one before left
class _Changes {
  int count = 0;
  Future<void> last = Future.value();

  /// The settings without those shown before they are saved
  DeviceConfig? saved;
  final shown = <Map<String, dynamic>>[];

  /// Why the one before failed, if the frame was not woken for it
  FrameAsleepException? asleep;
}

typedef _IdentityRead = ({int revision, SystemInfo info});

typedef _ConfigRead = ({
  int revision,
  DeviceConfig config,

  /// Read along with it when the frame can have a wake radio
  _IdentityRead? identity,
});

class DeviceProvider extends ChangeNotifier {
  DeviceProvider({
    ApiClientFactory apiClientFactory = _defaultApiClient,
    WifiBinding? wifiBinding,
    HotspotWifi hotspotWifi = HotspotWifi.shared,
    DateTime Function() now = DateTime.now,
  }) : _newApiClient = apiClientFactory,
       _wifiBinding = wifiBinding ?? WifiBinding.shared,
       _hotspotWifi = hotspotWifi,
       _now = now;

  final ApiClientFactory _newApiClient;
  final WifiBinding _wifiBinding;
  final HotspotWifi _hotspotWifi;

  // The frame hotspot this app joined, to leave with the frame
  String? _joinedHotspot;
  bool _hotspotJoinFailed = false;

  /// Whether the app could not join the hotspot frame it connected to (no
  /// password known, or the frame refused it): what a failed first request
  /// may come down to besides the frame being asleep
  bool get hotspotJoinFailed => _hotspotJoinFailed;

  /// The app's WiFi binding, for requests to internet services meanwhile
  WifiBinding get wifiBinding => _wifiBinding;
  final DateTime Function() _now;

  // Counts connections and disconnects, to tell which one is current
  int _connection = 0;

  // Whether this connection already set the frame's clock
  bool _clockSet = false;

  /// The firmware refuses longer passwords (esp32-photoframe #130).
  static const int maxFramePasswordBytes = 63;

  Device? _device;
  ApiClient? _apiClient;
  String? _apiBaseUrl;
  SystemInfo? _systemInfo;
  BatteryInfo? _batteryInfo;

  DeviceConfig? _config;
  int _configRevision = 0;
  int _lastAppliedRevision = 0;
  int _identityRevision = 0;
  int _lastIdentityRevision = 0;

  /// Shows the wake over whatever screen needs the frame. Without one, no
  /// request wakes it.
  WakePrompt? wakePrompt;
  WakeTarget? _wakeTarget;

  /// Without one, a frame is only reached on its own network.
  FindServerRoute? findServerRoute;

  /// Whether a frame that doesn't answer told the user's server that it is up:
  /// it answers nothing while it draws a picture.
  Future<bool> Function(Device device)? reportsUp;

  /// Saves settings with the user's server, for that to know them and to pass
  /// them on. Without one the frame is told itself.
  SaveSettings? saveSettings;
  final _changes = Expando<_Changes>();
  _Changes _changesOf(ApiClient client) => _changes[client] ??= _Changes();

  /// Saves [change], which is shown at once.
  Future<void> _send(ApiClient client, SettingsChange change) {
    final device = _device!, frameId = _systemInfo?.deviceId ?? '';
    final changes = _changesOf(client);
    Future<void> tell(SettingsChange change) async {
      if (change.processing case final all?) {
        await client.setProcessingSettings(all);
      }
      if (change.palette case final all?) await client.setPaletteSettings(all);
      if (change.config.isEmpty) return;
      await client.updateConfig(change.config);
      if (_isCurrent(client)) {
        await _forgetReplacedWake(device, frameId, change.config);
      }
    }

    final shared = change.shared.config;
    void show() {
      if (!_isCurrent(client)) return;
      _config = changes.saved?.changedBy({
        for (final updates in changes.shown) ...updates,
      });
      notifyListeners();
    }

    final shows =
        saveSettings != null &&
        shared.isNotEmpty &&
        _config?.changedBy(shared) != null;
    if (shows) {
      if (changes.shown.isEmpty) changes.saved = _config;
      changes.shown.add(shared);
      // Not undone by a read that began before
      _lastAppliedRevision = ++_configRevision;
      show();
    }
    Future<void> Function()? after;
    Future<void> send(bool together) async {
      var saved = true;
      try {
        // Asked once to wake it for changes made together
        if (together) {
          if (changes.asleep case final asleep?) throw asleep;
        }
        changes.asleep = null;
        if (saveSettings case final save?) {
          after = await save(device, frameId, change, tell);
        } else {
          await tell(change);
        }
      } catch (e) {
        saved = e is KeptOnServerException;
        rethrow;
      } finally {
        changes.count--;
        if (shows) {
          changes.shown.remove(shared);
          if (saved) {
            changes.saved = changes.saved?.changedBy(shared);
          } else {
            show();
          }
        }
      }
    }

    final together = changes.count > 0;
    changes.count++;
    final sent = changes.last.then((_) => send(together));
    changes.last = sent.then(
      (_) => after?.call(),
      onError: (Object e) =>
          changes.asleep = e is FrameAsleepException ? e : null,
    );
    return sent;
  }

  /// A module that was turned off or replaced is not offered any more.
  Future<void> _forgetReplacedWake(
    Device device,
    String frameId,
    Map<String, dynamic> updates,
  ) async {
    final wake = _config?.bluetoothWake;
    if (updates['bt_wake_enabled'] == false ||
        (updates.containsKey('bt_wake_mode') &&
            updates['bt_wake_mode'] != wake?.effectiveMode.name) ||
        (updates.containsKey('bt_wake_mac') &&
            updates['bt_wake_mac'] != wake?.mac)) {
      await SavedDevices.invalidateWakeTarget(device, frameId);
      await _loadWakeTarget();
    }
  }

  /// Has [write] change the frame itself, after the changes under way, and the
  /// server read it then. Throws if another frame was opened meanwhile.
  Future<T> writeToFrame<T>(Future<T> Function(ApiClient client) write) {
    final client = _apiClient!, device = _device!;
    final frameId = _systemInfo?.deviceId ?? '';
    final changes = _changesOf(client);
    changes.count++;
    final written = changes.last
        .then((_) {
          if (!_isCurrent(client)) throw StateError('Frame disconnected.');
          return write(client);
        })
        .whenComplete(() => changes.count--);
    changes.last = () async {
      try {
        await written;
        final read = await saveSettings?.call(
          device,
          frameId,
          const SettingsChange(),
          (_) async {},
        );
        await read?.call();
      } catch (_) {
        // The caller has it
      }
    }();
    return written;
  }

  /// The way to the open frame through the server, once it was needed
  ServerRoute? _route;

  /// Whether the frame is reached through the server: the phone is away from
  /// the frame's network.
  bool get throughServer => _apiClient?.throughServer ?? false;

  /// The host the frame answers at, or '' through the server, which has not
  /// told it.
  String get frameHost =>
      throughServer ? '' : Uri.parse(_apiClient?.baseUrl ?? '').host;

  bool get _canWake => wakePrompt != null && _wakeTarget != null;

  /// Out of reach, but the next thing the user does with it wakes it. Not
  /// while the periodic requests are stopped, for a password or because the
  /// phone is on another frame's hotspot.
  bool get asleep =>
      _deviceOffline && _canWake && (_keepAliveTimer ?? _retryTimer) != null;

  Future<void> _loadWakeTarget() async {
    final prefs = await SharedPreferences.getInstance();
    final device = _device;
    _wakeTarget = device == null
        ? null
        : SavedDevices.wakeTarget(prefs, device);
    _keptShape = device == null ? null : SavedDevices.shape(prefs, device);
  }

  /// Of the open frame's panel, from when the app last saw it
  double? _keptShape;

  /// Width over height of the open frame's panel as it hangs, if known
  double? get shape =>
      (_stored != null || _config != null) &&
          (_systemInfo?.displayWidth ?? _stored?.frame.width ?? 0) > 0
      ? panel.aspectRatio
      : _keptShape;

  /// Keeps the shape for the list of frames, once the frame has told it.
  Future<void> _keepShape() async {
    final device = _device, shape = this.shape;
    if (device == null || _stored != null || shape == null) return;
    if (shape == _keptShape) return;
    _keptShape = shape;
    await SavedDevices.rememberShape(device, shape);
  }

  /// The same for its panel, for making pictures for it while it sleeps.
  Future<void> _keepPanel() async {
    final device = _device, config = _config;
    final info = _systemInfo, stored = _stored?.frame;
    final width = info?.displayWidth ?? stored?.width ?? 0;
    if (device == null || config == null || width <= 0) return;
    await SavedDevices.rememberPanel(
      device,
      FramePanel(
        width: width,
        height: info?.displayHeight ?? stored?.height ?? 0,
        portrait: config.displayOrientation == 'portrait',
        displayType: info?.displayType ?? stored?.displayType ?? '',
      ),
    );
  }

  ApiClient _wakingClient(String baseUrl, String password) {
    final client = _clientAt(baseUrl, password);
    // Shared by this client's requests, not by those to the next frame
    Future<void>? waking;
    if (findServerRoute != null && _device?.isHotspot == false) {
      Future<bool>? finding;
      client.reroute = () =>
          finding ??= _reroute(client).whenComplete(() => finding = null);
    }
    return client
      ..canWake = (() => _canWake && _isCurrent(client))
      ..wake = () =>
          waking ??= _wakeFrame(client).whenComplete(() => waking = null);
  }

  ApiClient _clientAt(String baseUrl, String password) =>
      _newApiClient(baseUrl: baseUrl, password: password)..route = _route;

  Future<void> _wakeFrame(ApiClient client) async {
    final device = _device, target = _wakeTarget, prompt = wakePrompt;
    if (device == null || target == null || prompt == null) {
      throw const FrameAsleepException();
    }
    final lastBaseUrl = client.baseUrl;
    var wokenBaseUrl = lastBaseUrl;
    final woken = await prompt(
      device: device,
      target: target,
      isReachable: () => _isReachable(
        client,
        device,
        onAnswer: (baseUrl) => wokenBaseUrl = baseUrl,
      ),
      onWoken: (id) async {
        final saved = _wakeTarget;
        if (saved == null || id == saved.localId || id == saved.mac) return;
        await SavedDevices.rememberModule(device, saved, id);
        await _loadWakeTarget();
      },
    );
    // Another frame may be opened during any wait: leave its hotspot alone
    void checkCurrent() {
      if (!_isCurrent(client)) throw const FrameAsleepException();
    }

    if (!woken) throw const FrameAsleepException();
    checkCurrent();
    if (wokenBaseUrl != lastBaseUrl) {
      _goTo(client, wokenBaseUrl);
    }
    if (device.isHotspot && !await _answers(client.baseUrl)) {
      checkCurrent();
      await _leaveHotspot();
      checkCurrent();
      await _reachHotspot(device);
      checkCurrent();
      if (_hotspotJoinFailed) {
        throw const FrameAsleepException(
          "The frame is awake, but the app could not join its hotspot.",
        );
      }
    }
    client.unverified = true;
    try {
      if (!await _checkWoken(client, device, target.frameId)) {
        throw const FrameAsleepException(
          'Another frame answered. Open the frame again from the list.',
        );
      }
    } catch (_) {
      // Nothing, the background included, goes to an address not told apart
      if (_isCurrent(client)) _goTo(client, lastBaseUrl);
      rethrow;
    }
    client.unverified = false;
    checkCurrent();
    _keepAliveFailures = 0;
    if (_deviceOffline && !_needsPassword) {
      _deviceOffline = false;
      notifyListeners();
    }
  }

  /// The address may be another frame's by now, and the request must not go to
  /// any but [frameId]. Whether that one answers; throws if nothing can tell.
  Future<bool> _checkWoken(
    ApiClient client,
    Device device,
    String frameId,
  ) async {
    try {
      final (revision: _, :info) = await _readIdentity(
        client,
        device,
        timeout: _firstRequestTimeout,
      );
      return info.deviceId == frameId;
    } on WrongHotspotFrameException catch (e) {
      throw FrameAsleepException('$e');
    } on ApiException {
      rethrow; // A refused password is handled as for any request
    } catch (_) {
      throw const FrameAsleepException(
        'The frame is awake but not answering yet. Nothing was sent. Try again '
        'in a moment.',
      );
    }
  }

  /// Whether the frame answers now, or null when this phone can't tell. It may
  /// have a new address, which [onAnswer] gets: a cancelled wake keeps the old.
  Future<bool?> _isReachable(
    ApiClient client,
    Device device, {
    required void Function(String baseUrl) onAnswer,
  }) async {
    if (device.isHotspot) {
      final visible = await _hotspotWifi.visibleSsids();
      if (visible != null && device.hotspotSsid.isNotEmpty) {
        return visible.contains(device.hotspotSsid);
      }
      return await _answers(client.baseUrl) ? true : null;
    }
    final last = client.baseUrl;
    if (findServerRoute != null) {
      final way = await _wayTo(device);
      if (way.answers == true) onAnswer(way.baseUrl);
      if (way.answers case final answers?) return answers;
    }
    final baseUrl = await _resolve(
      device,
      fallback: last,
    ).timeout(const Duration(seconds: 3), onTimeout: () => last);
    if (!await _answers(baseUrl)) return false;
    onAnswer(baseUrl);
    return true;
  }

  /// How long the frame has to answer by itself before the server is tried too
  static const _headStart = Duration(seconds: 1);
  static const _directPatience = Duration(seconds: 3);
  static const _routePatience = Duration(seconds: 5);

  /// Where [device] answers: on this network if it does, or else through the
  /// server. Null for "answers" leaves that open: there is no server to ask, or
  /// another frame took its place, as far as that knows.
  Future<({String baseUrl, bool? answers})> _wayTo(Device device) async {
    final finding = device.isHotspot ? null : findServerRoute?.call(device);
    if (finding == null) {
      return (baseUrl: await _resolve(device), answers: null);
    }
    var directly = device.baseUrl;
    // The server's word counts: elsewhere, the address may be anyone's
    var replaced = false, known = false;
    final found = finding.then<ServerRoute?>(
      (route) => route,
      onError: (Object _) => null,
    );
    final direct = () async {
      directly = await _resolve(device);
      final there = await _isAt(directly, device, _directPatience);
      replaced = there == null;
      return there ?? false;
    }().timeout(_directPatience, onTimeout: () => false);
    if (await direct.timeout(_headStart, onTimeout: () => false)) {
      return (baseUrl: directly, answers: true);
    }
    final answer = Completer<String?>();
    void take(String? baseUrl) {
      if (!answer.isCompleted) answer.complete(baseUrl);
    }

    final connection = _connection;
    final through = () async {
      final route = await found;
      if (route == null) return;
      known = true;
      final there = await _isAt(route.baseUrl, device, _routePatience, route);
      if (there == null) known = false;
      if (there != true) return;
      // Another frame may be open by now
      if (_disposed || connection != _connection) return;
      _route = route;
      _apiClient?.route = route;
      take(route.baseUrl);
    }().timeout(_routePatience, onTimeout: () {});
    unawaited(
      Future.wait([
        direct.then((there) => there ? take(directly) : null),
        through,
      ]).whenComplete(() => take(null)),
    );
    final baseUrl = await answer.future;
    return baseUrl != null
        ? (baseUrl: baseUrl, answers: true)
        : (baseUrl: directly, answers: replaced && !known ? null : false);
  }

  /// Whether [device] answers at [baseUrl], null for another frame. Elsewhere
  /// its address may be anyone's, who must not get its password. Nor would the
  /// frame forgive many wrong ones.
  Future<bool?> _isAt(
    String baseUrl,
    Device device,
    Duration patience, [
    ServerRoute? route,
  ]) async {
    final probe = _newApiClient(baseUrl: baseUrl, password: '')..route = route;
    try {
      final info = await probe.getSystemInfo().timeout(patience);
      final id = info.deviceId;
      final own = device.id.isEmpty ? _systemInfo?.deviceId ?? '' : device.id;
      // Old firmware has no ID to tell, but always a panel
      if (id.isEmpty) return info.displayWidth > 0;
      return own.isEmpty || id == own ? true : null;
    } on ApiException catch (e) {
      // Up, and refusing this phone or the server. Many a router answers 401 to
      // everything, but with a page.
      return e.isJson &&
          (e.isRateLimited || e.statusCode == (route == null ? 401 : 409));
    } catch (_) {
      return false;
    } finally {
      probe.dispose();
    }
  }

  /// Has [client] go where the frame answers now. False if it does nowhere.
  Future<bool> _reroute(ApiClient client) async {
    final device = _device;
    if (device == null || !_isCurrent(client)) return false;
    final way = await _wayTo(device);
    if (way.answers != true || !_isCurrent(client)) return false;
    _goTo(client, way.baseUrl);
    return true;
  }

  void _goTo(ApiClient client, String baseUrl) {
    if (client.baseUrl == baseUrl) return;
    client.baseUrl = _apiBaseUrl = baseUrl;
    notifyListeners();
  }

  /// Leaves the server out again once the phone is back on the frame's network.
  Future<void> _preferDirect(ApiClient client) async {
    final device = _device;
    if (device == null || !client.throughServer) return;
    final baseUrl = await _resolve(
      device,
    ).timeout(_directPatience, onTimeout: () => device.baseUrl);
    final there = await _isAt(baseUrl, device, _directPatience);
    if (there == true && _isCurrent(client) && client.throughServer) {
      _goTo(client, baseUrl);
    }
  }

  // Without the password: a wrong one would count towards the lockout
  Future<bool> _answers(String baseUrl) async {
    final probe = _newApiClient(baseUrl: baseUrl, password: '');
    try {
      return await probe.isUp().timeout(const Duration(seconds: 3));
    } catch (_) {
      return false;
    } finally {
      probe.dispose();
    }
  }

  Future<_IdentityRead> _readIdentity(
    ApiClient client,
    Device device, {
    bool wake = false,
    Duration? timeout,
  }) async {
    final revision = ++_identityRevision;
    final info = await client.getSystemInfo(wake: wake, timeout: timeout);
    // Every hotspot frame uses the same IP. The phone can switch at any time.
    final reached = hotspotSsidFor(info.deviceId);
    if (device.isHotspot &&
        device.hotspotSsid.isNotEmpty &&
        reached.isNotEmpty &&
        reached != device.hotspotSsid) {
      throw WrongHotspotFrameException(reached, device.hotspotSsid);
    }
    return (revision: revision, info: info);
  }

  /// Also saves how to wake the frame: system info is what tells it.
  Future<void> _acceptIdentity(_IdentityRead reply) async {
    final device = _device;
    // An older reply can't bring back a module replaced since
    if (device == null || reply.revision <= _lastIdentityRevision) return;
    _lastIdentityRevision = reply.revision;
    final info = reply.info;
    if (_systemInfo != null && _systemInfo!.deviceId != info.deviceId) {
      _lastAppliedRevision = ++_configRevision;
      _config = null;
    }
    _systemInfo = info;
    try {
      await SavedDevices.checkWakeIdentity(device, info.deviceId);
      await SavedDevices.cacheWakeRadio(
        device,
        info.deviceId,
        info.deviceId.isEmpty ? null : info.wakeRadio,
      );
      await _loadWakeTarget();
    } catch (e) {
      debugPrint('Could not save how to wake the frame: $e');
    }
    // For the list of frames
    if (FrameFirmware.of(info.firmwareVersion, DateTime.now())
        case final runs?) {
      await SavedDevices.rememberFirmware(device, runs);
    }
  }

  Future<_IdentityRead> _verifyWakeIdentity(
    ApiClient client,
    Device device, {
    bool wake = false,
    Duration? timeout,
  }) async {
    final known = _systemInfo?.deviceId ?? '';
    final reply = await _readIdentity(
      client,
      device,
      wake: wake,
      timeout: timeout,
    );
    final actual = reply.info.deviceId;
    if (_isCurrent(client) && known.isNotEmpty && actual != known) {
      await SavedDevices.checkWakeIdentity(device, actual);
      throw StateError(
        'Frame identity changed. Reconnect before configuring wake.',
      );
    }
    return reply;
  }

  Future<_ConfigRead> _readConfig(ApiClient client, {bool wake = false}) async {
    final revision = ++_configRevision;
    final config = await client.getConfig(wake: wake);
    final device = _device;
    _IdentityRead? identity;
    if (_isCurrent(client) &&
        device != null &&
        (config.bluetoothWake != null ||
            _config?.bluetoothWake != null ||
            (device.isHotspot && device.hotspotSsid.isNotEmpty) ||
            await SavedDevices.hasWakeAssociation(
              device,
              _systemInfo?.deviceId ?? '',
            ))) {
      identity = await _verifyWakeIdentity(client, device);
    }
    return (revision: revision, config: config, identity: identity);
  }

  Future<void> _acceptConfig(_ConfigRead reply) async {
    // An older GET cannot undo a PATCH or a later successful config read.
    if (reply.revision > _lastAppliedRevision) {
      _lastAppliedRevision = reply.revision;
      _config = reply.config;
    }
    if (reply.identity case final identity?) await _acceptIdentity(identity);
    await _keepShape();
    await _keepPanel();
  }

  List<Album> _albums = [];
  Uint8List? _picture;
  bool _loading = false;
  String? _error;
  Timer? _keepAliveTimer;
  Timer? _backgroundRefreshTimer;

  /// Sends the first request of a password again when the frame did not
  /// answer it, or refused it with a lockout. See [_firstRequest].
  Timer? _retryTimer;
  int _keepAliveFailures = 0;
  bool _deviceOffline = false;
  bool _needsPassword = false;
  bool _lockedOut = false;
  Duration? _lockoutWait;

  /// Set while [changeFramePassword] waits on the frame. Once the frame
  /// applies the new password, requests still in flight with the old one are
  /// answered 401; those must not raise [needsPassword] for a password that
  /// is being replaced on purpose.
  bool _changingPassword = false;

  // Cached device settings (refreshed every 5 min)
  Map<String, dynamic>? _processingSettings;
  Map<String, dynamic>? _paletteSettings;

  bool get deviceOffline => _deviceOffline;

  /// The frame answered 401: it has a password and the one we hold is missing
  /// or stale. Distinct from [deviceOffline], which means unreachable.
  bool get needsPassword => _needsPassword;

  /// The frame answered 429: too many wrong passwords came from this phone's
  /// address, and it refuses every request, right password or not, until the
  /// lockout ends (esp32-photoframe #130). It is reachable, and the refusal
  /// says nothing about the password held here -- the frame refuses before
  /// looking at it -- so this is neither [deviceOffline] nor [needsPassword].
  /// The keep-alive goes on asking, and the next answer clears it.
  bool get lockedOut => _lockedOut;

  /// How long the frame said to wait when it last refused with 429, from its
  /// Retry-After; null when it did not say. Meaningful while [lockedOut].
  Duration? get lockoutWait => _lockoutWait;

  /// Whether a password is stored for the connected frame.
  bool get hasPassword => _device?.password.isNotEmpty ?? false;

  /// How the frame makes its pictures; see [ProcessingSettings]
  Map<String, dynamic>? get processingSettings =>
      _stored?.processing ?? _processingSettings;
  Map<String, dynamic>? get paletteSettings =>
      _stored?.palette ?? _paletteSettings;

  /// The open frame's board, or ''
  String get board => _systemInfo?.board ?? _stored?.frame.board ?? '';

  /// The kind of panel the open frame has, or '' if it isn't known
  String get displayType =>
      _systemInfo?.displayType ?? _stored?.frame.displayType ?? '';

  /// The open frame's panel, as it hangs
  Panel get panel {
    final info = _systemInfo, kept = _stored?.frame;
    return Panel(
      width: info?.displayWidth ?? kept?.width ?? 0,
      height: info?.displayHeight ?? kept?.height ?? 0,
      portrait: _config?.displayOrientation == 'portrait',
      grayLevels: grayLevelsOf(displayType),
      measured: paletteSettings,
    );
  }

  /// Has the frame make its pictures as in [settings] from now on. Returns why
  /// it failed, or null.
  Future<Object?> updateProcessing(Map<String, dynamic> settings) async {
    if (_stored case final stored?) {
      return _updateStored(stored, const {}, processing: settings);
    }
    final client = _apiClient;
    if (client == null) return 'The frame is not connected.';
    try {
      await _send(client, SettingsChange(processing: settings));
      if (!_isCurrent(client)) return null;
      _processingSettings = settings;
      notifyListeners();
      return null;
    } catch (e) {
      if (e is KeptOnServerException && _isCurrent(client)) {
        _processingSettings = settings;
        notifyListeners();
      }
      return e;
    }
  }

  /// Tells the frame that its panel was measured to look as in [palette].
  /// Returns why it failed, or null.
  Future<Object?> updateCalibration(Map<String, dynamic> palette) async {
    if (_stored case final stored?) {
      return _updateStored(stored, const {}, palette: palette);
    }
    final client = _apiClient;
    if (client == null) return 'The frame is not connected.';
    try {
      await _send(client, SettingsChange(palette: palette));
      if (!_isCurrent(client)) return null;
      _paletteSettings = palette;
      notifyListeners();
      return null;
    } catch (e) {
      if (e is KeptOnServerException && _isCurrent(client)) {
        _paletteSettings = palette;
        notifyListeners();
      }
      return e;
    }
  }

  Device? get device => _device;
  ApiClient? get apiClient => _apiClient;

  /// Background requests wait for the first authenticated reply. A typo
  /// must cost only one of the frame's limited password attempts.
  ApiClient? get verifiedApiClient =>
      _keepAliveTimer != null && !_lockedOut ? _apiClient : null;

  SystemInfo? get systemInfo => _systemInfo;
  BatteryInfo? get batteryInfo => _batteryInfo;

  FrameBattery? _battery;

  /// What the open frame last said of its battery, also of one that sleeps
  FrameBattery? get battery => _deviceOffline ? _battery?.asleep : _battery;

  DeviceConfig? get config => _config;
  List<Album> get albums => _albums;

  /// The picture on the frame, or the last one seen there
  Uint8List? get picture => _picture;
  bool get loading => _loading;
  String? get error => _error;
  bool get isConnected => _device != null && _systemInfo != null;

  /// Connect to a device. If the host is a .local mDNS name,
  /// resolves to IP first for reliable HTTP. The original device
  /// (with mDNS hostname) is kept for persistence.
  ///
  /// Then asks the frame for its system info with the device's password, and
  /// returns it. The keep-alive and the background refresh start only once
  /// that is answered: the frame locks a client out after five wrong
  /// passwords, so a wrong one must cost one refused request, not the four
  /// those would send at once. Throws what that request threw -- an
  /// [ApiException] that [ApiException.isUnauthorized] (the password is
  /// wrong or missing; [needsPassword] is raised) or
  /// [ApiException.isRateLimited] ([lockedOut] is raised), or a timeout or
  /// socket error when the frame cannot be reached. The provider then stays
  /// on the device, sending nothing more than that request again when the
  /// frame may answer later (see [_firstRequest]), so the caller can try
  /// another password or [disconnect].
  Future<SystemInfo> connectToDevice(Device device) async {
    final connection = ++_connection;
    // Another may have started, or this one been given up, during a wait
    void checkCurrent() {
      if (_disposed || connection != _connection) {
        throw const ConnectionReplacedException();
      }
    }

    _stopKeepAlive();
    _releaseClient();
    // A late reply from the previous frame must not be taken for this one's
    _apiClient = null;
    // Settings shown for the previous frame say nothing about this one, and
    // would offer it options its firmware may not have.
    if (_device != device) {
      _config = null;
      _picture = null;
      _batteryInfo = null;
      _battery = null;
    }
    if (_stored != null) _config = null;
    _stored = null;
    _device = device;
    _wakeTarget = null;
    _route = null;
    _keptShape = null;
    _systemInfo = null;
    _clockSet = false;
    await _reachHotspot(device);
    checkCurrent();
    // Its saved password would go to another frame the phone may be on
    if (_hotspotJoinFailed && device.hotspotSsid.isNotEmpty) {
      notifyListeners();
      throw HotspotJoinFailedException(device.hotspotSsid);
    }
    final way = await _wayTo(device);
    checkCurrent();
    final baseUrl = way.baseUrl;
    // Just found not to answer: no need to wait for that once more
    var nowhere = way.answers == false;
    _apiBaseUrl = baseUrl;
    final client = _wakingClient(baseUrl, device.password);
    _apiClient = client;
    _error = null;
    _keepAliveFailures = 0;
    _deviceOffline = false;
    _needsPassword = false;
    _clearLockout();
    notifyListeners();

    final answer = await _firstRequest(
      client,
      () {
        if (nowhere) {
          nowhere = false;
          throw NotConnectedException('No answer', Uri.parse(baseUrl));
        }
        return _readIdentity(client, device);
      },
      onAnswered: (reply) async {
        // A hotspot frame saved without its hotspot (set up from an iPhone)
        // learns it, so it is told apart from other hotspot frames from now on
        final learned = hotspotSsidFor(reply.info.deviceId);
        final current = _device;
        if (current != null &&
            current.isHotspot &&
            current.hotspotSsid.isEmpty &&
            learned.isNotEmpty) {
          _device = current.copyWith(hotspotSsid: learned);
        }
        await _acceptIdentity(reply);
      },
    );
    return answer.info;
  }

  // ChangeNotifier doesn't have mounted, so we track disposal
  bool _disposed = false;
  bool get mounted => !_disposed;

  /// Change the password sent to the connected frame, and persist it with the
  /// saved device so the next connection starts out authenticated. The frame
  /// never hands the password back, so this is the only way it is learned.
  /// The frame itself is left alone; see [changeFramePassword] for that.
  Future<void> setPassword(String password) async {
    final device = _device;
    final baseUrl = _apiBaseUrl;
    if (device == null || baseUrl == null) return;
    _adoptPassword(device, baseUrl, password);
    notifyListeners();
    // Try it straight away rather than leave it to the user to notice, and
    // give Settings the config it may still be waiting on. The keep-alive
    // and the background refresh, stopped by the 401 this answers, start
    // again once the frame has taken it.
    final client = _apiClient!;
    _firstRequest(
      client,
      () => _readConfig(client),
      onAnswered: _acceptConfig,
    ).ignore();
    await SavedDevices.addDevice(_device!);
  }

  /// Switch to a new client that sends [password], and clear whatever the old
  /// one had flagged. Callers notify and persist. The periodic requests stop
  /// until the frame has answered the new password, so that a wrong one is
  /// refused once, not once per request in flight: callers start them again
  /// through [_firstRequest], or [_startKeepAlive] when the password has
  /// already been answered.
  void _adoptPassword(Device device, String baseUrl, String password) {
    _device = device.copyWith(password: password);
    _apiClient?.dispose();
    _apiClient = _wakingClient(baseUrl, password);
    _stopKeepAlive();
    _needsPassword = false;
    _deviceOffline = false;
    _keepAliveFailures = 0;
  }

  static const _firstRequestTimeout = Duration(seconds: 5);
  static const _keepAliveInterval = Duration(seconds: 30);

  /// The firmware's shortest lockout, for a 429 that carries no Retry-After.
  static const _lockoutFallback = Duration(seconds: 30);

  /// Sends the first request of a password, before anything periodic goes
  /// out with it. [onAnswered] takes the reply while [client] is still the
  /// current one; the keep-alive and the background refresh then start. A
  /// 401 raises [needsPassword] and nothing more is sent. A 429 raises
  /// [lockedOut], and the request is sent once more when the lockout ends,
  /// since the refusal says nothing about the password: the frame refuses
  /// before looking at it. No answer, or any other error, says nothing
  /// about it either: the request is sent again at the keep-alive's pace,
  /// still one at a time, and the frame is called offline after two
  /// failures as the keep-alive would. Rethrows whatever [request] threw.
  Future<T> _firstRequest<T>(
    ApiClient client,
    Future<T> Function() request, {
    required Future<void> Function(T reply) onAnswered,
  }) async {
    final T reply;
    try {
      reply = await request().timeout(_firstRequestTimeout);
    } catch (e) {
      if (_isCurrent(client)) {
        if (e is ApiException && e.isUnauthorized) {
          if (!_needsPassword && !_changingPassword) {
            _markNeedsPassword();
            notifyListeners();
          }
        } else if (e is WrongHotspotFrameException) {
          // Not this frame: nothing to retry
        } else if (e is ApiException && e.isRateLimited) {
          _markLockedOut(e.retryAfter);
          _retryFirstRequest(
            client,
            request,
            onAnswered,
            after:
                (e.retryAfter ?? _lockoutFallback) + const Duration(seconds: 1),
          );
          notifyListeners();
        } else {
          _keepAliveFailures++;
          if (_keepAliveFailures >= 2 && !_deviceOffline) {
            _deviceOffline = true;
            notifyListeners();
          }
          _retryFirstRequest(
            client,
            request,
            onAnswered,
            after: _keepAliveInterval,
          );
        }
      }
      rethrow;
    }
    if (!_isCurrent(client)) return reply;
    await onAnswered(reply);
    if (!_isCurrent(client)) return reply;
    _noteAnswered();
    notifyListeners();
    return reply;
  }

  void _retryFirstRequest<T>(
    ApiClient client,
    Future<T> Function() request,
    Future<void> Function(T reply) onAnswered, {
    required Duration after,
  }) {
    _retryTimer?.cancel();
    _retryTimer = Timer(after, () async {
      if (_keepAliveFailures > 0) await client.reroute?.call();
      if (!_isCurrent(client)) return;
      _firstRequest(client, request, onAnswered: onAnswered).ignore();
    });
  }

  /// Whether [client] is still the one requests go through: not replaced by
  /// a reconnect or a new password, and this provider not disposed. Replies
  /// to any other say nothing about the current password.
  bool _isCurrent(ApiClient client) =>
      !_disposed && identical(client, _apiClient);

  /// Set, change or (with an empty [newPassword]) remove the password on the
  /// frame's own HTTP API, then switch this app over to it.
  ///
  /// The order keeps the app from ever holding a password the frame does not:
  /// the change is sent with the current password, the app switches only once
  /// the frame has accepted it, and the new password is then tried by reading
  /// the config back. If the frame refuses the change or cannot be reached,
  /// the app keeps the old password. Throws [FramePasswordException].
  Future<void> changeFramePassword(String newPassword) async {
    final device = _device;
    final client = _apiClient;
    if (device == null || client == null) {
      throw const FramePasswordException('Not connected to a frame.');
    }
    // The frame keeps the password as a C string: it would keep only what
    // comes before a NUL, and never match the whole one the app then sends.
    if (newPassword.contains('\u0000')) {
      throw const FramePasswordException(
        'The password cannot contain a NUL character.',
      );
    }
    if (utf8.encode(newPassword).length > maxFramePasswordBytes) {
      throw const FramePasswordException(
        'The password is too long: the frame accepts at most '
        '$maxFramePasswordBytes bytes.',
      );
    }

    // The server asks the frame before and after the change
    final passwordTimeout = client.throughServer
        ? const Duration(seconds: 35)
        : _passwordRequestTimeout;
    _changingPassword = true;
    try {
      try {
        await client.updateConfig({
          'http_password': newPassword,
        }, timeout: passwordTimeout);
      } on FrameAsleepException catch (e) {
        throw FramePasswordException('$e The password was not changed.');
      } on ApiException catch (e) {
        // The saved password is wrong: raise the banner, as any other request
        // would, so it leads straight to entering the right one.
        if (e.isUnauthorized &&
            identical(client, _apiClient) &&
            !_needsPassword) {
          _markNeedsPassword();
          notifyListeners();
        }
        throw FramePasswordException(_describeRefusal(e));
      } catch (_) {
        // No answer. The frame may still have applied it before the reply
        // was lost; ask it with the new password before giving up on it.
        // At the client's address: a wake may have changed it.
        final applied = client.throughServer
            ? await _changedThroughServer(client, newPassword)
            : await _frameUses(client.baseUrl, newPassword);
        if (!applied) {
          throw const FramePasswordException(
            'Could not reach the frame. The app still uses the old password. '
            'If the frame applied the change anyway and starts asking for a '
            "password, enter the new one with \"I already know the frame's "
            'password".',
          );
        }
      }

      // The frame now wants the new password. Switch before anything else
      // can fail, so the app never goes on sending the one it dropped.
      final current = _device;
      final currentBaseUrl = _apiBaseUrl;
      final stillConnected =
          current != null && current == device && currentBaseUrl != null;
      ApiClient? adopted;
      if (stillConnected) {
        _adoptPassword(current, currentBaseUrl, newPassword);
        adopted = _apiClient;
        notifyListeners();
      }
      // Saved even if the user has since moved to another frame, so that
      // frame's entry stays usable.
      try {
        await SavedDevices.addDevice(
          stillConnected ? _device! : device.copyWith(password: newPassword),
        );
      } catch (_) {
        // The frame has the new password and the app holds it, so the
        // periodic requests may go on. The read-back below is skipped, so
        // try the password the way it would have, one request first.
        if (adopted != null && identical(adopted, _apiClient)) {
          _firstRequest(
            adopted,
            () => _readConfig(adopted!),
            onAnswered: _acceptConfig,
          ).ignore();
        }
        throw const FramePasswordException(
          'The frame took the new password, but this app could not save it. '
          "If the frame asks for it later, enter it with \"I already know "
          "the frame's password\".",
          applied: true,
        );
      }
      if (!stillConnected) return;
    } finally {
      _changingPassword = false;
    }

    // Try the new password straight away rather than leave it to the next
    // keep-alive, and pick up the frame's view of protection on or off.
    final confirmClient = _apiClient!;
    final _ConfigRead reply;
    try {
      reply = await _readConfig(confirmClient).timeout(_passwordRequestTimeout);
    } catch (e) {
      // Refused with the new password: if the old one still works, the frame
      // did not keep the change after all, so go back to it.
      if (e is ApiException &&
          e.isUnauthorized &&
          identical(confirmClient, _apiClient) &&
          await _frameUses(_apiBaseUrl!, device.password)) {
        if (identical(confirmClient, _apiClient)) {
          _adoptPassword(_device!, _apiBaseUrl!, device.password);
          // Just answered with the old password, so no need to try it first.
          _startKeepAlive();
          notifyListeners();
          try {
            await SavedDevices.addDevice(_device!);
          } catch (_) {}
        }
        throw const FramePasswordException(
          'The frame did not keep the new password. The app still uses the '
          'old one.',
        );
      }
      if (e is ApiException &&
          e.isUnauthorized &&
          identical(confirmClient, _apiClient) &&
          !_needsPassword) {
        _markNeedsPassword();
        notifyListeners();
      } else if (identical(confirmClient, _apiClient)) {
        // No answer, or refused for another reason. The frame did take the
        // password -- the PATCH, or _frameUses, said so -- so the keep-alive
        // may run with it, and will find out whether the frame is reachable.
        _startKeepAlive();
      }
      throw const FramePasswordException(
        'The frame accepted the new password, but reading its settings back '
        'with it failed.',
        applied: true,
      );
    }
    if (!identical(confirmClient, _apiClient)) return;
    final config = reply.config;
    unawaited(_acceptConfig(reply));
    // The new password is answered: the periodic requests may run with it.
    _noteAnswered();
    notifyListeners();

    if (newPassword.isNotEmpty && config.httpAuthEnabled != true) {
      // The frame took the request but is still open: firmware without the
      // setting ignores the key, and says nothing about it. An open frame
      // takes any password, so going back to the old one is safe, and saying
      // protection is on would not be.
      _adoptPassword(_device!, _apiBaseUrl!, device.password);
      _startKeepAlive();
      notifyListeners();
      try {
        await SavedDevices.addDevice(_device!);
      } catch (_) {}
      throw FramePasswordException(
        config.httpAuthEnabled == null
            ? "This frame's firmware does not support password protection. "
                  'Update the firmware first.'
            : 'The frame answered, but password protection is still off. '
                  'Nothing was changed.',
      );
    }
    // Turning it off cannot land here the other way round: with protection
    // still on, the read-back without a password would have been refused.
  }

  static const _passwordRequestTimeout = Duration(seconds: 10);

  /// Whether the frame at [baseUrl] is now guarded by exactly [password]:
  /// it answers with that password and reports protection on or off to
  /// match. A frame that is open answers any password, so answering alone
  /// proves nothing.
  Future<bool> _frameUses(String baseUrl, String password) async {
    final probe = _clientAt(baseUrl, password);
    try {
      final config = await probe.getConfig().timeout(_passwordRequestTimeout);
      return config.httpAuthEnabled == password.isNotEmpty;
    } catch (_) {
      return false;
    } finally {
      probe.dispose();
    }
  }

  /// The server uses the password it has, so reading through it tells nothing
  /// about [password]. Changing to it again does no harm if it is in use.
  Future<bool> _changedThroughServer(ApiClient client, String password) async {
    try {
      await client.updateConfig({
        'http_password': password,
      }, timeout: const Duration(seconds: 35));
      return true;
    } catch (_) {
      return false;
    }
  }

  static String _describeRefusal(ApiException e) {
    if (e.isRateLimited) {
      return 'The frame is refusing requests after too many wrong '
          'passwords. Wait ${describeWait(e.retryAfter)} and try again. The '
          'password was not changed.';
    }
    if (e.isUnauthorized) {
      return 'The frame rejected the password this app has saved, so the '
          'password was not changed. Enter the current password first '
          "(\"I already know the frame's password\").";
    }
    if (e.statusCode == 400) {
      return 'The frame refused the new password: ${e.message}. '
          'The password was not changed.';
    }
    return 'The frame could not change the password (HTTP ${e.statusCode}). '
        'The app still uses the old one.';
  }

  // A hotspot frame is reached over its own WiFi, which the phone isn't on
  // by itself: a network without internet never wins over the owner's.
  // Failing to join leaves the first request to say the frame is out of
  // reach (asleep).
  Future<void> _joinHotspot(Device device, bool Function() isCurrent) async {
    final canJoin = _hotspotWifi.canJoin;
    final ssid = canJoin && device.canJoinHotspot ? device.hotspotSsid : null;
    if (_joinedHotspot != ssid) {
      await _leaveHotspot();
      if (!isCurrent()) return;
      if (ssid != null &&
          await _hotspotWifi.join(ssid, device.hotspotPassword)) {
        if (!isCurrent()) {
          // Given up, or another frame opened, while the phone was joining
          if (_disposed || _device?.hotspotSsid != ssid) {
            await _hotspotWifi.leave(ssid);
          }
          return;
        }
        _joinedHotspot = ssid;
      }
    }
    // Without its password, the phone may still be on it (joined by hand)
    final onIt =
        _joinedHotspot != null ||
        (canJoin &&
            device.isHotspot &&
            device.hotspotSsid.isNotEmpty &&
            ssid == null &&
            await _hotspotWifi.isOn(device.hotspotSsid));
    if (!isCurrent()) return;
    _hotspotJoinFailed = canJoin && device.isHotspot && !onIt;
  }

  Future<void> _reachHotspot(Device device) async {
    final connection = _connection;
    bool isCurrent() => !_disposed && connection == _connection;
    await _joinHotspot(device, isCurrent);
    if (!isCurrent()) return;
    // Its saved password would go to another frame the phone may be on
    if (_hotspotJoinFailed && device.hotspotSsid.isNotEmpty) return;
    await _setWifiBinding(device.isHotspot);
    // Just joined: its address (so the binding) may come a moment later
    if (_joinedHotspot != null) await _wifiBinding.waitUntilBound();
  }

  Future<String> _resolve(Device device, {String? fallback}) async {
    // Resolve .local hostname to IP for API requests. IPv4 only: the
    // firmware also publishes an IPv6 link-local AAAA record, and a bare
    // fe80:: address is unusable here (needs a scope ID, and would have to
    // be bracketed in the URL).
    var apiHost = device.host;
    if (device.host.endsWith('.local')) {
      try {
        final addresses = await InternetAddress.lookup(
          device.host,
          type: InternetAddressType.IPv4,
        );
        if (addresses.isNotEmpty) {
          apiHost = addresses.first.address;
        }
      } catch (_) {
        if (fallback != null) return fallback;
        // Fall back to .local hostname
      }
    }
    return 'http://$apiHost:${device.port}';
  }

  Future<void> _leaveHotspot() async {
    final joined = _joinedHotspot;
    if (joined == null) return;
    _joinedHotspot = null;
    await _hotspotWifi.leave(joined);
  }

  // Over WiFi while connected to a hotspot frame
  Future<void> _setWifiBinding(bool wifiOnly) =>
      wifiOnly ? _wifiBinding.hold(this) : _wifiBinding.release(this);

  /// All hotspots share an address: what is still sent to one could reach the
  /// next.
  void _releaseClient() =>
      _apiClient?.dispose(now: _device?.isHotspot ?? false);

  void disconnect() {
    _connection++;
    _setWifiBinding(false);
    _leaveHotspot();
    _stopKeepAlive();
    _keepAliveFailures = 0;
    _deviceOffline = false;
    _needsPassword = false;
    _clearLockout();
    _releaseClient();
    _apiClient = null;
    _apiBaseUrl = null;
    _device = null;
    _wakeTarget = null;
    _route = null;
    _stored = null;
    _systemInfo = null;
    _batteryInfo = null;
    _battery = null;

    _config = null;
    _albums = [];
    _picture = null;
    _error = null;
    _processingSettings = null;
    _paletteSettings = null;
    notifyListeners();
  }

  /// Starts the periodic keep-alive and settings refresh, and refreshes the
  /// settings now. Only once the frame has answered a request with the
  /// current password (see [_firstRequest]); nothing to do while they run.
  void _startKeepAlive() {
    if (_keepAliveTimer != null) return;
    _retryTimer?.cancel();
    _retryTimer = null;
    _keepAliveTimer = Timer.periodic(_keepAliveInterval, (_) {
      _sendKeepAlive();
    });
    if (_apiClient case final client?) unawaited(_checkUpdate(client));
    // Refresh settings in background every 5 minutes
    _refreshSettingsInBackground();
    _backgroundRefreshTimer = Timer.periodic(const Duration(minutes: 5), (_) {
      _refreshSettingsInBackground();
    });
  }

  void _stopKeepAlive() {
    _keepAliveTimer?.cancel();
    _keepAliveTimer = null;
    _backgroundRefreshTimer?.cancel();
    _backgroundRefreshTimer = null;
    _retryTimer?.cancel();
    _retryTimer = null;
    _forgetUpdate();
  }

  FirmwareUpdate? _update;
  Timer? _updatePoll;
  Timer? _updateLost;
  int _updateMisses = 0;

  static const _updatePollInterval = Duration(seconds: 2);

  /// A restart and joining the WiFi again take less
  static const _restartLimit = Duration(minutes: 2);

  /// The new firmware the open frame is installing, if it is
  FirmwareUpdate? get firmwareUpdate => _update;

  /// Takes what [client]'s frame answered about updates, and follows one until
  /// the frame is back with the new firmware.
  void noteFirmwareStatus(ApiClient client, Map<String, dynamic> status) {
    // Late, when the periodic requests were stopped meanwhile
    if (!_isCurrent(client) || _keepAliveTimer == null) return;
    final id = status['device_id'], known = _systemInfo?.deviceId ?? '';
    // After the restart its address may be another frame's
    if (id is String && known.isNotEmpty && id != known) {
      return _noteUpdateMissed(client);
    }
    _keepAliveFailures = 0;
    _updateMisses = 0;
    _updateLost?.cancel();
    _updateLost = null;
    final update = FirmwareUpdate.of(status);
    if (update != null) _pollUpdate(client);
    if (update == _update) return;
    _update = update;
    if (update == null) {
      _forgetUpdate();
      // Another version may have other settings
      unawaited(refreshAll());
    }
    notifyListeners();
  }

  Future<void> _checkUpdate(ApiClient client) async {
    if (!_isCurrent(client)) return;
    if (_wifiBinding.awayForInternet) return _pollUpdate(client);
    try {
      final status = await client.getOtaStatus().timeout(
        const Duration(seconds: 5),
      );
      noteFirmwareStatus(client, status);
    } catch (e) {
      // The server's 502 stands for a frame that didn't answer it. Any other
      // refusal, the server's included, is for the keep-alive to judge.
      if (e is ServerSignedOutException ||
          (e is ApiException && e.statusCode < 500)) {
        if (_isCurrent(client)) _giveUpUpdate();
      } else {
        _noteUpdateMissed(client);
      }
    }
  }

  void _pollUpdate(ApiClient client) {
    _updatePoll?.cancel();
    _updatePoll = Timer(_updatePollInterval, () => _checkUpdate(client));
  }

  /// No answer during an update: most likely the restart at its end.
  void _noteUpdateMissed(ApiClient client) {
    final update = _update;
    if (!_isCurrent(client) || update == null) return;
    _updateLost ??= Timer(_restartLimit, _giveUpUpdate);
    _pollUpdate(client);
    if (++_updateMisses < 2 || update.restarting) return;
    _update = FirmwareUpdate(percent: update.percent, restarting: true);
    notifyListeners();
  }

  /// Leaves it to the keep-alive to say whether the frame is there.
  void _giveUpUpdate() {
    if (_update == null) return;
    _forgetUpdate();
    notifyListeners();
    unawaited(_sendKeepAlive());
  }

  void _forgetUpdate() {
    _update = null;
    _updateMisses = 0;
    _updatePoll?.cancel();
    _updatePoll = null;
    _updateLost?.cancel();
    _updateLost = null;
  }

  Future<void> _sendKeepAlive() async {
    final client = _apiClient;
    if (client == null || _wifiBinding.awayForInternet) return;
    // It stays awake for the update, and may not answer while it restarts
    if (_update != null) return;
    try {
      // The phone may have moved to another frame's hotspot, at the same
      // address: requests meant for this frame would reach that one
      final device = _device;
      if (device != null && device.isHotspot && device.hotspotSsid.isNotEmpty) {
        final info = await client.getSystemInfo().timeout(
          const Duration(seconds: 5),
        );
        final reached = hotspotSsidFor(info.deviceId);
        if (!_isCurrent(client)) return;
        if (reached.isNotEmpty && reached != device.hotspotSsid) {
          _deviceOffline = true;
          _stopKeepAlive();
          notifyListeners();
          return;
        }
      }
      await _preferDirect(client);
      if (!_isCurrent(client)) return;
      try {
        await client.keepAlive().timeout(const Duration(seconds: 5));
      } on ApiException {
        rethrow;
      } catch (_) {
        if (!(await client.reroute?.call() ?? false)) rethrow;
        await client.keepAlive().timeout(const Duration(seconds: 5));
      }
      // Answered by a client setPassword or a reconnect has since replaced:
      // says nothing about the current one.
      if (!_isCurrent(client)) return;
      // A success also means the password (if any) is accepted again.
      if (_noteAnswered()) notifyListeners();
      await _checkUpdate(client);
    } catch (e) {
      if (!_isCurrent(client)) return;
      // A 401 is definitive -- the frame is up, it just wants a password we do
      // not have. Report it at once instead of burning the retry budget and
      // then calling a reachable frame offline.
      if (e is ApiException && e.isUnauthorized) {
        _keepAliveFailures = 0;
        if (!_needsPassword && !_changingPassword) {
          _markNeedsPassword();
          notifyListeners();
        }
        return;
      }
      // A 429 is the frame's lockout: it answered, so it is not offline, and
      // it refused before looking at the password, so this says nothing
      // about that either. The keep-alive goes on -- a refusal during the
      // lockout does not extend it -- and the first answer after it says
      // whether the password still works.
      if (e is ApiException && e.isRateLimited) {
        _markLockedOut(e.retryAfter);
        notifyListeners();
        return;
      }
      if (_update != null) return;
      _keepAliveFailures++;
      // The server believes a frame that lost its power for longer than one
      // takes to draw
      if (_keepAliveFailures < 2 ||
          _deviceOffline ||
          _keepAliveFailures < 3 && await _reportsUp()) {
        return;
      }
      // It may have answered since
      if (!_isCurrent(client) || _keepAliveFailures < 2) return;
      _deviceOffline = true;
      notifyListeners();
    }
  }

  Future<bool> _reportsUp() async {
    final device = _device;
    if (device == null || device.isHotspot) return false;
    try {
      return await reportsUp
              ?.call(device)
              .timeout(const Duration(seconds: 5)) ??
          false;
    } catch (_) {
      return false; // Signed out, or out of reach itself
    }
  }

  /// The frame answered 401. It is reachable, but nothing works until the
  /// password is fixed, so it is reported through [deviceOffline] as well --
  /// that is what sends the gallery back to the device list, where the
  /// password is asked for -- with [needsPassword] saying why.
  ///
  /// The periodic requests stop: each would be another wrong password to a
  /// frame that locks this phone out after five, for longer each time. They
  /// start again once a new password is answered (see [_firstRequest]).
  void _markNeedsPassword() {
    _needsPassword = true;
    _deviceOffline = true;
    // The frame looked at the password, so any lockout is over.
    _clearLockout();
    _stopKeepAlive();
  }

  /// The frame answered 429; see [lockedOut].
  void _markLockedOut(Duration? wait) {
    _lockedOut = true;
    _lockoutWait = wait;
    // It answered, so it is reachable: an offline verdict from earlier
    // failures is stale. Not when offline stands in for needsPassword, which
    // a 429 says nothing about.
    _keepAliveFailures = 0;
    if (!_needsPassword) _deviceOffline = false;
  }

  void _clearLockout() {
    _lockedOut = false;
    _lockoutWait = null;
  }

  /// A request with the current password was answered: the frame is
  /// reachable and takes the password, so whatever its last refusal said is
  /// over, and the periodic requests may run. Returns whether a flag
  /// changed; the caller notifies.
  bool _noteAnswered() {
    if (_disposed) return false;
    _keepAliveFailures = 0;
    _startKeepAlive();
    if (!_deviceOffline && !_needsPassword && !_lockedOut) return false;
    _deviceOffline = false;
    _needsPassword = false;
    _clearLockout();
    return true;
  }

  Future<void> _refreshSettingsInBackground() async {
    final client = _apiClient;
    if (client == null || _wifiBinding.awayForInternet) return;
    try {
      final results = await Future.wait<dynamic>([
        client.getProcessingSettings().timeout(const Duration(seconds: 5)),
        client.getPaletteSettings().timeout(const Duration(seconds: 5)),
        // An unrelated rendering endpoint can fail or finish much later.
        _refreshConfig(background: true),
      ]);
      // A client since replaced (new password, other frame) may have read
      // settings that no longer hold.
      if (!_isCurrent(client)) return;
      _processingSettings = results[0] as Map<String, dynamic>;
      _paletteSettings = results[1] as Map<String, dynamic>;
      _noteAnswered();
      notifyListeners();
    } catch (e) {
      // A 401 or 429 is reported like the keep-alive's; anything else is
      // ignored and the cached values remain.
      // A refusal of a client since replaced by setPassword says nothing
      // about the new password.
      if (!_isCurrent(client) || e is! ApiException) return;
      if (e.isUnauthorized) {
        if (!_needsPassword && !_changingPassword) {
          _markNeedsPassword();
          notifyListeners();
        }
      } else if (e.isRateLimited) {
        _markLockedOut(e.retryAfter);
        notifyListeners();
      }
    }
  }

  Future<void> refreshAll() async {
    final client = _apiClient;
    if (client == null) return;
    _loading = true;
    _error = null;
    notifyListeners();

    try {
      final reply = await _readIdentity(client, _device!);
      if (!_isCurrent(client)) return;
      await _acceptIdentity(reply);
      if (!_isCurrent(client)) return;
      _noteAnswered();
      // Update device name from system info
      if (_systemInfo != null && _device != null) {
        // copyWith, so the stored password survives the rename.
        _device = _device!.copyWith(
          name: _systemInfo!.deviceName.isNotEmpty
              ? _systemInfo!.deviceName
              : _device!.host,
        );
      }
      await Future.wait([
        _refreshBattery(),
        _refreshConfig(),
        _refreshAlbums(),
        _refreshPicture(),
      ]);
    } catch (e) {
      // Same as the keep-alive path: raise it now, so the gallery goes back
      // to the device list to ask, rather than sitting on a failing screen
      // until the next keep-alive notices. Not if the client has been
      // replaced meanwhile (new password, other frame): the 401 is stale.
      if (e is ApiException && identical(client, _apiClient)) {
        if (e.isUnauthorized && !_changingPassword) {
          _markNeedsPassword();
        } else if (e.isRateLimited) {
          _markLockedOut(e.retryAfter);
        }
      }
      _error = e.toString();
    } finally {
      _loading = false;
      notifyListeners();
    }
  }

  /// Reads the config, the picture processing and the palette again
  Future<void> refreshSettings() => _refreshSettingsInBackground();

  /// Reads what the frame says of itself again, after a change to it
  Future<void> refreshSystemInfo() async {
    final client = _apiClient, device = _device;
    if (client == null || device == null) return;
    final reply = await _readIdentity(client, device);
    if (!_isCurrent(client)) return;
    await _acceptIdentity(reply);
    notifyListeners();
  }

  Future<void> refreshBattery() async {
    if (_apiClient == null) return;
    try {
      await _refreshBattery();
      notifyListeners();
    } catch (e) {
      _error = e.toString();
      notifyListeners();
    }
  }

  Future<void> refreshConfig({bool wake = false}) async {
    final client = _apiClient;
    if (client == null) return;
    try {
      await _refreshConfig(wake: wake);
      if (_isCurrent(client)) notifyListeners();
    } catch (e) {
      if (!_isCurrent(client)) return;
      _error = e.toString();
      notifyListeners();
    }
  }

  Future<void> refreshAlbums() async {
    if (_apiClient == null) return;
    try {
      await _refreshAlbums();
      notifyListeners();
    } catch (e) {
      _error = e.toString();
      notifyListeners();
    }
  }

  Future<void> setAlbumEnabled(String name, bool enabled) async {
    final client = _apiClient;
    if (client == null) return;
    final index = _albums.indexWhere((a) => a.name == name);
    if (index < 0) return;
    final previous = _albums[index];
    _albums[index] = Album(name: previous.name, enabled: enabled);
    notifyListeners();
    try {
      await client.setAlbumEnabled(name, enabled);
      if (_isCurrent(client)) _saveCachedAlbums();
    } catch (e) {
      // The list may be another frame's by now
      if (!_isCurrent(client)) rethrow;
      _albums[index] = previous;
      _error = e.toString();
      notifyListeners();
      rethrow;
    }
  }

  StoredSettings? _stored;

  /// The server's copy of the settings, which [config] shows while the frame
  /// itself doesn't answer
  StoredSettings? get stored => _stored;

  /// Shows [device], which doesn't answer, with the settings in [stored], and
  /// the [picture] last seen on it.
  void openStored(
    Device device,
    StoredSettings stored, {
    Uint8List? picture,
    FrameBattery? battery,
  }) {
    disconnect();
    _device = device;
    _stored = stored;
    _config = DeviceConfig.fromJson(stored.config);
    _picture = picture;
    _battery = battery?.asleep;
    notifyListeners();
    unawaited(_keepPanel());
  }

  /// Shows what the server has put on the frame of [stored], if still open.
  void showStoredPicture(StoredSettings stored, Uint8List picture) {
    if (_disposed || !identical(stored, _stored)) return;
    _picture = picture;
    notifyListeners();
  }

  Future<Object?> _updateStored(
    StoredSettings stored,
    Map<String, dynamic> updates, {
    Map<String, dynamic>? processing,
    Map<String, dynamic>? palette,
  }) async {
    void show() {
      if (_disposed || !identical(stored, _stored)) return;
      _config = DeviceConfig.fromJson(stored.config);
      notifyListeners();
    }

    final saved = stored.save(
      updates,
      processing: processing,
      palette: palette,
    );
    show();
    try {
      await saved;
      if (identical(stored, _stored)) await _keepPanel();
      return null;
    } catch (e) {
      return e;
    } finally {
      show();
    }
  }

  /// Returns why it failed, or null.
  Future<Object?> updateConfig(Map<String, dynamic> updates) async {
    if (_stored case final stored?) return _updateStored(stored, updates);
    final client = _apiClient;
    if (client == null) return null;
    try {
      final device = _device!;
      var frameId = _systemInfo?.deviceId;
      final wakeChanged = updates.keys.any((k) => k.startsWith('bt_wake_'));
      if (wakeChanged) {
        frameId = (await _verifyWakeIdentity(
          client,
          device,
          wake: true,
        )).info.deviceId;
        if (!_isCurrent(client)) return null;
      }
      KeptOnServerException? kept;
      try {
        await _send(client, SettingsChange(config: updates));
      } on KeptOnServerException catch (e) {
        kept = e;
      }
      if (!_isCurrent(client)) return kept;
      // The frame has what only it can change, such as another wake module
      if (kept != null && !updates.keys.any(isFramesOwn)) return kept;
      _lastAppliedRevision = ++_configRevision;
      _lastIdentityRevision = ++_identityRevision;
      // A successful change may be followed by a failed readback at sleep.
      // Never keep offering the previous module after disable or replacement.
      await _forgetReplacedWake(device, frameId ?? '', updates);
      if (!_isCurrent(client)) return null;
      if (kept != null) return kept;
      if (wakeChanged) {
        // Saved already: a frame that doesn't answer now is read again later
        try {
          final reply = await _verifyWakeIdentity(client, device);
          if (!_isCurrent(client)) return null;
          await _acceptIdentity(reply);
        } catch (e) {
          debugPrint('Reading the new wake settings failed: $e');
        }
        if (!_isCurrent(client)) return null;
      }
      await _refreshConfig();
      if (_isCurrent(client)) notifyListeners();
      return null;
    } catch (e) {
      if (!_isCurrent(client)) return e;
      // Refused is not all undone: the frame keeps the rest of the change
      if (e is ApiException && e.statusCode == 400) {
        try {
          await _refreshConfig();
        } catch (_) {
          // The refusal is what to report
        }
        if (!_isCurrent(client)) return e;
      }
      _error = e.toString();
      notifyListeners();
      return e;
    }
  }

  /// Frames whose new picture is saved, after they were left while they drew
  Stream<Device> get redrawn => _redrawn.stream;
  final _redrawn = StreamController<Device>.broadcast();

  /// Has the frame redraw its panel by [change], and reads the picture then.
  /// Goes on when the frame is left meanwhile.
  Future<void> redraw(Future<void> Function(ApiClient client) change) async {
    final client = _apiClient, device = _device;
    if (client == null || device == null) return;
    await client.finish(() async {
      await change(client);
      try {
        final picture = await client.getCurrentImage();
        if (picture.isEmpty) return;
        await FramePictures.save(device, picture, at: DateTime.now());
        if (_disposed) return;
        // It may also have been opened again
        if (_device == device) {
          _picture = picture;
        } else {
          _redrawn.add(device);
        }
      } catch (_) {
        // Nothing to show: the last one stays
      }
    });
    if (!_disposed) notifyListeners();
  }

  /// Has the frame show its next picture.
  Future<void> rotateImage() => redraw((client) => client.rotate());

  Future<void> _refreshBattery() async {
    final client = _apiClient!, device = _device;
    final BatteryInfo info;
    try {
      info = await client.getBattery();
    } catch (_) {
      return; // Battery endpoint may not be available on all devices
    }
    if (!_isCurrent(client)) return;
    _batteryInfo = info;
    _battery = info.toldAt(DateTime.now());
    // For the list of frames
    if (device != null) await SavedDevices.rememberBattery(device, _battery);
  }

  Future<void> _refreshConfig({
    bool background = false,
    bool wake = false,
  }) async {
    final client = _apiClient!;
    final response = _readConfig(client, wake: wake);
    final reply = await (background
        ? response.timeout(const Duration(seconds: 5))
        : response);
    if (!_isCurrent(client)) return;
    // A change still to be saved is shown already
    if (_changesOf(client).count > 0) return;
    await _acceptConfig(reply);
    if (!_isCurrent(client) || reply.revision != _lastAppliedRevision) return;
    if (background) {
      notifyListeners();
      return;
    }
    // A hotspot frame has no time server: it takes the phone's clock, once a
    // connection (esp32-photoframe #90)
    if (_config!.isHotspot && !_clockSet) {
      _clockSet = true; // one attempt at a time
      try {
        await client.setTime(_now());
      } catch (e) {
        _clockSet = false; // tried again on the next refresh
        debugPrint('Setting the frame\'s clock failed: $e');
      }
    }
  }

  /// Switch the frame to its own hotspot or onto a network (see
  /// [ApiClient.setWifiMode]); throws the frame's refusal, e.g. a network it
  /// could not join.
  Future<WifiModeResult?> switchWifiMode(
    String mode, {
    String? ssid,
    String? password,
  }) async {
    final client = _apiClient;
    if (client == null) return null;
    final device = _device!;
    final frameId = _systemInfo?.deviceId ?? '';
    if (_config?.bluetoothWake != null ||
        await SavedDevices.hasWakeAssociation(device, frameId)) {
      final verified = (await _verifyWakeIdentity(
        client,
        device,
        wake: true,
        timeout: ApiClient.wifiModeTimeout,
      )).info.deviceId;
      if (verified.isEmpty || verified != frameId) {
        throw StateError('Reconnect to the frame before switching WiFi mode.');
      }
    }
    if (!_isCurrent(client)) throw StateError('Frame disconnected.');
    return client.setWifiMode(mode, ssid: ssid, password: password);
  }

  Future<void> _refreshAlbums() async {
    // Load cached albums first for instant display
    if (_albums.isEmpty) {
      await _loadCachedAlbums();
    }
    _albums = await _apiClient!.getAlbums();
    _saveCachedAlbums();
  }

  // By identity: hotspot frames all share one address
  String get _cachePrefix => 'device_${_device?.onlineKey ?? "unknown"}';

  /// The image cache key for [url] on this frame: hotspot frames share an
  /// address, so the same path on two of them is two images. Null keeps the
  /// URL as the key.
  String? imageCacheKey(String url) {
    final device = _device;
    if (device == null || !device.isHotspot || device.hotspotSsid.isEmpty) {
      return null;
    }
    return '${device.onlineKey}|$url';
  }

  Future<void> _loadCachedAlbums() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final json = prefs.getStringList('${_cachePrefix}_albums');
      if (json != null && json.isNotEmpty) {
        _albums = json
            .map((s) => Album.fromJson(jsonDecode(s) as Map<String, dynamic>))
            .toList();
        notifyListeners();
      }
    } catch (_) {}
  }

  Future<void> _saveCachedAlbums() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final json = _albums
          .map((a) => jsonEncode({'name': a.name, 'enabled': a.enabled}))
          .toList();
      await prefs.setStringList('${_cachePrefix}_albums', json);
    } catch (_) {}
  }

  /// Whether the frame got its pictures from the server when last opened.
  Future<bool> loadRotatesFromServer() async {
    final key = '${_cachePrefix}_on_server';
    try {
      return (await SharedPreferences.getInstance()).getBool(key) ?? false;
    } catch (_) {
      return false;
    }
  }

  Future<void> saveRotatesFromServer(bool does) async {
    final key = '${_cachePrefix}_on_server';
    try {
      await (await SharedPreferences.getInstance()).setBool(key, does);
    } catch (_) {}
  }

  /// Load cached images for an album (per-device).
  Future<List<PhotoInfo>> loadCachedImages(String album) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final json = prefs.getStringList('${_cachePrefix}_images_$album');
      if (json != null) {
        return json
            .map(
              (s) => PhotoInfo.fromJson(jsonDecode(s) as Map<String, dynamic>),
            )
            .toList();
      }
    } catch (_) {}
    return [];
  }

  /// Save images list to cache for an album (per-device).
  Future<void> saveCachedImages(String album, List<PhotoInfo> images) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final json = images
          .map(
            (i) => jsonEncode({
              'filename': i.filename,
              'album': i.album,
              'thumbnail': i.thumbnail,
            }),
          )
          .toList();
      await prefs.setStringList('${_cachePrefix}_images_$album', json);
    } catch (_) {}
  }

  /// [drawn]: the frame has just finished with it, and can't mean the last.
  Future<void> _refreshPicture({bool drawn = false}) async {
    final client = _apiClient, device = _device;
    if (client == null || device == null) return;
    try {
      final saved = await FramePictures.load(device);
      if (!_isCurrent(client)) return;
      _picture ??= saved?.picture;
      final picture = await client.getCurrentImage();
      if (!_isCurrent(client) || picture.isEmpty) return;
      final now = DateTime.now();
      final at = drawn ? now : now.subtract(FramePictures.drawing);
      if (!drawn && saved != null && saved.at.isAfter(at)) {
        _picture = saved.picture;
        return;
      }
      _picture = picture;
      await FramePictures.save(device, picture, at: at);
    } catch (_) {
      // Asleep, or nothing to show: the last one stays
    }
  }

  /// Reads the picture again, after something changed what the frame shows.
  Future<void> refreshPicture() async {
    await _refreshPicture(drawn: true);
    if (!_disposed) notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    _redrawn.close();
    _stopKeepAlive();
    _apiClient?.dispose(now: true);
    _leaveHotspot();
    // A shared binding: one left held keeps the app bound for good
    _wifiBinding.release(this);
    super.dispose();
  }
}
