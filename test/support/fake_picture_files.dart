import 'dart:io';

import 'package:esp32_photoframe_app/services/frame_pictures.dart';
import 'package:file/memory.dart';

/// Keeps [FramePictures] in memory: real file access never ends under a
/// widget test's fake clock.
void useMemoryForFramePictures() {
  final files = MemoryFileSystem();
  FramePictures.cacheDirectory = () async => Directory('/cache');
  IOOverrides.global = _PictureFiles(files);
}

final class _PictureFiles extends IOOverrides {
  _PictureFiles(this._memory);

  final MemoryFileSystem _memory;

  @override
  File createFile(String path) =>
      path.startsWith('/cache/') ? _memory.file(path) : super.createFile(path);

  @override
  Directory createDirectory(String path) => path.startsWith('/cache')
      ? _memory.directory(path)
      : super.createDirectory(path);
}
