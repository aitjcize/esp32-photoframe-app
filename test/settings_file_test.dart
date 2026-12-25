import 'package:esp32_photoframe_app/services/settings_file.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('what a frame reports otherwise was not taken', () {
    expect(
      SettingsFile.notTaken(
        {
          'auto_rotate': 'yes',
          'rotate_cron': ['0 8 *'],
          'low_battery_threshold': 10,
          'http_auth_enabled': true,
          'last_fetch_error': 'old',
          'ca_cert_set': true,
          'not_a_setting': 1,
        },
        {
          'auto_rotate': true,
          'rotate_cron': ['0 9 *'],
          'low_battery_threshold': 10.0,
          'http_auth_enabled': false,
          'last_fetch_error': '',
          'ca_cert_set': false,
        },
      ),
      ['auto_rotate', 'rotate_cron'],
    );
  });

  test("a schedule's kept secret or new number is no difference", () {
    Map<String, dynamic> schedules(List<Map<String, dynamic>> s) => {
      'rotate_schedules': s,
    };
    final now = schedules([
      {'id': '2', 'url': 'http://a/', 'access_token': 'kept'},
    ]);
    List<String> notTaken(List<Map<String, dynamic>> sent) =>
        SettingsFile.notTaken(schedules(sent), now);
    expect(
      notTaken([
        {'id': '1', 'url': 'http://a/'},
      ]),
      isEmpty,
    );
    expect(
      notTaken([
        {'id': '1', 'url': 'http://b/'},
      ]),
      ['rotate_schedules'],
    );
    expect(notTaken([]), ['rotate_schedules']);
  });
}
