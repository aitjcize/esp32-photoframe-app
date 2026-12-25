import 'dart:io';

import 'package:esp32_photoframe_app/services/epaper/panel.dart';
import 'package:esp32_photoframe_app/services/photo_upload.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;

import 'support/fake_frame.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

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

  test('cover keeps the face in view', () async {
    final portrait = File('test/fixtures/portrait.jpg').readAsBytesSync();
    final photo = await makePhoto(
      portrait,
      panel: Panel(width: 100, height: 60),
      settings: FakeFrame.defaultProcessing,
      nativeWidth: 100,
      nativeHeight: 60,
    );
    final made = img.decodeJpg(photo.thumbnail)!;

    // The photo as wide as the panel, 110 high
    final whole = img.copyResize(
      img.decodeJpg(portrait)!,
      width: 100,
      height: 110,
      interpolation: img.Interpolation.average,
    );
    double apart(int top) {
      var sum = 0.0;
      for (final p in made) {
        sum += (p.g - whole.getPixel(p.x, p.y + top).g).abs();
      }
      return sum / (made.width * made.height);
    }

    // 50 rows are cut off, none of them above the head
    expect(apart(0), lessThan(12));
    expect(apart(25), greaterThan(20));
  });
}
