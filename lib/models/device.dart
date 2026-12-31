import '../services/epaper/panel.dart';
import 'bluetooth_wake.dart';

/// Where a frame in standalone hotspot mode (esp32-photoframe #90) serves its
/// API: its own hotspot's address, the same for every such frame.
const kHotspotHost = '192.168.4.1';

/// The name of the hotspot a frame with [deviceId] makes, for setup and in
/// standalone hotspot mode: as the firmware's get_setup_ap_ssid() builds it
String hotspotSsidFor(String deviceId) => deviceId.length < 12
    ? ''
    : 'PhotoFrame - ${deviceId.substring(7, 12).toUpperCase()}';

class Device {
  final String name;
  final String host;
  final int port;

  /// Password for the frame's own HTTP API (esp32-photoframe #130). Empty when
  /// the frame does not ask for one, which is the firmware default.
  final String password;

  /// A hotspot frame's own WiFi, which the app joins to reach it. Its name
  /// tells such frames apart: they all share [kHotspotHost]. Empty when
  /// unknown.
  final String hotspotSsid;
  final String hotspotPassword;

  /// The frame's own ID, once it has announced or reported it.
  final String id;

  /// What the frame calls the button that wakes it, for when it can no longer
  /// say so. Empty when unknown.
  final String wakeKey;

  const Device({
    required this.name,
    required this.host,
    this.port = 80,
    this.password = '',
    this.hotspotSsid = '',
    this.hotspotPassword = '',
    this.id = '',
    this.wakeKey = '',
  });

  /// What to do for a frame that sleeps
  String get wakeHint => wakeKey.isEmpty
      ? 'Press its button to wake it.'
      : 'Press its wake button ($wakeKey) to wake it.';

  /// As people and servers write it
  String get address => port == 80 ? host : '$host:$port';

  String get baseUrl => 'http://$host:$port';

  /// Reached over the frame's own hotspot rather than a home network
  bool get isHotspot => host == kHotspotHost;

  /// What its online status is kept under: a hotspot frame is online while
  /// its hotspot is up, and they all share [kHotspotHost]
  String get onlineKey =>
      hotspotSsid.isEmpty ? host : hotspotOnlineKey(hotspotSsid);

  /// Its setup hotspot, which tells whose radio is whose. Empty when unknown.
  String get setupSsid =>
      hotspotSsid.isNotEmpty ? hotspotSsid : hotspotSsidFor(id);

  static String hotspotOnlineKey(String ssid) => 'hotspot:$ssid';

  /// Whether the app knows how to join this frame's hotspot
  bool get canJoinHotspot =>
      isHotspot && hotspotSsid.isNotEmpty && hotspotPassword.isNotEmpty;

  Device copyWith({
    String? name,
    String? password,
    String? hotspotSsid,
    String? hotspotPassword,
    String? id,
    String? wakeKey,
  }) => Device(
    name: name ?? this.name,
    host: host,
    port: port,
    password: password ?? this.password,
    hotspotSsid: hotspotSsid ?? this.hotspotSsid,
    hotspotPassword: hotspotPassword ?? this.hotspotPassword,
    id: id ?? this.id,
    wakeKey: wakeKey ?? this.wakeKey,
  );

  Map<String, dynamic> toJson() => {
    'name': name,
    'host': host,
    'port': port,
    // Omitted rather than written empty, so a frame with no password leaves
    // no password-shaped entry behind.
    if (password.isNotEmpty) 'password': password,
    if (hotspotSsid.isNotEmpty) 'hotspot_ssid': hotspotSsid,
    if (hotspotPassword.isNotEmpty) 'hotspot_password': hotspotPassword,
    if (id.isNotEmpty) 'id': id,
    if (wakeKey.isNotEmpty) 'wake_key': wakeKey,
  };

  factory Device.fromJson(Map<String, dynamic> json) => Device(
    name: json['name'] as String,
    host: json['host'] as String,
    port: json['port'] as int? ?? 80,
    password: json['password'] as String? ?? '',
    hotspotSsid: json['hotspot_ssid'] as String? ?? '',
    hotspotPassword: json['hotspot_password'] as String? ?? '',
    id: json['id'] as String? ?? '',
    wakeKey: json['wake_key'] as String? ?? '',
  );

  @override
  bool operator ==(Object other) =>
      other is Device &&
      other.host == host &&
      other.port == port &&
      other.hotspotSsid == hotspotSsid;

  @override
  int get hashCode => Object.hash(host, port, hotspotSsid);
}

/// Where a frame keeps its pictures
enum FrameStorage { sdCard, flash, missingCard, none }

/// Why the frame last restarted by itself, for a bug report
class CrashReport {
  const CrashReport({
    required this.summary,
    required this.reason,
    required this.firmware,
    required this.at,
  });

  /// All of it, in a line
  final String summary;
  final String reason;
  final String firmware;

  /// Null if the frame didn't know the time
  final DateTime? at;

  static CrashReport? fromJson(Object? json) => switch (json) {
    {'summary': final String summary} => CrashReport(
      summary: summary,
      reason: json['reason'] as String? ?? '',
      firmware: json['firmware'] as String? ?? '',
      at: switch (json['time']) {
        final num seconds => DateTime.fromMillisecondsSinceEpoch(
          seconds.toInt() * 1000,
        ),
        _ => null,
      },
    ),
    _ => null,
  };
}

/// A panel that a driver board can have on it
class PanelChoice {
  const PanelChoice({required this.id, required this.label, this.connector});

  final String id;
  final String label;

  /// Where it plugs in, if the board's jumper has to be set for that
  final String? connector;
}

class SystemInfo {
  final String deviceName;
  final String deviceId;
  final String firmwareVersion;
  final String board;
  final int displayWidth;
  final int displayHeight;
  final int storageTotal;
  final int storageUsed;

  /// Null on firmware that doesn't say
  final FrameStorage? storage;

  /// The panel it drives, and all it could: more than one on a driver board
  final String panel;
  final List<PanelChoice> panels;

  /// Display color model: "gc16" (16-level grayscale), "gc4" (4-level
  /// grayscale), "bw" (plain black and white, 2 levels), "spectra6" (6-color),
  /// or "" for legacy firmware (treated as color). Any other value is treated
  /// as color.
  final String displayType;

  /// The built-in radio that can wake this frame, if it has one and it is on
  final WakeRadio? wakeRadio;

  /// Whether the frame can join a tailnet by itself
  final bool tailscaleSupported;

  /// What is printed on or known as the button that wakes it
  final String wakeKey;
  final CrashReport? lastCrash;

  const SystemInfo({
    required this.deviceName,
    required this.deviceId,
    required this.firmwareVersion,
    required this.board,
    required this.displayWidth,
    required this.displayHeight,
    required this.storageTotal,
    required this.storageUsed,
    this.storage,
    this.panel = '',
    this.panels = const [],
    this.displayType = '',
    this.wakeRadio,
    this.tailscaleSupported = false,
    this.wakeKey = '',
    this.lastCrash,
  });

  double get storageUsedPercent =>
      storageTotal > 0 ? storageUsed / storageTotal : 0;

  /// Whether it can keep pictures. Assumed of firmware that doesn't say.
  bool get keepsPictures => switch (storage) {
    FrameStorage.missingCard || FrameStorage.none => false,
    _ => true,
  };

  /// True for grayscale panels (GC16, 4-gray, black and white).
  bool get isGrayscale => grayLevels != null;

  /// Number of gray levels the panel shows: 16 on "gc16", 4 on "gc4", 2 on
  /// "bw", null on a color panel.
  int? get grayLevels => grayLevelsOf(displayType);

  factory SystemInfo.fromJson(Map<String, dynamic> json) {
    return SystemInfo(
      deviceName: json['device_name'] as String? ?? '',
      deviceId: json['device_id'] as String? ?? '',
      firmwareVersion: json['version'] as String? ?? '',
      board: json['board_name'] as String? ?? '',
      displayWidth: (json['width'] as num?)?.toInt() ?? 0,
      displayHeight: (json['height'] as num?)?.toInt() ?? 0,
      storageTotal: (json['storage_total'] as num?)?.toInt() ?? 0,
      storageUsed: (json['storage_used'] as num?)?.toInt() ?? 0,
      storage: switch (json) {
        {'sdcard_inserted': true} => FrameStorage.sdCard,
        {'has_flash_storage': true} => FrameStorage.flash,
        {'has_sdcard': true} => FrameStorage.missingCard,
        {'has_sdcard': false} => FrameStorage.none,
        _ => null,
      },
      panel: json['panel'] as String? ?? '',
      panels: [
        for (final p in json['panels'] as List? ?? const [])
          if (p case {'id': final String id, 'label': final String label})
            PanelChoice(
              id: id,
              label: label,
              connector: p['connector'] as String?,
            ),
      ],
      displayType: json['display_type'] as String? ?? '',
      wakeRadio: parseWakeRadio(json),
      tailscaleSupported: json['tailscale_supported'] == true,
      wakeKey: json['wakeup_key_name'] as String? ?? '',
      lastCrash: CrashReport.fromJson(json['last_crash']),
    );
  }
}

class BatteryInfo {
  final int voltage; // millivolts
  final int level;
  final bool charging;
  final bool usbConnected;
  final bool batteryConnected;

  const BatteryInfo({
    required this.voltage,
    required this.level,
    required this.charging,
    required this.usbConnected,
    required this.batteryConnected,
  });

  factory BatteryInfo.fromJson(Map<String, dynamic> json) {
    return BatteryInfo(
      voltage: (json['battery_voltage'] as num?)?.toInt() ?? 0,
      level: (json['battery_level'] as num?)?.toInt() ?? 0,
      charging: json['charging'] as bool? ?? false,
      usbConnected: json['usb_connected'] as bool? ?? false,
      batteryConnected: json['battery_connected'] as bool? ?? false,
    );
  }

  /// For the list of frames, as told [at]. Null without a battery
  FrameBattery? toldAt(DateTime at) =>
      batteryConnected ? FrameBattery.of(level, charging, at) : null;
}

/// What a frame last said of its battery, which the app keeps to show while
/// the frame sleeps.
class FrameBattery {
  const FrameBattery._(this.level, this.charging, this.at);

  /// In percent
  final int level;
  final bool charging;

  /// When the frame said so
  final DateTime at;

  /// Null for a [level] that is none, as frames send for one not known
  static FrameBattery? of(int level, bool charging, DateTime at) =>
      level < 0 || level > 100 ? null : FrameBattery._(level, charging, at);

  bool get low => level <= 20;

  /// Whether it still says something about the battery now
  bool get recent => DateTime.now().difference(at) < const Duration(days: 7);

  /// Of a frame that sleeps: it may have been unplugged since
  FrameBattery get asleep => FrameBattery._(level, false, at);

  Map<String, dynamic> toJson() => {
    'level': level,
    'charging': charging,
    'at': at.toUtc().toIso8601String(),
  };

  static FrameBattery? fromJson(Map<String, dynamic> json) => of(
    (json['level'] as num).toInt(),
    json['charging'] == true,
    DateTime.parse(json['at'] as String),
  );
}

/// The firmware a frame last said it runs, kept like [FrameBattery].
class FrameFirmware {
  const FrameFirmware._(this.version, this.at);

  final String version;

  /// When the frame said so
  final DateTime at;

  /// Null for a frame that doesn't tell its [version]
  static FrameFirmware? of(String version, DateTime at) =>
      version.isEmpty ? null : FrameFirmware._(version, at);

  Map<String, dynamic> toJson() => {
    'version': version,
    'at': at.toUtc().toIso8601String(),
  };

  static FrameFirmware? fromJson(Map<String, dynamic> json) =>
      of(json['version'] as String, DateTime.parse(json['at'] as String));
}

class SensorInfo {
  /// In °C
  final double temperature;
  final double humidity;

  const SensorInfo({required this.temperature, required this.humidity});

  /// Null from a frame without a sensor, or whose didn't answer
  static SensorInfo? fromJson(Map<String, dynamic> json) => switch (json) {
    {'temperature': final num temperature, 'humidity': final num humidity} =>
      SensorInfo(
        temperature: temperature.toDouble(),
        humidity: humidity.toDouble(),
      ),
    _ => null,
  };
}

/// How far a board turns its picture when it hangs as it is meant to:
/// BOARD_HAL_DISPLAY_ROTATION_DEG in the firmware's board_*.h.
int usualRotationOf(String board) => switch (board) {
  'waveshare_photopainter_73' || 'paperlesspaper_openpaper7' => 180,
  _ => 0,
};

/// Whether the picture is flipped from that. Firmware takes no other angle.
/// A server may not know the board yet, nor then which way is up.
bool isUpsideDown(int? degrees, String board) =>
    board.isNotEmpty && degrees == 180 - usualRotationOf(board);
