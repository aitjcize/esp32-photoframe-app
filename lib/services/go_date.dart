const _months = [
  'January', 'February', 'March', 'April', 'May', 'June', 'July', //
  'August', 'September', 'October', 'November', 'December',
];
const _days = [
  'Monday', 'Tuesday', 'Wednesday', 'Thursday', 'Friday', 'Saturday', //
  'Sunday',
];

final _parts = RegExp('Monday|Mon|January|Jan|2006|01|02');

/// [date] in a [format] as the PhotoFrame server takes them: it is how the 2nd
/// of January 2006 would be written.
String goDate(String format, DateTime date) =>
    format.replaceAllMapped(_parts, (part) {
      final month = _months[date.month - 1], day = _days[date.weekday - 1];
      return switch (part[0]) {
        'Monday' => day,
        'Mon' => day.substring(0, 3),
        'January' => month,
        'Jan' => month.substring(0, 3),
        '2006' => '${date.year}'.padLeft(4, '0'),
        '01' => '${date.month}'.padLeft(2, '0'),
        _ => '${date.day}'.padLeft(2, '0'),
      };
    });

/// The formats the server offers. Empty is its own.
const dateFormats = [
  '',
  'Monday, January 02, 2006',
  '02/01/2006',
  '01/02/2006',
  '02.01.2006',
  '02-01-2006',
  '2006-01-02',
  '2006.01.02',
];

/// Today's date in the server's own format, and a photo's, which needs a year.
const _today = 'Mon, Jan 02', _photo = 'Jan 02, 2006';

String todayIn(String format, DateTime date) =>
    goDate(format.isEmpty ? _today : format, date);
String photoDateIn(String format, DateTime date) =>
    goDate(format.isEmpty ? _photo : format, date);
