import 'dart:typed_data';

import 'package:image_picker_platform_interface/image_picker_platform_interface.dart';
import 'package:plugin_platform_interface/plugin_platform_interface.dart';

/// The phone's camera and photo library: hands back [picked] (null when the
/// user cancels) and records which source was asked for.
class FakeImagePicker extends ImagePickerPlatform
    with MockPlatformInterfaceMixin {
  FakeImagePicker(this.picked, {this.name = 'photo.png'});

  Uint8List? picked;
  final String name;
  final List<ImageSource> sources = [];

  @override
  Future<XFile?> getImageFromSource({
    required ImageSource source,
    ImagePickerOptions options = const ImagePickerOptions(),
  }) async {
    sources.add(source);
    final bytes = picked;
    return bytes == null
        ? null
        // The name comes from the path; the bytes stay in memory.
        : XFile.fromData(bytes, name: name, path: name);
  }

  /// What picking several at once hands back
  List<XFile> several = [];

  @override
  Future<List<XFile>> getMultiImageWithOptions({
    MultiImagePickerOptions options = const MultiImagePickerOptions(),
  }) async => several;
}
