import 'package:esp32_photoframe_app/services/photo_upload.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('photos of one name get names of their own', () {
    final at = DateTime.fromMillisecondsSinceEpoch(1796957956123);
    final name = albumName('IMG_1.jpg', at);
    expect(name, matches(RegExp(r'^[0-9a-f]{8}[0-9a-z]{4}$')));
    expect(albumName('IMG_1.jpg', at), name);
    expect(albumName('IMG_2.jpg', at), isNot(name));
    expect(
      albumName('IMG_1.jpg', at.add(const Duration(milliseconds: 1))),
      isNot(name),
    );
  });
}
