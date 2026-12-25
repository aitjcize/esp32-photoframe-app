import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:path_provider/path_provider.dart';

import '../models/device.dart';

/// What each saved frame showed when the app last saw it, so that the list
/// has a picture of a frame that sleeps. In the cache folder: the phone may
/// drop them, and they stay out of its backups.
class FramePictures {
  @visibleForTesting
  static Future<Directory> Function() cacheDirectory =
      getApplicationCacheDirectory;

  /// How long a frame may still answer with its last picture after it was sent
  /// the next: until its panel is drawn. What it answers may be this old.
  static const drawing = Duration(minutes: 2);

  static Future<File> _file(Device device) async {
    final name = base64Url.encode(
      utf8.encode('${device.onlineKey}:${device.port}'),
    );
    return File('${(await cacheDirectory()).path}/frame_pictures/$name');
  }

  /// The picture kept for [device], and from when it is.
  static Future<({Uint8List picture, DateTime at})?> load(Device device) async {
    try {
      final file = await _file(device);
      if (!await file.exists()) return null;
      return (picture: await file.readAsBytes(), at: await file.lastModified());
    } catch (e) {
      debugPrint('Frame picture: $e');
      return null;
    }
  }

  static Future<void> save(
    Device device,
    Uint8List picture, {
    required DateTime at,
  }) async {
    try {
      final file = await _file(device);
      await file.parent.create(recursive: true);
      await file.writeAsBytes(picture);
      await file.setLastModified(at);
    } catch (e) {
      debugPrint('Frame picture: $e');
    }
  }

  static Future<void> remove(Device device) async {
    try {
      final file = await _file(device);
      if (await file.exists()) await file.delete();
    } catch (e) {
      debugPrint('Frame picture: $e');
    }
  }
}
