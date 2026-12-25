import 'package:esp32_photoframe_app/services/go_date.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('writes dates as the server does', () {
    final date = DateTime(2026, 8, 5);
    expect(
      [for (final f in dateFormats) todayIn(f, date)],
      [
        'Wed, Aug 05',
        'Wednesday, August 05, 2026',
        '05/08/2026',
        '08/05/2026',
        '05.08.2026',
        '05-08-2026',
        '2026-08-05',
        '2026.08.05',
      ],
    );
    // A photo's needs a year
    expect(photoDateIn('', date), 'Aug 05, 2026');
    expect(photoDateIn('02/01/2006', date), '05/08/2026');
  });
}
