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
    this._processing,
    this._palette,
  );

  final ServerProvider _server;
  final Uri _address;
  final ServerFrame frame;
  final Set<String> _urls;
  Map<String, dynamic> _config;
  Map<String, dynamic>? _processing, _palette;

  /// Changes being sent, and those that go with the next request
  Map<String, dynamic> _sending = {}, _waiting = {};
  Map<String, dynamic>? _sendingProcessing, _waitingProcessing;
  Map<String, dynamic>? _sendingPalette, _waitingPalette;
  Future<void> _last = Future.value();
  Future<void>? _next;

  StoredState state = StoredState.untouched;

  /// With the changes not saved yet
  Map<String, dynamic> get config => {..._config, ..._sending, ..._waiting};

  /// How the frame makes its pictures, null if it never told
  Map<String, dynamic>? get processing =>
      _waitingProcessing ?? _sendingProcessing ?? _processing;

  /// What the panel's colors look like, if the frame told
  Map<String, dynamic>? get palette =>
      _waitingPalette ?? _sendingPalette ?? _palette;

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
              stored.processing,
              stored.palette,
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

  /// As `ServerClient.channel`: the server hands it on by itself, apart from
  /// the settings.
  Future<ServerChannel> channel({
    ServerChannel? known,
    String? to,
    String? notTo,
  }) => _server.use(
    at: _address,
    (client) => client.channel(frame, known: known, to: to, notTo: notTo),
  );

  /// Saves [updates], and all of [processing] and [palette] if given, with
  /// others made while an earlier save was under way.
  Future<void> save(
    Map<String, dynamic> updates, {
    Map<String, dynamic>? processing,
    Map<String, dynamic>? palette,
  }) {
    _waiting = {..._waiting, ...updates};
    _waitingProcessing = processing ?? _waitingProcessing;
    _waitingPalette = palette ?? _waitingPalette;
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
    final processing = _sendingProcessing = _waitingProcessing;
    _waitingProcessing = null;
    final palette = _sendingPalette = _waitingPalette;
    _waitingPalette = null;
    var result = StoredState.untouched;
    try {
      await _server.use(at: _address, (client) async {
        // It keeps what it is given and nothing else, so on top of its latest
        final latest = (await client.storedConfig(frame)).config;
        if (latest.isNotEmpty) _config = latest;
        final next = {..._config, ..._sending};
        final pushed = await client.saveConfig(
          frame,
          {
            for (final MapEntry(:key, :value) in next.entries)
              // Unchanged, the status update URL is the server's to fill in
              if (!_framesOwn(key) &&
                  (key != 'status_url' || _sending.containsKey(key)))
                key: value,
          },
          processing: processing,
          palette: palette,
        );
        if (_sending['device_name'] case final String name) {
          await client.updateFrame(frame, {'name': name});
        }
        _config = next;
        _processing = processing ?? _processing;
        _palette = palette ?? _palette;
        result = pushed == 'synced'
            ? StoredState.onFrame
            : StoredState.onServer;
      });
    } finally {
      _sending = {};
      _sendingProcessing = _sendingPalette = null;
      state =
          _waiting.isEmpty &&
              _waitingProcessing == null &&
              _waitingPalette == null
          ? result
          : StoredState.saving;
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
      key != 'bt_wake_enabled' &&
          ['wifi_', 'static_', 'bt_wake_', 'ca_cert_'].any(key.startsWith);
}
