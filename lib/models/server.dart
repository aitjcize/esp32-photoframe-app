/// What pictures to make with AI: the service, its model and a description.
typedef FramePrompt = ({String maker, String model, String text});

const FramePrompt noPrompt = (maker: '', model: '', text: '');

FramePrompt _promptIn(Map<String, dynamic> json) => (
  maker: json['ai_provider'] as String? ?? '',
  model: json['ai_model'] as String? ?? '',
  text: json['ai_prompt'] as String? ?? '',
);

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
    this.prompt = noPrompt,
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

  /// What the server makes with AI for a schedule without its own
  final FramePrompt prompt;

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
    prompt: _promptIn(json),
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
    this.prompt,
  });

  final String schedule;
  final String source;

  /// Null: every account of [source]
  final int? connection;
  final String order;

  /// What the server makes for it with AI. Null or without a text: as set for
  /// the frame.
  final FramePrompt? prompt;

  factory ServerBinding.fromJson(Map<String, dynamic> json) => ServerBinding(
    schedule: json['schedule_id'] as String? ?? '',
    source: json['source'] as String? ?? '',
    connection: (json['image_connection_id'] as num?)?.toInt(),
    order: json['rotation_order'] as String? ?? 'random',
    prompt: _promptIn(json),
  );
}

/// An account the server gets photos from.
class ServerConnection {
  const ServerConnection({
    required this.id,
    required this.source,
    required this.name,
  });

  final int id;
  final String source;
  final String name;

  factory ServerConnection.fromJson(Map<String, dynamic> json) =>
      ServerConnection(
        id: (json['id'] as num).toInt(),
        source: json['source'] as String? ?? '',
        name: json['name'] as String? ?? '',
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
  });

  final int id;
  final String name;
  final String source;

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
