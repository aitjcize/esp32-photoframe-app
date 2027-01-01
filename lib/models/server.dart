import 'dart:convert';
import 'device.dart';
import 'page.dart';

/// What pictures to make with AI: the service, its model and a description.
typedef FramePrompt = ({String maker, String model, String text});

const FramePrompt noPrompt = (maker: '', model: '', text: '');

/// The firmware a frame is updated to, as the server last knew. [pending] is
/// what it changes to when the frame next fetches a picture, [deviceId] the
/// frame it is for. All empty: not known.
typedef ServerChannel = ({
  String channel,
  String pending,
  String deviceId,
  String state,
});

FramePrompt _promptIn(Map<String, dynamic> json) => (
  maker: json['ai_provider'] as String? ?? '',
  model: json['ai_model'] as String? ?? '',
  text: json['ai_prompt'] as String? ?? '',
);

/// Null from a server that keeps them elsewhere, before v1.28
List<String>? _addressesOf(Map<String, dynamic> json) =>
    switch (json['image_urls']) {
      final List<dynamic> all => [...all.whereType<String>()],
      _ => null,
    };

/// The web addresses in [text], one on each line.
List<String> addressesIn(String text) => [
  for (final line in text.split('\n'))
    if (line.trim().isNotEmpty) line.trim(),
];

/// What is wrong with the web addresses in [text], if anything.
String? addressProblem(String text) {
  final addresses = addressesIn(text);
  if (addresses.isEmpty) return 'Enter the address of a picture';
  final valid = addresses.every((address) {
    final url = Uri.tryParse(address);
    return url != null &&
        (url.isScheme('http') || url.isScheme('https')) &&
        url.host.isNotEmpty;
  });
  return valid ? null : 'Each line must be an http:// or https:// address';
}

/// What the frame has set goes before the server's own, older setting, as in
/// the server's image.go.
String? _aroundIn(Map<String, dynamic> json) {
  var own = const <String, dynamic>{};
  try {
    final kept = jsonDecode(json['device_processing_settings'] as String);
    if (kept is Map<String, dynamic>) own = kept;
  } catch (_) {
    // None yet, or an older server
  }
  String? named(Object? a, Object? b) =>
      [a, b].whereType<String>().where((name) => name.isNotEmpty).firstOrNull;
  if (named(own['scaleMode'], json['display_mode']) != 'fit') return null;
  return named(own['backgroundColor'], json['background_color']) ?? 'white';
}

/// A frame as a PhotoFrame server lists it.
class ServerFrame {
  const ServerFrame({
    required this.id,
    required this.name,
    required this.host,
    this.frameId = '',
    this.canWake = false,
    this.source = '',
    this.connection,
    this.order = 'random',
    this.bindings = const [],
    this.pictureAt,
    this.photoAt = '',
    this.prompt = noPrompt,
    this.addresses,
    this.style = const PictureStyle(),
    this.page,
    this.pageSetups = const [],
    this.hasPages = false,
    this.around,
    this.width = 0,
    this.height = 0,
    this.orientation = '',
    this.board = '',
    this.displayType = '',
    this.firmware = '',
    this.online,
    this.battery,
    this.seenAt,
    this.statusUrlFilled,
    this.hasPassword = false,
    this.refused = false,
  });

  /// The server's own number for it
  final int id;
  final String name;
  final String host;

  /// The frame's own ID. Empty on older servers, and until the server has
  /// learned it.
  final String frameId;

  /// Whether the server knows a radio that wakes it
  final bool canWake;

  /// The photo source of its schedules without one of their own
  final String source;

  /// Null: every account of [source]
  final int? connection;
  final String order;

  /// The schedules with their own photo source on this server
  final List<ServerBinding> bindings;

  /// When the server last sent it a picture. Null if it kept none, as older
  /// servers do.
  final DateTime? pictureAt;

  /// The same for the photo it was made from, as the server writes it. Empty
  /// if it kept none.
  final String photoAt;

  /// What the server makes with AI for a schedule without its own
  final FramePrompt prompt;

  /// On the web, of the pictures for a schedule without its own. Null if the
  /// server is too old for that.
  final List<String>? addresses;

  /// How the server lays out its pictures
  final PictureStyle style;

  /// The page it shows, for a schedule without its own source
  final int? page;

  /// What it has on each page it showed so far
  final List<PageSetup> pageSetups;

  /// Whether the server is new enough for pages
  final bool hasPages;

  /// The color around a photo it shows whole. Null: it fills the panel.
  final String? around;

  /// Of its panel, 0 if not known yet
  final int width;
  final int height;
  final String orientation;

  final String board;

  /// The kind of panel, as the frame calls it
  final String displayType;
  final String firmware;

  /// Whether it told the server that it is up. Null if it doesn't report that
  final bool? online;

  /// As it last told the server. Null if it never did or has none
  final FrameBattery? battery;

  /// When the frame last sent a request, which tells its [firmware] too
  final DateTime? seenAt;

  /// Whether the frame was ever given the server's status update URL. Null on
  /// servers that don't say
  final bool? statusUrlFilled;

  /// Whether the server knows a password for it, and whether the frame refused
  /// what it has
  final bool hasPassword;
  final bool refused;

  /// Whether it shows a page of widgets, always or for a schedule
  bool get showsPage =>
      source == 'page' || bindings.any((b) => b.source == 'page');

  /// Whether it hangs upright
  bool get portrait =>
      orientation.isEmpty ? height > width : orientation == 'portrait';

  /// Of a picture on it, as it hangs
  double get aspectRatio {
    if (width <= 0 || height <= 0) return portrait ? 3 / 5 : 5 / 3;
    final long = width > height ? width : height;
    final short = width > height ? height : width;
    return portrait ? short / long : long / short;
  }

  /// Whether two photos go together on a schedule with [binding]. Null on a
  /// server that only has that for the whole frame: it came with pages.
  bool? collageOf(ServerBinding? binding) =>
      hasPages ? binding?.collage ?? style.collage : null;

  /// Whether the setting of the whole frame says so for some photos: of the
  /// frame's own source, or any on a server that has no other
  bool get hasCollage =>
      !hasPages ||
      !const {
        '',
        'page',
        'url_proxy',
        'ai_generation',
        'fractal',
        'dla',
      }.contains(source);

  /// As the app would save it
  Device get asDevice {
    final at = RegExp(r'^([^:]+):(\d+)$').firstMatch(host);
    return Device(
      name: name.isEmpty ? host : name,
      host: at?.group(1) ?? host,
      port: int.tryParse(at?.group(2) ?? '') ?? 80,
      id: frameId,
    );
  }

  factory ServerFrame.fromJson(Map<String, dynamic> json) => ServerFrame(
    id: (json['id'] as num).toInt(),
    name: json['name'] as String? ?? '',
    host: json['host'] as String? ?? '',
    frameId: json['frame_id'] as String? ?? '',
    canWake: json['bt_wake_ready'] == true,
    source: json['source'] as String? ?? '',
    connection: (json['image_connection_id'] as num?)?.toInt(),
    order: switch (json['rotation_order']) {
      final String order when order.isNotEmpty => order,
      _ => 'random',
    },
    bindings: [
      for (final b in json['schedule_bindings'] as List? ?? const [])
        ServerBinding.fromJson(b as Map<String, dynamic>),
    ],
    pictureAt: _toTheSecond(json['picture_at']),
    photoAt: json['photo_at'] as String? ?? '',
    prompt: _promptIn(json),
    addresses: _addressesOf(json),
    style: PictureStyle.fromJson(json),
    page: (json['page_id'] as num?)?.toInt(),
    pageSetups: [
      for (final s in json['page_setups'] as List? ?? const [])
        pageSetupFrom(s as Map<String, dynamic>),
    ],
    hasPages: json.containsKey('page_id'),
    around: _aroundIn(json),
    width: (json['width'] as num?)?.toInt() ?? 0,
    height: (json['height'] as num?)?.toInt() ?? 0,
    orientation: json['orientation'] as String? ?? '',
    board: json['board_name'] as String? ?? '',
    displayType: json['display_type'] as String? ?? '',
    firmware: json['firmware_version'] as String? ?? '',
    online: json['online'] as bool?,
    battery: switch ((
      json['battery_level'],
      DateTime.tryParse('${json['battery_reported_at']}'),
    )) {
      (final num level, final at?) => FrameBattery.of(level.toInt(), false, at),
      _ => null,
    },
    // Servers before 2.1 only say when it told its battery
    seenAt:
        DateTime.tryParse('${json['seen_at']}') ??
        DateTime.tryParse('${json['battery_reported_at']}'),
    statusUrlFilled: json['status_url_filled'] as bool?,
    hasPassword: json['http_password_set'] == true,
    refused: json['auth_failed_at'] != null,
  );
}

/// As precise as a file's time, which the picture is kept with: a finer one
/// would always seem newer.
DateTime? _toTheSecond(Object? json) {
  final at = json is String ? DateTime.tryParse(json) : null;
  return at?.subtract(
    Duration(milliseconds: at.millisecond, microseconds: at.microsecond),
  );
}

/// Where one of a frame's schedules gets its photos on the server.
class ServerBinding {
  const ServerBinding({
    required this.schedule,
    required this.source,
    this.connection,
    this.order = 'random',
    this.collage,
    this.prompt,
    this.addresses,
    this.page,
    this.spots,
  });

  final String schedule;
  final String source;

  /// Null: every account of [source]
  final int? connection;
  final String order;

  /// Whether two photos go together. Null: as set for the frame
  final bool? collage;

  /// What the server makes for it with AI. Null or without a text: as set for
  /// the frame.
  final FramePrompt? prompt;

  /// Its own web addresses. Null or empty: as set for the frame.
  final List<String>? addresses;

  /// The page it shows, and what it has there. Null: as the server has it
  final int? page;
  final Spots? spots;

  factory ServerBinding.fromJson(Map<String, dynamic> json) => ServerBinding(
    schedule: json['schedule_id'] as String? ?? '',
    source: json['source'] as String? ?? '',
    connection: (json['image_connection_id'] as num?)?.toInt(),
    order: json['rotation_order'] as String? ?? 'random',
    collage: json['collage'] as bool?,
    prompt: _promptIn(json),
    addresses: _addressesOf(json),
    page: (json['page_id'] as num?)?.toInt(),
  );
}

/// An account the server gets photos from.
class ServerConnection {
  const ServerConnection({
    required this.id,
    required this.source,
    required this.name,
    this.enabled = true,
    this.connected = false,
    this.config = const {},
  });

  final int id;
  final String source;
  final String name;

  final bool enabled;

  /// Whether the server can get at it, as far as it knows
  final bool connected;

  /// Its settings by the server's own names; secrets only as `has_…`
  final Map<String, dynamic> config;

  factory ServerConnection.fromJson(Map<String, dynamic> json) =>
      ServerConnection(
        id: (json['id'] as num).toInt(),
        source: json['source'] as String? ?? '',
        name: json['name'] as String? ?? '',
        enabled: json['enabled'] != false,
        connected: json['connected'] == true,
        config: json['config'] as Map<String, dynamic>? ?? const {},
      );
}

/// An album on the server: one of its own gallery's, or one synced from a
/// photo source.
class ServerAlbum {
  const ServerAlbum({
    required this.id,
    required this.name,
    required this.source,
    this.connection = '',
    this.connectionId,
    this.count = 0,
    this.synced = false,
    this.newest,
    this.remote = '',
  });

  final int id;
  final String name;
  final String source;

  /// Its ID at the photo source
  final String remote;

  /// The date of its latest photo. Null if it has none, or the server is too
  /// old to say.
  final DateTime? newest;

  /// The name of the account it is synced from
  final String connection;
  final int? connectionId;
  final int count;
  final bool synced;

  /// Photos can be uploaded to, moved to and deleted from these only.
  bool get isGallery => source == ServerPhoto.gallerySource;

  factory ServerAlbum.fromJson(Map<String, dynamic> json) => ServerAlbum(
    id: (json['id'] as num).toInt(),
    name: json['name'] as String? ?? '',
    source: json['source'] as String? ?? '',
    connection: json['connection_name'] as String? ?? '',
    connectionId: (json['connection_id'] as num?)?.toInt(),
    count: (json['asset_count'] as num?)?.toInt() ?? 0,
    synced: json['sync_enabled'] == true,
    newest: DateTime.tryParse(json['newest_photo_at'] as String? ?? ''),
    remote: json['external_id'] as String? ?? '',
  );

  /// The one with the latest photo first, then by name
  static int newestFirst(ServerAlbum a, ServerAlbum b) {
    final none = DateTime(0);
    final order = (b.newest ?? none).compareTo(a.newest ?? none);
    return order != 0
        ? order
        : a.name.toLowerCase().compareTo(b.name.toLowerCase());
  }
}

class ServerPhoto {
  const ServerPhoto({
    required this.id,
    required this.source,
    required this.date,
    this.caption = '',
  });

  /// Photos uploaded to the server itself
  static const gallerySource = 'gallery';

  final int id;
  final String source;

  /// When it was taken, or added if that is unknown
  final DateTime date;

  final String caption;

  bool get isGallery => source == gallerySource;

  factory ServerPhoto.fromJson(Map<String, dynamic> json) => ServerPhoto(
    id: (json['id'] as num).toInt(),
    source: json['source'] as String? ?? '',
    date:
        DateTime.tryParse(
          (json['photo_taken_at'] ?? json['created_at']) as String? ?? '',
        ) ??
        DateTime(0),
    caption: json['caption'] as String? ?? '',
  );
}

String _plainHost(String host) =>
    host.toLowerCase().replaceFirst(RegExp(r':80$'), '');

/// Which of the server's [frames] is the one with [frameId], or at [host] if
/// either side doesn't know the ID. An address can move to another frame, so
/// it never overrules two known IDs. [name], if given, is tried last. With
/// [number], the server's own for the frame, nothing else counts.
ServerFrame? matchServerFrame(
  List<ServerFrame> frames, {
  required String frameId,
  required String host,
  String name = '',
  int? number,
}) {
  if (number != null) return frames.where((f) => f.id == number).firstOrNull;
  if (frameId.isNotEmpty) {
    final same = frames.where((f) => f.frameId == frameId).firstOrNull;
    if (same != null) return same;
  }
  final here = frames.where(
    (f) =>
        f.host.isNotEmpty &&
        _plainHost(f.host) == _plainHost(host) &&
        (f.frameId.isEmpty || frameId.isEmpty),
  );
  if (here.isNotEmpty || name.isEmpty) {
    return here.length == 1 ? here.first : null;
  }
  final named = frames.where((f) => f.name == name);
  return named.length == 1 && (named.first.frameId.isEmpty || frameId.isEmpty)
      ? named.first
      : null;
}

/// Which of the server's [frames] is [device], one of [all] in the app.
/// [wakeId] is the frame its saved way to wake it is for.
ServerFrame? serverFrameOf(
  List<ServerFrame> frames,
  Device device, {
  required List<Device> all,
  String? wakeId,
}) => device.isHotspot
    ? null
    : matchServerFrame(
        frames,
        frameId: device.id.isEmpty ? wakeId ?? '' : device.id,
        host: device.address,
        name: all.where((d) => d.name == device.name).length == 1
            ? device.name
            : '',
      );

/// The address of a server as typed, or null if it isn't one. A bare host
/// gets the server's usual port.
Uri? parseServerAddress(String typed) {
  var text = typed.trim();
  final bare = !text.contains('://');
  if (bare) text = 'http://$text';
  final uri = Uri.tryParse(text);
  if (uri == null ||
      !(uri.scheme == 'http' || uri.scheme == 'https') ||
      uri.host.isEmpty ||
      uri.host.contains(' ') ||
      uri.host.contains('%') ||
      uri.userInfo.isNotEmpty) {
    return null;
  }
  return Uri(
    scheme: uri.scheme,
    host: uri.host,
    port: uri.hasPort
        ? uri.port
        : bare
        ? 9607
        : null,
    path: uri.path.replaceFirst(RegExp(r'/+$'), ''),
  );
}

/// How the server lays out the pictures of a frame.
class PictureStyle {
  const PictureStyle({
    this.collage = false,
    this.date = false,
    this.photoDate = false,
    this.dateFormat = '',
    this.weather = false,
    this.latitude = 0,
    this.longitude = 0,
    this.events = false,
    this.calendarAccount,
    this.calendar = '',
    this.maxEvents = 0,
    this.layout = overlay,
  });

  static const overlay = 'photo_overlay';
  static const infoStrip = 'photo_info';
  static const sidePanel = 'side_panel';

  /// Two photos of the other orientation side by side
  final bool collage;
  final bool date;
  final bool photoDate;

  /// As Go writes one; empty for the server's own
  final String dateFormat;
  final bool weather;
  final double latitude;
  final double longitude;

  /// Of a Google calendar
  final bool events;

  /// The account it is of. Null: the first one
  final int? calendarAccount;
  final String calendar;

  /// 0: as many as the layout has room for
  final int maxEvents;
  final String layout;

  /// The server shows no weather for 0, 0
  bool get hasPlace => latitude != 0 && longitude != 0;

  /// Whether anything is written on the pictures, which a layout is for
  bool get hasInfo => date || photoDate || weather || events;

  factory PictureStyle.fromJson(Map<String, dynamic> json) => PictureStyle(
    collage: json['enable_collage'] == true,
    date: json['show_date'] == true,
    photoDate: json['show_photo_date'] == true,
    dateFormat: json['date_format'] as String? ?? '',
    weather: json['show_weather'] == true,
    latitude: (json['weather_lat'] as num?)?.toDouble() ?? 0,
    longitude: (json['weather_lon'] as num?)?.toDouble() ?? 0,
    events: json['show_calendar'] == true,
    calendarAccount: (json['calendar_connection_id'] as num?)?.toInt(),
    calendar: json['calendar_id'] as String? ?? '',
    maxEvents: (json['max_calendar_events'] as num?)?.toInt() ?? 0,
    layout: switch (json['layout']) {
      final String layout when layout.isNotEmpty => layout,
      _ => overlay,
    },
  );

  /// This with [changes], of the server's own keys.
  PictureStyle changed(Map<String, Object?> changes) => PictureStyle.fromJson({
    'enable_collage': collage,
    'show_date': date,
    'show_photo_date': photoDate,
    'date_format': dateFormat,
    'show_weather': weather,
    'weather_lat': latitude,
    'weather_lon': longitude,
    'show_calendar': events,
    'calendar_connection_id': calendarAccount,
    'calendar_id': calendar,
    'max_calendar_events': maxEvents,
    'layout': layout,
    ...changes,
  });
}

/// A calendar of a Google account the server is signed in to.
typedef ServerCalendar = ({String id, String name, bool primary});

/// Somewhere to show the weather of.
typedef WeatherPlace = ({
  String name,
  String region,
  String country,
  double latitude,
  double longitude,
});

/// An album at a photo source, which the server may copy or not.
typedef RemoteAlbum = ({String id, String name, int? count, String note});

/// What a photo source has besides albums, by the ID the server gives it
const everyPhoto = '__all__', favorites = '__favorites__';
const memories = '__memories__';

/// What frames may fetch pictures from the server with. [frame] is the
/// server's number for the one it is meant for, if any.
typedef ServerToken = ({
  int id,
  String name,
  int? frame,
  DateTime? since,

  /// What an AI agent may do with it, null for one of a frame
  AgentAccess? agent,
});

/// What the token of an AI agent is for, by the server's name for it.
enum AgentAccess {
  pages('AI agent, for pages'),
  frames('AI agent, for pages and frames');

  const AgentAccess(this.label);

  final String label;
}

/// Someone signed in to the server.
typedef ServerSession = ({
  int id,
  String agent,
  String ip,
  DateTime? since,
  bool ours,
});
