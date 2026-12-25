import 'package:esp32_photoframe_app/services/data_size.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('sizes are short, in the unit that fits', () {
    const mb = 1024 * 1024;
    expect(dataSize(0), '0 bytes');
    expect(dataSize(1536), '1.5 KB');
    expect(dataSize(4 * mb), '4 MB');
    expect(dataSize(512 * mb), '512 MB');
    expect(dataSize(1000 * mb), '1 GB');
    expect(dataSize((29.7 * 1024 * mb).round()), '29.7 GB');
  });
}
