import 'dart:async';

import '../models/server.dart';
import '../providers/server_provider.dart';

/// What became of the last change to [StoredSettings].
enum StoredState { untouched, saving, onServer, onFrame }

/// The settings a PhotoFrame server keeps for a frame that doesn't answer. The
/// server passes changes on, now if it can wake the frame, else when the frame
/// next fetches a picture.
class StoredSettings {
  StoredSettings._(
    this._server,
    this._address,
    this.frame,
    this._config,
    this._urls,
  );

  final ServerProvider _server;
  final Uri _address;
  final ServerFrame frame;
  final Set<String> _urls;
  Map<String, dynamic> _config;

  /// Changes being sent, and those that go with the next request
  Map<String, dynamic> _sending = {}, _waiting = {};
  Future<void> _last = Future.value();
  Future<void>? _next;

  StoredState state = StoredState.untouched;

  /// With the changes not saved yet
  Map<String, dynamic> get config => {..._config, ..._sending, ..._waiting};

  /// Null if the server has none of the frame [find] picks.
  static Future<StoredSettings?> load(
    ServerProvider server,
    ServerFrame? Function(List<ServerFrame> frames) find,
  ) async {
    await server.ready;
    final address = server.address;
    if (address == null) return null;
    return server.use(at: address, (client) async {
      final frame = find(await client.frames());
      if (frame == null) return null;
      final stored = await client.storedConfig(frame);
      return stored.config.isEmpty
          ? null
          : StoredSettings._(
              server,
              address,
              frame,
              stored.config,
              stored.urls,
            );
    });
  }

  /// The frame on the server at [address], if it is of that one.
  ServerFrame? frameAt(Uri? address) => address == _address ? frame : null;

  /// Whether the frame fetches pictures with which the server can send it
  /// changes.
  bool get delivers {
    final now = config;
    bool here(Object? url) => url is String && _urls.contains(url.trim());
    if (now['auto_rotate'] == false) return false;
    final schedules = now['rotate_schedules'];
    return schedules is List
        ? schedules.any(
            (s) =>
                s is Map &&
                s['source'] == 'url' &&
                here(s['url']) &&
                s['manage_config'] != false,
          )
        : now['rotation_mode'] == 'url' && here(now['image_url']);
  }

  /// Saves [updates], with others made while an earlier save was under way.
  Future<void> save(Map<String, dynamic> updates) {
    _waiting = {..._waiting, ...updates};
    state = StoredState.saving;
    return _next ??= _last = _last.then(
      (_) => _send(),
      onError: (_) => _send(),
    );
  }

  Future<void> _send() async {
    _next = null;
    _sending = _waiting;
    _waiting = {};
    var result = StoredState.untouched;
    try {
      await _server.use(at: _address, (client) async {
        // It keeps what it is given and nothing else, so on top of its latest
        final latest = (await client.storedConfig(frame)).config;
        if (latest.isNotEmpty) _config = latest;
        final next = {..._config, ..._sending};
        final pushed = await client.saveConfig(frame, {
          for (final MapEntry(:key, :value) in next.entries)
            if (!_framesOwn(key)) key: value,
        });
        _config = next;
        result = pushed == 'synced'
            ? StoredState.onFrame
            : StoredState.onServer;
      });
    } finally {
      _sending = {};
      state = _waiting.isEmpty ? result : StoredState.saving;
    }
  }

  /// Settings a server may not change, or that only tell of others
  static bool _framesOwn(String key) =>
      const {
        'ip_mode',
        'dns_server',
        'ntp_server',
        'http_auth_enabled',
        'http_password',
        'last_fetch_error',
        'channel',
        'ota_channel',
        'dev_channel',
      }.contains(key) ||
      ['wifi_', 'static_', 'bt_wake_', 'ca_cert_'].any(key.startsWith);
}
