import 'dart:async';

import 'package:flutter/foundation.dart';

import '../models/server.dart';
import '../providers/server_provider.dart';
import 'server_client.dart';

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
              if (!isFramesOwn(key) &&
                  (key != 'status_url' || _sending.containsKey(key)))
                key: value,
          },
          processing: processing,
          palette: palette,
        );
        if (_ofFrame(_sending) case final row when row.isNotEmpty) {
          await client.updateFrame(frame, row);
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
}

/// Settings a server may not change, or that only tell of others
bool isFramesOwn(String key) =>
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

/// What the server keeps of these besides the settings themselves.
Map<String, Object?> _ofFrame(Map<String, dynamic> updates) => {
  'name': ?updates['device_name'],
  'orientation': ?updates['display_orientation'],
};

/// A change to a frame's settings, its [processing] and [palette] whole.
class SettingsChange {
  const SettingsChange({this.config = const {}, this.processing, this.palette});

  final Map<String, dynamic> config;
  final Map<String, dynamic>? processing, palette;

  bool get isEmpty => config.isEmpty && processing == null && palette == null;

  /// What only the frame can change. How a wake module is wired goes with
  /// whether it is used.
  Map<String, dynamic> get framesOwn {
    final own = {
      for (final MapEntry(:key, :value) in config.entries)
        if (isFramesOwn(key)) key: value,
    };
    return own.keys.any((key) => key.startsWith('bt_wake_'))
        ? {...own, _wakes: ?config[_wakes]}
        : own;
  }

  static const _wakes = 'bt_wake_enabled';

  /// Without the settings the frame was [told] already
  SettingsChange without(Map<String, dynamic> told) => SettingsChange(
    config: {
      for (final MapEntry(:key, :value) in config.entries)
        if (!told.containsKey(key)) key: value,
    },
    processing: processing,
    palette: palette,
  );

  /// What a server can pass on
  SettingsChange get shared => SettingsChange(
    config: {
      for (final MapEntry(:key, :value) in config.entries)
        if (!isFramesOwn(key)) key: value,
    },
    processing: processing,
    palette: palette,
  );
}

/// Whether [all] of some settings has what [part] has, in any order.
bool _has(Object? all, Object? part) => switch (part) {
  null => true,
  final Map<dynamic, dynamic> map =>
    all is Map && map.entries.every((e) => _same(all[e.key], e.value)),
  _ => _same(all, part),
};
bool _same(Object? a, Object? b) => switch (b) {
  final Map<dynamic, dynamic> map => a is Map && _has(a, map),
  final List<dynamic> list =>
    a is List &&
        a.length == list.length &&
        list.indexed.every((e) => _same(a[e.$1], e.$2)),
  _ => a == b,
};

/// What [passOn] leaves to tell the frame itself.
typedef LeftToTell = ({
  SettingsChange change,

  /// The server has the change all the same
  bool kept,

  /// The server may get to the frame after that
  bool reaches,

  /// [change] has settings that waited for the frame
  bool waited,
});

/// The server has a change that the frame gets later: it stopped answering.
class KeptOnServerException implements Exception {
  const KeptOnServerException();

  @override
  String toString() =>
      'The frame did not answer. Your server has the change, and passes it on '
      'when the frame next fetches a picture.';
}

/// The single source of older firmware, next to schedules with their own
const _oldSource = {
  'rotate_cron',
  'rotate_interval',
  'rotation_mode',
  'sd_rotation_mode',
  'image_url',
  'access_token',
  'http_header_key',
  'http_header_value',
  'save_downloaded_images',
};

/// Has the server save [change] for a frame that answers and pass it on, as its
/// web page does. Null once the frame has it. The frame was [told] the settings
/// of that version by the app, though the server takes them as waiting for it.
Future<LeftToTell?> passOn(
  ServerClient server,
  ServerFrame on,
  SettingsChange change, {
  Object? told,
}) async {
  var stored = await server.storedConfig(on);
  final waiting =
      stored.undelivered && (told == null || stored.version != told);
  // The server passes on all it has of the frame, so it needs what was changed
  // there. Unless the frame has yet to get something: reading it undoes that.
  if (!waiting && !on.refused) {
    try {
      await server.readFrame(on, timeout: const Duration(seconds: 10));
    } on ServerException catch (e) {
      debugPrint('Having the server read the frame: $e');
      return (change: change, kept: false, reaches: false, waited: false);
    }
    stored = await server.storedConfig(on);
  }
  final updates = {...change.config};
  // Firmware without cron rules is told both, and only keeps the interval
  if (updates.containsKey('rotate_interval') &&
      !stored.config.containsKey('rotate_cron')) {
    updates.remove('rotate_cron');
  }
  final next = {...stored.config, ...updates}
    ..removeWhere((key, _) => isFramesOwn(key));
  final LeftToTell left = (
    // With what waited, which the frame would not get after a newer change
    change: waiting
        ? SettingsChange(
            config: {
              for (final MapEntry(:key, :value) in next.entries)
                if (updates.containsKey(key) ||
                    next['rotate_schedules'] is! List ||
                    !_oldSource.contains(key))
                  key: value,
            },
            processing: change.processing ?? stored.processing,
            palette: change.palette ?? stored.palette,
          )
        : change,
    kept: false,
    reaches: !on.refused,
    waited: waiting,
  );
  // The owner doesn't want a server to manage the frame: this one would turn
  // that on again where the address is its own
  final unmanaged = switch (next['rotate_schedules']) {
    final List<dynamic> schedules => schedules.any(
      (s) => s is Map && s['source'] == 'url' && s['manage_config'] == false,
    ),
    _ => false,
  };
  if (stored.config.isEmpty || on.refused || unmanaged) return left;
  final String pushed;
  try {
    pushed = await server.saveConfig(
      on,
      {
        for (final MapEntry(:key, :value) in next.entries)
          // Unchanged, the status update URL is the server's to fill in
          if (key != 'status_url' || updates.containsKey(key)) key: value,
      },
      processing: change.processing ?? stored.processing,
      palette: change.palette ?? stored.palette,
      timeout: const Duration(seconds: 40),
    );
  } on ServerException catch (e) {
    if (e.status == 400) rethrow; // What it says of the change
    debugPrint('Saving settings on the server: $e');
    var kept = false;
    if (e.status == null) {
      // It may have it, and still be waiting for the frame
      try {
        final now = await server.storedConfig(on);
        // Saving what waits already leaves its version
        kept =
            now.version != stored.version ||
            now.undelivered &&
                _has(now.config, updates) &&
                _has(now.processing, change.processing) &&
                _has(now.palette, change.palette);
      } on ServerException {
        // Then only the frame can have it
      }
    }
    return (
      change: left.change,
      kept: kept,
      reaches: true,
      waited: left.waited,
    );
  }
  if (_ofFrame(updates) case final row when row.isNotEmpty) {
    try {
      await server.updateFrame(on, row);
    } on ServerException catch (e) {
      debugPrint('Naming the frame on the server: $e');
    }
  }
  return pushed == 'synced' || pushed == 'unchanged'
      ? null
      : (
          change: left.change,
          kept: true,
          // Each wrong password brings the frame closer to refusing them all
          reaches: pushed != 'auth_required',
          waited: left.waited,
        );
}
