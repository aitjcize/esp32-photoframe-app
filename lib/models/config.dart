import '../services/cron.dart';
import 'bluetooth_wake.dart';

class DeviceConfig {
  // General
  final String deviceName;
  final String wifiSsid;
  // "sta" (joins wifiSsid) or "hotspot" (its own network, #90). Old firmware
  // doesn't report it; supportsWifiMode hides the switch there.
  final String wifiMode;
  final bool supportsWifiMode;
  final String displayOrientation;

  /// Null when the frame has not said
  final int? displayRotationDeg;
  // Install a new published firmware release on its own when the frame's
  // once-a-day update check finds one. Null on firmware without the setting,
  // which hides it.
  final bool? autoUpdate;
  final String timezone;
  final String ntpServer;

  // Network settings (#43). Old firmware doesn't have these keys;
  // supportsStaticIp gates the UI so old devices render as before.
  final bool supportsStaticIp;
  final String ipMode; // "dhcp" or "static"
  final String staticIp;
  final String staticNetmask;
  final String staticGateway;
  final String dnsServer;

  // Password on the frame's own HTTP API (#130). The frame never reports the
  // password itself, only whether one is set. Null on older firmware, which
  // has no such setting at all.
  final bool? httpAuthEnabled;

  // Auto Rotate
  final bool autoRotate;
  final List<String>
  rotateCron; // 3-field cron rules: "minute hour day-of-week"
  // Whether the device firmware understands rotate_cron. Old firmware only has
  // rotate_interval, so it silently ignores cron rules it can't express.
  final bool supportsCron;
  // rotate_schedules (esp32-photoframe #180): every source setting is a
  // schedule's. Null on older firmware, whose source settings are below.
  final List<Map<String, dynamic>>? rotateSchedules;
  final String rotationMode; // "storage" or "url"
  final String sdRotationMode; // "sequential" or "random"
  final String imageUrl;
  final bool saveDownloadedImages;
  final String accessToken;
  final String httpHeaderKey;
  final String httpHeaderValue;

  // Sleep
  final bool sleepScheduleEnabled;
  final int sleepScheduleStart; // minutes from midnight
  final int sleepScheduleEnd;

  // The servers whose own certificates the frame trusts, null on firmware
  // that trusts none, and why its last picture from a URL failed, if it did
  final List<String>? certServers;
  final String lastFetchError;

  // Power
  final bool deepSleepEnabled;
  // A badge on the picture below this percentage. Null on firmware without.
  final bool? lowBatteryBadge;
  final int? lowBatteryThreshold;
  final BluetoothWakeConfig? bluetoothWake;

  // Home Assistant
  final String haUrl;

  /// Where the frame tells that it is up or goes to sleep, empty for nowhere.
  /// Null on firmware without the setting
  final String? statusUrl;

  // AI
  final String openaiApiKey;
  final String googleApiKey;

  // Null on firmware without the setting
  final bool? debugLog;

  const DeviceConfig({
    Map<String, dynamic>? json,
    required this.deviceName,
    required this.wifiSsid,
    this.wifiMode = 'sta',
    this.supportsWifiMode = false,
    required this.displayOrientation,
    required this.displayRotationDeg,
    this.autoUpdate,
    required this.timezone,
    required this.ntpServer,
    this.supportsStaticIp = false,
    this.ipMode = 'dhcp',
    this.staticIp = '',
    this.staticNetmask = '255.255.255.0',
    this.staticGateway = '',
    this.dnsServer = '',
    this.httpAuthEnabled,
    required this.autoRotate,
    required this.rotateCron,
    this.supportsCron = true,
    this.rotateSchedules,
    required this.rotationMode,
    required this.sdRotationMode,
    required this.imageUrl,
    required this.saveDownloadedImages,
    required this.accessToken,
    required this.httpHeaderKey,
    required this.httpHeaderValue,
    required this.sleepScheduleEnabled,
    required this.sleepScheduleStart,
    required this.sleepScheduleEnd,
    required this.deepSleepEnabled,
    this.certServers,
    this.lastFetchError = '',
    this.lowBatteryBadge,
    this.lowBatteryThreshold,
    this.debugLog,
    this.bluetoothWake,
    required this.haUrl,
    this.statusUrl,
    required this.openaiApiKey,
    required this.googleApiKey,
  }) : _json = json;

  bool get isHotspot => wifiMode == 'hotspot';

  /// As the frame told it
  final Map<String, dynamic>? _json;

  /// With [updates] as the frame takes them, null if it didn't tell it all
  DeviceConfig? changedBy(Map<String, dynamic> updates) => _json == null
      ? null
      : DeviceConfig.fromJson({
          ..._json,
          for (final MapEntry(:key, :value) in updates.entries)
            if (supportsCron || key != 'rotate_cron') key: value,
        });

  factory DeviceConfig.fromJson(Map<String, dynamic> json) {
    return DeviceConfig(
      json: json,
      deviceName: json['device_name'] as String? ?? '',
      wifiSsid: json['wifi_ssid'] as String? ?? '',
      wifiMode: json['wifi_mode'] == 'hotspot' ? 'hotspot' : 'sta',
      supportsWifiMode: json.containsKey('wifi_mode'),
      displayOrientation: json['display_orientation'] as String? ?? 'landscape',
      displayRotationDeg: (json['display_rotation_deg'] as num?)?.toInt(),
      autoUpdate: json['auto_update'] as bool?,
      timezone: json['timezone'] as String? ?? '',
      ntpServer: json['ntp_server'] as String? ?? '',
      // Old firmware has no static IP / DNS support and no ip_mode key.
      supportsStaticIp: json.containsKey('ip_mode'),
      ipMode: json['ip_mode'] as String? ?? 'dhcp',
      staticIp: json['static_ip'] as String? ?? '',
      staticNetmask: (json['static_netmask'] as String?)?.isNotEmpty == true
          ? json['static_netmask'] as String
          : '255.255.255.0',
      staticGateway: json['static_gateway'] as String? ?? '',
      dnsServer: json['dns_server'] as String? ?? '',
      httpAuthEnabled: json['http_auth_enabled'] as bool?,
      autoRotate: json['auto_rotate'] as bool? ?? false,
      // Prefer rotate_cron; fall back to a legacy rotate_interval (older
      // firmware) so the schedule still shows correctly, else the default.
      rotateCron:
          (json['rotate_cron'] as List?)?.map((e) => e.toString()).toList() ??
          (json['rotate_interval'] is num
              ? [intervalToCron((json['rotate_interval'] as num).toInt())]
              : const ['0 */12 *']),
      // Old firmware reports rotate_interval and no rotate_cron.
      supportsCron: json.containsKey('rotate_cron'),
      rotateSchedules: json['rotate_schedules'] is List
          ? [
              for (final s in json['rotate_schedules'] as List)
                if (s is Map)
                  Map<String, dynamic>.of(s.cast<String, dynamic>()),
            ]
          : null,
      rotationMode: json['rotation_mode'] as String? ?? 'storage',
      sdRotationMode: json['sd_rotation_mode'] as String? ?? 'sequential',
      imageUrl: json['image_url'] as String? ?? '',
      saveDownloadedImages: json['save_downloaded_images'] as bool? ?? false,
      accessToken: json['access_token'] as String? ?? '',
      httpHeaderKey: json['http_header_key'] as String? ?? '',
      httpHeaderValue: json['http_header_value'] as String? ?? '',
      sleepScheduleEnabled: json['sleep_schedule_enabled'] as bool? ?? false,
      sleepScheduleStart: (json['sleep_schedule_start'] as num?)?.toInt() ?? 0,
      sleepScheduleEnd: (json['sleep_schedule_end'] as num?)?.toInt() ?? 0,
      bluetoothWake: BluetoothWakeConfig.parse(json),
      deepSleepEnabled: json['deep_sleep_enabled'] as bool? ?? false,
      certServers: switch (json) {
        {'ca_cert_servers': final List servers} => [
          for (final s in servers) '$s',
        ],
        // Firmware that kept one
        {'ca_cert_set': true, 'ca_cert_server': final String server}
            when server.isNotEmpty =>
          [server],
        {'ca_cert_set': _} => const [],
        _ => null,
      },
      lastFetchError: json['last_fetch_error'] as String? ?? '',
      lowBatteryBadge: json['low_battery_indicator'] as bool?,
      lowBatteryThreshold: (json['low_battery_threshold'] as num?)?.toInt(),
      debugLog: json['debug_log_enabled'] as bool?,
      haUrl: json['ha_url'] as String? ?? '',
      statusUrl: json['status_url'] as String?,
      openaiApiKey: json['openai_api_key'] as String? ?? '',
      googleApiKey: json['google_api_key'] as String? ?? '',
    );
  }
}
