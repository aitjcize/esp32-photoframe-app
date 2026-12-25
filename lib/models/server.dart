/// A frame as a PhotoFrame server lists it.
class ServerFrame {
  const ServerFrame({
    required this.id,
    required this.name,
    required this.host,
    this.frameId = '',
    this.canWake = false,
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

  factory ServerFrame.fromJson(Map<String, dynamic> json) => ServerFrame(
    id: (json['id'] as num).toInt(),
    name: json['name'] as String? ?? '',
    host: json['host'] as String? ?? '',
    frameId: json['frame_id'] as String? ?? '',
    canWake: json['bt_wake_ready'] == true,
  );
}

String _plainHost(String host) =>
    host.toLowerCase().replaceFirst(RegExp(r':80$'), '');

/// Which of the server's [frames] is the one with [frameId], or at [host] if
/// either side doesn't know the ID. An address can move to another frame, so
/// it never overrules two known IDs.
ServerFrame? matchServerFrame(
  List<ServerFrame> frames, {
  required String frameId,
  required String host,
}) {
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
  return here.length == 1 ? here.first : null;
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
