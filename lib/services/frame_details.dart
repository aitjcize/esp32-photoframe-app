import 'package:shared_preferences/shared_preferences.dart';

/// What the list of frames says of each, besides its name and whether it is
/// up. Everything until turned off in the app's settings.
enum FrameDetail {
  battery('list_shows_battery'),
  firmware('list_shows_firmware');

  const FrameDetail(this._key);
  final String _key;

  static Future<Set<FrameDetail>> shown() async {
    final prefs = await SharedPreferences.getInstance();
    return {
      for (final detail in values)
        if (prefs.getBool(detail._key) ?? true) detail,
    };
  }

  Future<void> show(bool shown) async =>
      (await SharedPreferences.getInstance()).setBool(_key, shown);
}
