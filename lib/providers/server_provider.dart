import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';

import '../models/device.dart';
import '../models/server.dart';
import '../services/api_client.dart';
import '../services/saved_devices.dart';
import '../services/server_client.dart';
import '../services/stored_settings.dart';

/// The PhotoFrame server the app is signed in to, if any. The app does
/// everything it can without one.
class ServerProvider extends ChangeNotifier {
  ServerProvider({http.Client? client, DateTime Function() now = DateTime.now})
    : _http = client ?? http.Client(),
      _now = now {
    ready = _load().whenComplete(() => _loaded = true);
  }

  static const _addressKey = 'server_address';
  static const _usernameKey = 'server_username';
  static const _askedKey = 'server_asked';
  static const _tokenKey = 'server_token';
  static const _secure = FlutterSecureStorage();

  /// Where the Home Assistant add-on answers
  static const usualAddress = 'homeassistant.local:9607';

  final http.Client _http;
  final DateTime Function() _now;

  /// Done once the saved login is read.
  late final Future<void> ready;
  bool _loaded = false;

  ServerClient? _client;
  String _username = '';
  bool _signedOut = false;
  ServerUnreachableException? _unreachable;
  bool _disposed = false;

  /// Counts connects and disconnects: a late sign-in must not undo a newer one
  int _attempt = 0;
  Future<void> _saving = Future.value();

  Uri? get address => _client?.address;

  /// For building image requests; null unless signed in.
  ServerClient? get client => isConnected ? _client : null;
  String get username => _username;
  bool get isConnected => _client != null && !_signedOut;

  /// The login ended: the address is kept, for signing in again.
  bool get needsSignIn => _client != null && _signedOut;

  /// Why the last request got no answer, null if it got one.
  ServerUnreachableException? get unreachable =>
      isConnected ? _unreachable : null;

  @override
  void dispose() {
    _disposed = true;
    _http.close();
    super.dispose();
  }

  void _changed() {
    if (!_disposed) notifyListeners();
  }

  ServerClient _clientFor(Uri address, [String token = '']) {
    late final ServerClient client;
    return client = ServerClient(
      address: address,
      token: token,
      client: _http,
      now: _now,
      onToken: (_) async {
        if (identical(client, _client)) await _save();
      },
      onReach: (failure) {
        if (!identical(client, _client)) return;
        final changed = (failure == null) != (_unreachable == null);
        _unreachable = failure;
        if (changed) _changed();
      },
    );
  }

  Future<void> _load() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final address = Uri.tryParse(prefs.getString(_addressKey) ?? '');
      if (address == null || address.host.isEmpty) return;
      final token = await _secure.read(key: _tokenKey) ?? '';
      // Connected while this was read
      if (_client != null || _attempt > 0) return;
      _username = prefs.getString(_usernameKey) ?? '';
      _client = _clientFor(address, token);
      _signedOut = token.isEmpty;
      _changed();
    } catch (e) {
      debugPrint('Could not read the saved server: $e');
    }
  }

  /// The address of the Home Assistant add-on, if it answers there.
  Future<String?> find() async {
    try {
      final found = await _clientFor(
        parseServerAddress(usualAddress)!,
      ).status(timeout: const Duration(seconds: 4));
      return found.found ? usualAddress : null;
    } on ServerException {
      return null;
    }
  }

  /// Signs in to the server at [typed], or with [create] makes its first
  /// account. Throws a [ServerException] that says what to do about it, and a
  /// [NoAccountException] if there is none yet.
  Future<void> connect(
    String typed,
    String username,
    String password, {
    bool create = false,
  }) async {
    final address = parseServerAddress(typed);
    if (address == null) {
      throw const ServerException('Enter an address such as $usualAddress.');
    }
    final attempt = ++_attempt;
    final client = _clientFor(address);
    final status = await client.status();
    if (!status.found) {
      throw const ServerException(
        'There is no PhotoFrame server at this address.',
      );
    }
    if (!status.initialized && !create) throw const NoAccountException();
    try {
      await (status.initialized
          ? client.login(username, password)
          : client.register(username, password));
    } on ServerException catch (e) {
      if (e.status == 401) {
        throw const ServerException('Wrong username or password.', status: 401);
      }
      rethrow;
    }
    // Another server was connected, or this one forgotten, meanwhile
    if (attempt != _attempt) {
      unawaited(client.signOut().catchError((Object _) {}));
      return;
    }
    _client = client;
    _username = username;
    _signedOut = false;
    _unreachable = null;
    _changed();
    await _save();
  }

  /// Changes the account signed in with, see [ServerClient.updateAccount].
  Future<void> updateAccount(
    String password, {
    String username = '',
    String next = '',
  }) async {
    final client = _client;
    await use((c) => c.updateAccount(password, username: username, next: next));
    if (username.isEmpty || !identical(client, _client)) return;
    _username = username;
    _changed();
    await _save();
  }

  /// Forgets the server here, and ends the login there if it answers.
  Future<void> disconnect() async {
    _attempt++;
    final client = isConnected ? _client : null;
    _client = null;
    _username = '';
    _signedOut = false;
    _changed();
    await _save();
    try {
      await client?.signOut();
    } on ServerException catch (e) {
      debugPrint('Signing out on the server: $e');
    }
  }

  /// Writes the login as it is by its turn, so that overlapping changes end in
  /// the last one. Failing only means signing in again after a restart.
  Future<void> _save() => _saving = _saving.then((_) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final client = _client;
      if (client == null) {
        await prefs.remove(_addressKey);
        await prefs.remove(_usernameKey);
      } else {
        await prefs.setString(_addressKey, '${client.address}');
        await prefs.setString(_usernameKey, _username);
      }
      if (client == null || _signedOut) {
        await _secure.delete(key: _tokenKey);
      } else {
        await _secure.write(key: _tokenKey, value: client.token);
      }
    } catch (e) {
      debugPrint('Could not save the server login: $e');
    }
  });

  /// Runs [action] with the signed-in client, if still at the server [at] when
  /// what it does is about that one. Notes when the login has ended.
  Future<T> use<T>(Future<T> Function(ServerClient) action, {Uri? at}) async {
    await ready;
    final client = _client;
    if (client == null) {
      throw const ServerException('Not connected to a PhotoFrame server.');
    }
    if (_signedOut) throw const ServerSignedOutException();
    if (at != null && client.address != at) {
      throw const ServerException('The app uses another server now.');
    }
    try {
      return await action(client);
    } on ServerSignedOutException {
      if (identical(client, _client)) {
        _signedOut = true;
        _changed();
        await _save();
      }
      rethrow;
    }
  }

  Future<List<ServerFrame>> frames() => use((client) => client.frames());

  Future<ServerFrame> addFrame(String host, {String password = ''}) =>
      use((client) => client.addFrame(host, password: password));

  /// The way to [device] through the server, null if it has none. Null at once
  /// when not signed in to one.
  Future<ServerRoute?>? routeTo(Device device) {
    if (device.isHotspot || (_loaded && !isConnected)) return null;
    return () async {
      await ready;
      if (!isConnected) return null;
      final prefs = await SharedPreferences.getInstance();
      return use((client) async {
        final frame = _frameOf(
          await client.frames(),
          device,
          SavedDevices.wakeTarget(prefs, device)?.frameId,
        );
        return frame == null ? null : client.routeTo(frame);
      });
    }();
  }

  /// [shown], the picture on [device], in more detail. Null if the server has
  /// none, or last sent another one: the frame got this one elsewhere.
  Future<Uint8List?> largePicture(Device device, Uint8List shown) async {
    if (device.isHotspot) return null;
    await ready;
    if (!isConnected) return null;
    try {
      final prefs = await SharedPreferences.getInstance();
      return await use((client) async {
        final frame = matchServerFrame(
          await client.frames(),
          frameId: device.id.isEmpty
              ? SavedDevices.wakeTarget(prefs, device)?.frameId ?? ''
              : device.id,
          host: device.address,
        );
        if (frame?.pictureAt == null) return null;
        // The frame keeps the small one as it was sent. Compared again after,
        // as the server may have got to the next picture by then.
        Future<bool> same() async =>
            listEquals(await client.picture(frame!), shown);
        if (!await same()) return null;
        final large = await client.picture(frame!, large: true);
        return await same() ? large : null;
      });
    } on ServerException catch (e) {
      debugPrint('Large picture: $e');
      return null;
    }
  }

  /// Which of [devices] answer through the server.
  Future<Set<Device>> reachable(Iterable<Device> devices) =>
      _which(devices, (client, frame) => client.answers(frame));

  /// Which of [devices] told the server that they are up. One that lost its
  /// power still counts for some minutes.
  Future<Set<Device>> reported(Iterable<Device> devices) =>
      _which(devices, (_, frame) async => frame.online ?? false);

  Future<bool> reportsUp(Device device) async =>
      (await reported([device])).isNotEmpty;

  Future<Set<Device>> _which(
    Iterable<Device> devices,
    Future<bool> Function(ServerClient client, ServerFrame frame) test,
  ) async {
    await ready;
    if (!isConnected) return {};
    final prefs = await SharedPreferences.getInstance();
    return use((client) async {
      final frames = await client.frames();
      final found = <Device>{};
      await Future.wait([
        for (final device in devices)
          if (_frameOf(
                frames,
                device,
                SavedDevices.wakeTarget(prefs, device)?.frameId,
              )
              case final frame?)
            () async {
              if (await test(client, frame)) found.add(device);
            }(),
      ]);
      return found;
    });
  }

  /// Not by its name: requests would go to the wrong one of two.
  static ServerFrame? _frameOf(
    List<ServerFrame> frames,
    Device device,
    String? wakeId,
  ) {
    final frame = matchServerFrame(
      frames,
      frameId: device.id.isEmpty ? wakeId ?? '' : device.id,
      host: device.address,
    );
    return frame == null || frame.host.isEmpty ? null : frame;
  }

  /// The version of the settings that wait for a frame on the server but were
  /// told it by the app, or undone there since
  final _told = <(Uri?, int), Object?>{};

  /// Nothing that waits for [frame] on the server is news to it any more.
  Future<void> _toldAll(ServerFrame frame) async {
    try {
      final stored = await use((client) => client.storedConfig(frame));
      _told[(address, frame.id)] = stored.version;
    } on ServerException catch (e) {
      debugPrint('Reading what waits for the frame: $e');
    }
  }

  /// Saves a [change] to the open frame, which is [device] with [frameId], with
  /// the server if it has the frame, see [passOn], and by [tell] what only the
  /// frame can change or the server can't get to it. An empty one only has the
  /// server read the frame. Returns what is still to be done after that.
  Future<Future<void> Function()?> saveSettings(
    Device device,
    String frameId,
    SettingsChange change,
    Future<void> Function(SettingsChange) tell,
  ) async {
    final on = await _served(device, frameId);
    if (on == null) {
      await tell(change);
      return null;
    }
    final own = change.framesOwn, shared = change.shared;
    var reaches = !on.refused;
    if (own.isNotEmpty) await tell(SettingsChange(config: own));
    if (!shared.isEmpty) {
      LeftToTell left = (
        change: shared,
        kept: false,
        reaches: reaches,
        waited: false,
      );
      try {
        final rest = await use(
          (client) => passOn(client, on, shared, told: _told[(address, on.id)]),
        );
        if (rest == null) return own.isEmpty ? null : () => _read(on);
        left = rest;
      } on ServerException catch (e) {
        if (e.status == 400) rethrow; // What it says of the change
        debugPrint('Saving settings on the server: $e');
      }
      try {
        final rest = left.change.without(own);
        if (!rest.isEmpty) await tell(rest);
        if (left.waited || left.kept) await _toldAll(on);
      } catch (e) {
        if (!left.kept || e is ApiException && e.statusCode == 400) rethrow;
        throw const KeptOnServerException();
      }
      reaches = left.reaches;
    } else if (own.isEmpty) {
      // Imported over what waits, which is not to undo it later
      return () async {
        if (on.refused || !await _read(on)) await _toldAll(on);
      };
    }
    // For the server to know of it now, not with the next picture
    return reaches ? () => _read(on) : null;
  }

  /// The server's entry of the frame, null if it has none or doesn't answer
  Future<ServerFrame?> _served(Device device, String frameId) async {
    if (device.isHotspot) return null;
    await ready;
    if (!isConnected) return null;
    try {
      final on = matchServerFrame(
        await frames().timeout(const Duration(seconds: 5)),
        frameId: frameId,
        host: device.address,
      );
      return on == null || on.host.isEmpty ? null : on;
    } on ServerException {
      return null;
    } on TimeoutException {
      return null;
    }
  }

  Future<bool> _read(ServerFrame frame) async {
    try {
      await use(
        (client) =>
            client.readFrame(frame, timeout: const Duration(seconds: 10)),
      );
      return true;
    } on ServerException catch (e) {
      debugPrint('Having the server read the frame: $e');
      return false;
    }
  }

  /// Has the server wake the frame with [frameId], at [host]. False if it has
  /// no part in it: no server, or one that doesn't know how to wake it.
  Future<bool> wakeFrame({
    required String frameId,
    required String host,
  }) async {
    await ready;
    if (_client == null) return false;
    return use((client) async {
      final frame = matchServerFrame(
        await client.frames(),
        frameId: frameId,
        host: host,
      );
      if (frame == null || !frame.canWake) return false;
      await client.wake(frame);
      return true;
    });
  }

  /// Whether to ask, once, if there is a server.
  Future<bool> shouldAsk() async {
    await ready;
    if (_client != null) return false;
    final prefs = await SharedPreferences.getInstance();
    return !(prefs.getBool(_askedKey) ?? false);
  }

  Future<void> asked() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool(_askedKey, true);
  }
}
