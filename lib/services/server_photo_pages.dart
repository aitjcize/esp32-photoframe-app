import 'dart:collection';

import '../models/server.dart';
import 'server_client.dart';

/// The photos of a source on the server, or of some of its [albums], page by
/// page and each once. The server lists one album at a time, so those of
/// several are merged here, newest first as it has them.
class ServerPhotoPages {
  ServerPhotoPages({
    this.source = '',
    this.connection,
    Iterable<int> albums = const [],
  }) : _lists = [
         if (albums.isEmpty) _List(null),
         for (final album in albums) _List(album),
       ];

  final String source;
  final int? connection;
  final List<_List> _lists;
  final _known = <int>{};

  /// How many there are, as last told. Null for several albums, which can
  /// share some.
  int? get total => _lists.length == 1 ? _lists.single.total : null;

  bool get more => _lists.any((l) => !l.ended || l.ready.isNotEmpty);

  /// The next [count], fewer only at the end or when the server fails after
  /// the first ones.
  Future<List<ServerPhoto>> next(ServerClient client, {int count = 60}) async {
    final photos = <ServerPhoto>[];
    while (photos.length < count) {
      try {
        await Future.wait([
          for (final list in _lists)
            if (list.ready.isEmpty && !list.ended) _read(client, list, count),
        ]);
      } catch (_) {
        if (photos.isEmpty) rethrow;
        break;
      }
      final ready = _lists.where((l) => l.ready.isNotEmpty);
      if (ready.isEmpty) break;
      final newest = ready.reduce(
        (a, b) => b.ready.first.date.isAfter(a.ready.first.date) ? b : a,
      );
      final photo = newest.ready.removeFirst();
      // Photos added meanwhile shift the pages, and albums can share some
      if (_known.add(photo.id)) photos.add(photo);
    }
    return photos;
  }

  Future<void> _read(ServerClient client, _List list, int count) async {
    final page = await client.photos(
      album: list.album,
      source: source,
      connection: connection,
      offset: list.offset,
      limit: count,
    );
    list
      ..ready.addAll(page.photos)
      ..offset += page.photos.length
      ..total = page.total
      ..ended = page.photos.isEmpty || list.offset >= page.total;
  }
}

class _List {
  _List(this.album);

  /// Null: every photo of the source
  final int? album;
  final ready = Queue<ServerPhoto>();
  int offset = 0;
  bool ended = false;
  int? total;
}
