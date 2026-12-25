import 'package:flutter_cache_manager/flutter_cache_manager.dart';
import 'package:flutter_test/flutter_test.dart';

/// The cache behind every CachedNetworkImage in a widget test. It records
/// what was asked for and fails each load, so the image widgets settle on
/// their error placeholder instead of spinning forever on a cache that has
/// no file system or database under it.
class FakeImageCache extends Fake implements BaseCacheManager {
  /// URL and headers of each load, in order.
  final List<(String, Map<String, String>?)> loads = [];
  final List<String> removed = [];

  @override
  Stream<FileResponse> getFileStream(
    String url, {
    String? key,
    Map<String, String>? headers,
    bool withProgress = false,
  }) {
    loads.add((url, headers));
    return Stream.error(HttpExceptionWithStatus(404, 'no images in tests'));
  }

  @override
  Future<void> removeFile(String key) async => removed.add(key);
}
