import 'dart:convert';

/// A frame's settings to keep or to give to another frame, in the format the
/// frame's own web page exports and imports.
class SettingsFile {
  const SettingsFile({this.config, this.processing, this.palette, this.info});

  final Map<String, dynamic>? config, processing, palette;

  /// What frame they are from, which import ignores
  final Map<String, dynamic>? info;

  static const _secrets = {
    'access_token',
    'http_header_value',
    'openai_api_key',
    'google_api_key',
    'wifi_password',
  };

  // Another frame has its own wiring and module
  static bool _isWiring(String key) => key.toLowerCase().startsWith('bt_wake_');

  static Map<String, dynamic>? _map(Object? value) =>
      value is Map<String, dynamic> ? Map.of(value) : null;

  // Tell the bare settings that earlier versions of this app exported
  static const _settings = {
    'device_name',
    'display_orientation',
    'timezone',
    'ntp_server',
    'ha_url',
    'auto_rotate',
    'rotate_cron',
    'rotate_schedules',
    'deep_sleep_enabled',
  };

  /// Reads what this app or the web page exported. Throws a
  /// [FormatException] that says what is wrong with [text].
  factory SettingsFile.parse(String text) {
    Object? data;
    try {
      data = jsonDecode(text.trim());
    } on FormatException {
      throw const FormatException(
        'That is not the whole text of an export. Copy all of it, from the '
        'first { to the last }.',
      );
    }
    if (data is Map<String, dynamic>) {
      var config = _map(data['config']);
      final processing = _map(data['processing']);
      final palette = _map(data['palette']);
      if (config == null &&
          processing == null &&
          palette == null &&
          _settings.any(data.containsKey)) {
        config = Map.of(data);
      }
      config?.removeWhere((key, _) => _isWiring(key));
      if (config != null || processing != null || palette != null) {
        return SettingsFile(
          config: config,
          processing: processing,
          palette: palette,
        );
      }
    }
    throw const FormatException('There are no frame settings in that text.');
  }

  /// Without what is secret: the clipboard is readable by other apps and
  /// synced to other devices. A frame keeps its own for what is missing.
  String encode() {
    final config = this.config == null ? null : Map.of(this.config!);
    config?.removeWhere((key, _) => _secrets.contains(key) || _isWiring(key));
    if (config?['rotate_schedules'] case final List schedules) {
      config!['rotate_schedules'] = [
        for (final s in schedules)
          s is Map
              ? {
                  for (final e in s.entries)
                    if (!_secrets.contains(e.key)) e.key: e.value,
                }
              : s,
      ];
    }
    return const JsonEncoder.withIndent('  ').convert({
      'config': ?config,
      'processing': ?processing,
      'palette': ?palette,
      if (info case final info?)
        'system_info': {
          for (final key in const [
            'board_name',
            'display_type',
            'width',
            'height',
            'version',
          ])
            if (info.containsKey(key)) key: info[key],
        },
    });
  }

  /// The settings in [config] that a frame which now reports [now] did not
  /// take. It skips a value it can't use and still answers that all is well.
  static List<String> notTaken(
    Map<String, dynamic> config,
    Map<String, dynamic> now,
  ) => [
    for (final MapEntry(:key, :value) in config.entries)
      if (now.containsKey(key) &&
          !_status.hasMatch(key) &&
          !_same(value, now[key]))
        key,
  ];

  // What the frame reports of itself is not a setting of the file
  static final _status = RegExp(
    r'(_configured|_available)$|'
    r'^(last_fetch_error|http_auth_enabled|ca_cert_\w+|wifi_mode)$',
  );

  /// Whether [now] has everything [sent] says. An export leaves out secrets,
  /// and the frame may number schedules anew.
  static bool _same(Object? sent, Object? now) {
    if (sent is num && now is num) return (sent - now).abs() < 1e-4;
    if (sent is List && now is List) {
      return sent.length == now.length &&
          [
            for (final (i, v) in sent.indexed) _same(v, now[i]),
          ].every((same) => same);
    }
    if (sent is Map && now is Map) {
      return sent.entries.every(
        (e) => e.key == 'id' || _same(e.value, now[e.key]),
      );
    }
    return sent == now;
  }
}
