// Cron schedule helpers shared by the rotation-schedule editor.
//
// Mirrors the firmware engine (esp32-photoframe main/cron.{c,h}): simplified
// 3-field expressions "minute hour day-of-week", with *, a, a-b, */n, a-b/n and
// comma lists; day-of-week 0/7 = Sunday. Ported from the device webapp's
// cron.js (kept in sync).

import 'dart:math';

import '../models/page.dart';
import '../models/server.dart';

class CronRule {
  final Set<int> minute;
  final Set<int> hour;
  final Set<int> dow;

  CronRule(this.minute, this.hour, this.dow);
}

const _ranges = [
  [0, 59], // minute
  [0, 23], // hour
  [0, 7], // day of week (0 and 7 both mean Sunday, as in Vixie cron)
];

// A range may only follow a number, never '*' (the firmware rejects "*-5").
final _termRe = RegExp(r'^(?:\*|(\d+)(?:-(\d+))?)(?:/(\d+))?$');

Set<int>? _parseField(String field, int lo, int hi, bool isDow) {
  // The firmware caps each field at 31 chars (cron.c fields[3][32]).
  if (field.isEmpty || field.length > 31) return null;
  final out = <int>{};
  for (final term in field.split(',')) {
    final m = _termRe.firstMatch(term);
    if (m == null) return null;
    int start;
    int end;
    var step = 1;
    if (m.group(1) == null) {
      // '*'
      start = lo;
      end = hi;
    } else {
      start = int.parse(m.group(1)!);
      end = m.group(2) != null ? int.parse(m.group(2)!) : start;
      if (m.group(2) == null && m.group(3) != null) end = hi;
    }
    if (m.group(3) != null) {
      step = int.parse(m.group(3)!);
      if (step <= 0) return null;
    }
    if (start < lo || end > hi || start > end) return null;
    for (var v = start; v <= end; v += step) {
      out.add(v);
    }
  }
  // Day-of-week: 7 is an alias for Sunday (Vixie semantics), valid anywhere
  // including range ends, so "5-7" = Fri-Sun and "0-7" = every day.
  if (isDow && out.remove(7)) out.add(0);
  return out;
}

CronRule? parseCron(String expr) {
  // The firmware rejects rules of 64+ chars (CRON_RULE_MAX_LEN) and splits
  // fields only on spaces/tabs.
  if (expr.length >= 64) return null;
  final fields = expr
      .replaceAll(RegExp(r'^[ \t]+|[ \t]+$'), '')
      .split(RegExp(r'[ \t]+'));
  if (fields.length != 3) return null;
  final sets = <Set<int>>[];
  for (var i = 0; i < 3; i++) {
    final s = _parseField(fields[i], _ranges[i][0], _ranges[i][1], i == 2);
    if (s == null) return null;
    sets.add(s);
  }
  return CronRule(sets[0], sets[1], sets[2]);
}

bool isValidCron(String expr) => parseCron(expr) != null;

bool _matches(CronRule r, DateTime d) {
  if (!r.minute.contains(d.minute)) return false;
  if (!r.hour.contains(d.hour)) return false;
  // DateTime.weekday: Mon=1..Sun=7; cron dow: Sun=0..Sat=6.
  return r.dow.contains(d.weekday % 7);
}

class QuietHours {
  final bool enabled;
  final int start; // minutes since midnight
  final int end;
  const QuietHours(this.enabled, this.start, this.end);
}

bool _inQuiet(DateTime d, QuietHours? sleep) {
  if (sleep == null || !sleep.enabled) return false;
  final cur = d.hour * 60 + d.minute;
  if (sleep.start > sleep.end) return cur >= sleep.start || cur < sleep.end;
  return cur >= sleep.start && cur < sleep.end;
}

const _horizonMin = 8 * 24 * 60;

/// Next [count] rotation times from [from], across all cron [exprs], applying an
/// optional quiet-hours mask. Mirrors the firmware scan (minute granularity,
/// <60s drift guard).
List<DateTime> nextRuns(
  List<String> exprs, {
  DateTime? from,
  int count = 5,
  QuietHours? sleep,
}) => [
  for (final run in nextRunsByRule(
    exprs,
    from: from,
    count: count,
    sleep: sleep,
  ))
    run.at,
];

/// [nextRuns], each with the index of its rule: the first that has the minute,
/// as on the frame.
List<({DateTime at, int rule})> nextRunsByRule(
  List<String> exprs, {
  DateTime? from,
  int count = 5,
  QuietHours? sleep,
}) {
  final rules = exprs.map(parseCron).toList();
  if (rules.nonNulls.isEmpty) return [];
  final base = from ?? DateTime.now();
  final t0 = base.millisecondsSinceEpoch;
  final startMs = ((t0 + 1) / 60000).ceil() * 60000;
  final runs = <({DateTime at, int rule})>[];
  for (var i = 0; i < _horizonMin && runs.length < count; i++) {
    final d = DateTime.fromMillisecondsSinceEpoch(startMs + i * 60000);
    // No minimum-delay guard: rotations never run ahead of their scheduled
    // minute (the firmware scans from the next whole minute), so an imminent
    // match is a legitimate target — mirror that here.
    final rule = rules.indexWhere((r) => r != null && _matches(r, d));
    if (rule < 0 || _inQuiet(d, sleep)) continue;
    runs.add((at: d, rule: rule));
  }
  return runs;
}

/// The first minute of the week that rules of two different sources both have,
/// [keys] naming each rule's; null if there is none. The earlier rule wins it
/// on the frame.
({int first, int second, int day, int hour, int minute})? sourceConflict(
  List<String> exprs,
  List<String> keys,
) {
  final rules = exprs.map(parseCron).toList();
  for (var day = 0; day < 7; day++) {
    for (var hour = 0; hour < 24; hour++) {
      for (var minute = 0; minute < 60; minute++) {
        int? first;
        for (final (i, r) in rules.indexed) {
          if (r == null ||
              !r.dow.contains(day) ||
              !r.hour.contains(hour) ||
              !r.minute.contains(minute)) {
            continue;
          }
          first ??= i;
          if (keys[i] != keys[first]) {
            return (
              first: first,
              second: i,
              day: day,
              hour: hour,
              minute: minute,
            );
          }
        }
      }
    }
  }
  return null;
}

const dayLabels = ['Sun', 'Mon', 'Tue', 'Wed', 'Thu', 'Fri', 'Sat'];

/// One friendly rule editor. [daysMode]/[mode] compile to one or more cron
/// strings (specific-times with differing minutes split into several).
class ScheduleCard {
  String daysMode; // everyday | weekdays | weekends | custom
  Set<int> customDays; // cron dow values when daysMode == custom
  String mode; // interval | times
  int every;
  String unit; // hours | minutes
  int fromHour;
  int toHour;
  List<String> times; // "HH:MM"
  String? raw; // advanced override: a rule per line (or separated by ';')

  // A frame schedule's settings (rotate_schedules, esp32-photoframe #180);
  // unused on firmware before it
  String id;
  String source; // storage | url
  String order; // random | sequential
  String url;
  String accessToken;
  String headerKey;
  String headerValue;
  bool saveDownloaded;
  bool manageConfig; // the URL's server may change the frame's settings
  Map<String, dynamic> extra; // fields this app doesn't know, sent back as is

  /// Which photos of the PhotoFrame server it shows; null: not from there
  ServerPick? pick;

  /// Those it showed before it was turned away from the server just now
  ServerPick? lastPick;

  ScheduleCard({
    this.daysMode = 'everyday',
    Set<int>? customDays,
    this.mode = 'interval',
    this.every = 12,
    this.unit = 'hours',
    this.fromHour = 0,
    this.toHour = 23,
    List<String>? times,
    this.raw,
    this.id = '',
    this.source = 'storage',
    this.order = 'random',
    this.url = '',
    this.accessToken = '',
    this.headerKey = '',
    this.headerValue = '',
    this.saveDownloaded = false,
    this.manageConfig = false,
    Map<String, dynamic>? extra,
  }) : customDays = customDays ?? <int>{1, 2, 3, 4, 5},
       times = times ?? <String>['08:00'],
       extra = extra ?? <String, dynamic>{};

  void copySettingsFrom(ScheduleCard o) {
    source = o.source;
    order = o.order;
    url = o.url;
    accessToken = o.accessToken;
    headerKey = o.headerKey;
    headerValue = o.headerValue;
    saveDownloaded = o.saveDownloaded;
    manageConfig = o.manageConfig;
    pick = o.pick?.copy();
    lastPick = o.lastPick?.copy();
  }
}

/// The photos of the PhotoFrame server that a schedule shows.
class ServerPick {
  ServerPick(
    this.source, {
    this.order = 'random',
    this.collage,
    List<int>? albums,
    this.prompt = noPrompt,
    this.addresses,
    this.page,
    Map<int, Spots>? setups,
  }) : albums = albums ?? [],
       setups = setups ?? {};

  /// A source of the server's own ('gallery'), one account ('conn:3'), every
  /// account of a kind ('any:immich'), or '' for the frame's usual one.
  String source;
  String order; // random | oldest_first | newest_first

  /// Whether two photos go together to fill a space. Null if the server is too
  /// old to have that here.
  bool? collage;

  /// The albums chosen of every source it had, so that it can return to one.
  /// None of the present source: every photo of it.
  List<int> albums;

  /// What the server makes for it with AI
  FramePrompt prompt;

  /// The web addresses of its pictures, one on each line. Null if the server
  /// is too old for that.
  String? addresses;

  /// The page it shows, and what it has on each it showed so far
  int? page;
  Map<int, Spots> setups;

  ServerPick copy() => ServerPick(
    source,
    order: order,
    collage: collage,
    albums: [...albums],
    prompt: prompt,
    addresses: addresses,
    page: page,
    setups: {...setups},
  );

  bool sameAs(ServerPick? o) =>
      o != null &&
      source == o.source &&
      order == o.order &&
      collage == o.collage &&
      prompt == o.prompt &&
      addresses == o.addresses &&
      page == o.page &&
      sameSpots(setups[page], o.setups[page]) &&
      albums.length == o.albums.length &&
      albums.toSet().containsAll(o.albums);
}

String _daysToCron(ScheduleCard c) {
  switch (c.daysMode) {
    case 'weekdays':
      return '1-5';
    case 'weekends':
      return '0,6';
    case 'custom':
      if (c.customDays.isEmpty || c.customDays.length == 7) return '*';
      final sorted = c.customDays.toList()..sort();
      return sorted.join(',');
    default:
      return '*';
  }
}

String _hourRange(int fromHour, int toHour) {
  if (fromHour <= 0 && toHour >= 23) return '*';
  return fromHour == toHour ? '$fromHour' : '$fromHour-$toHour';
}

List<String> compileCard(ScheduleCard c) {
  // Advanced mode owns the card whenever raw is non-null — an emptied field
  // must compile to an (invalid) empty rule, not the hidden builder state.
  final raw = c.raw;
  if (raw != null) {
    final rules = raw
        .split(RegExp(r'[\n;]'))
        .map((r) => r.trim())
        .where((r) => r.isNotEmpty)
        .toList();
    return rules.isEmpty ? [''] : rules;
  }
  final dow = _daysToCron(c);

  if (c.mode == 'interval') {
    if (c.unit == 'minutes') {
      final min = c.every > 1 ? '*/${c.every}' : '*';
      return ['$min ${_hourRange(c.fromHour, c.toHour)} $dow'];
    }
    final String hr;
    if (c.fromHour <= 0 && c.toHour >= 23) {
      hr = c.every > 1 ? '*/${c.every}' : '*';
    } else {
      // Always emit an explicit "a-b/n" range with a step: a bare "8/2" means
      // "8 through 23 step 2" to cron, not the single hour 8.
      hr = '${c.fromHour}-${c.toHour}/${c.every}';
    }
    return ['0 $hr $dow'];
  }

  final byMinute = <int, List<int>>{};
  for (final t in c.times) {
    final parts = t.split(':');
    if (parts.length != 2) continue;
    final h = int.tryParse(parts[0]);
    final m = int.tryParse(parts[1]);
    if (h == null || m == null) continue;
    if (h < 0 || h > 23 || m < 0 || m > 59) continue;
    byMinute.putIfAbsent(m, () => []).add(h);
  }
  final rules = <String>[];
  byMinute.forEach((m, hours) {
    final uniq = hours.toSet().toList()..sort();
    rules.add('$m ${uniq.join(',')} $dow');
  });
  return rules.isNotEmpty ? rules : ['0 * $dow'];
}

List<String> compileCards(List<ScheduleCard> cards) =>
    cards.expand(compileCard).toList();

// Backward compatibility with firmware that predates rotate_cron and still uses
// a single rotate_interval (seconds).

/// Convert a legacy rotation interval (seconds) into a single 3-field cron rule.
/// Mirrors the firmware's cron_from_legacy_interval mapping.
String intervalToCron(int seconds) {
  if (seconds >= 3600 && seconds % 3600 == 0) {
    final hours = seconds ~/ 3600;
    if (hours <= 1) return '0 * *';
    if (hours >= 24) return '0 0 *';
    return '0 */$hours *';
  }
  if (seconds >= 60 && 3600 % seconds == 0) {
    return '*/${seconds ~/ 60} * *';
  }
  return '0 * *';
}

/// Best-effort inverse: if the schedule is a single every-day interval rule,
/// return the equivalent seconds so old firmware (which only understands
/// rotate_interval) can still be driven. Returns null otherwise.
int? cronToInterval(List<String> rules) {
  if (rules.length != 1) return null;
  final f = rules[0].trim().split(RegExp(r'\s+'));
  if (f.length != 3) return null;
  final min = f[0];
  final hour = f[1];
  final dow = f[2];
  if (dow != '*') return null;
  var m = RegExp(r'^\*/(\d+)$').firstMatch(min);
  if (m != null && hour == '*') return int.parse(m.group(1)!) * 60;
  m = RegExp(r'^\*/(\d+)$').firstMatch(hour);
  if (min == '0' && m != null) return int.parse(m.group(1)!) * 3600;
  if (min == '0' && hour == '*') return 3600;
  if (min == '0' && hour == '0') return 86400;
  return null;
}

ScheduleCard cardFromCron(String expr) {
  final card = ScheduleCard();
  final fields = expr.trim().split(RegExp(r'\s+'));
  if (fields.length != 3 || parseCron(expr) == null) {
    card.raw = expr.trim();
    return card;
  }
  final minF = fields[0];
  final hourF = fields[1];
  final dowF = fields[2];

  // day-of-week
  if (dowF == '*') {
    card.daysMode = 'everyday';
  } else if (dowF == '1-5') {
    card.daysMode = 'weekdays';
  } else if (dowF == '0,6' || dowF == '6,0') {
    card.daysMode = 'weekends';
  } else {
    final set = _parseField(dowF, 0, 7, true);
    card.daysMode = 'custom';
    card.customDays = set ?? {1, 2, 3, 4, 5};
  }

  final stepMin = RegExp(r'^\*/(\d+)$').firstMatch(minF);
  final stepHour = RegExp(r'^(?:\*|(\d+)-(\d+))/(\d+)$').firstMatch(hourF);
  final rangeHour = RegExp(r'^(\d+)-(\d+)$').firstMatch(hourF);

  // Minutes interval: "*/n" (or plain "*" = every minute) with an hour window
  if ((stepMin != null || minF == '*') && (hourF == '*' || rangeHour != null)) {
    card.mode = 'interval';
    card.unit = 'minutes';
    card.every = stepMin != null ? int.parse(stepMin.group(1)!) : 1;
    if (rangeHour != null) {
      card.fromHour = int.parse(rangeHour.group(1)!);
      card.toHour = int.parse(rangeHour.group(2)!);
    } else {
      card.fromHour = 0;
      card.toHour = 23;
    }
    return card;
  }

  // Hours interval: "0 * *" (hourly), "0 */n *", "0 a-b/n *" or "0 a-b *"
  if (minF == '0' && (hourF == '*' || stepHour != null || rangeHour != null)) {
    card.mode = 'interval';
    card.unit = 'hours';
    if (stepHour != null) {
      card.every = int.parse(stepHour.group(3)!);
      card.fromHour = stepHour.group(1) != null
          ? int.parse(stepHour.group(1)!)
          : 0;
      card.toHour = stepHour.group(2) != null
          ? int.parse(stepHour.group(2)!)
          : 23;
    } else {
      card.every = 1;
      if (rangeHour != null) {
        card.fromHour = int.parse(rangeHour.group(1)!);
        card.toHour = int.parse(rangeHour.group(2)!);
      } else {
        card.fromHour = 0;
        card.toHour = 23;
      }
    }
    return card;
  }

  if (RegExp(r'^\d+$').hasMatch(minF) && RegExp(r'^[\d,]+$').hasMatch(hourF)) {
    card.mode = 'times';
    final m = minF.padLeft(2, '0');
    card.times = hourF.split(',').map((h) => '${h.padLeft(2, '0')}:$m').toList()
      ..sort();
    return card;
  }

  card.raw = expr.trim();
  return card;
}

List<ScheduleCard> cardsFromCron(List<String>? exprs) {
  if (exprs == null || exprs.isEmpty) return [ScheduleCard()];
  return exprs.map(cardFromCron).toList();
}

/// One card for a schedule's rules: times on the same days merge, anything
/// else is advanced, a rule per line.
ScheduleCard cardFromRules(List<String> rules) {
  if (rules.length <= 1) {
    return cardFromCron(rules.isEmpty ? '0 */12 *' : rules.first);
  }
  final cards = rules.map(cardFromCron).toList();
  final first = cards.first;
  bool sameDays(ScheduleCard c) =>
      c.daysMode == first.daysMode &&
      (c.daysMode != 'custom' ||
          (c.customDays.length == first.customDays.length &&
              c.customDays.containsAll(first.customDays)));
  if (cards.every((c) => c.raw == null && c.mode == 'times' && sameDays(c))) {
    first.times = cards.expand((c) => c.times).toList()..sort();
    // Merged times may make a rule too long for the frame
    if (compileCard(first).every(isValidCron)) return first;
  }
  return ScheduleCard(raw: rules.join('\n'));
}

/// A new schedule's id: 8 lowercase hex digits.
String newScheduleId() {
  final r = Random.secure();
  return List.generate(8, (_) => r.nextInt(16).toRadixString(16)).join();
}

/// The firmware's url_same_server(): scheme, host and port; '' for no URL.
String serverOf(String url) =>
    (RegExp(
              r'^[a-z]+://[^/?#]*',
              caseSensitive: false,
            ).firstMatch(url.trim())?.group(0) ??
            '')
        .toLowerCase();

/// A URL the frame takes for a schedule: http(s), under 256 characters.
bool scheduleUrlValid(String url) {
  final u = url.trim();
  return u.length < 256 && RegExp(r'^https?://\S+$').hasMatch(u);
}

/// [card] moved onto a server other schedules use: it takes their switch.
void adoptManageConfig(List<ScheduleCard> cards, ScheduleCard card) {
  final server = serverOf(card.url);
  if (server.isEmpty) return;
  for (final c in cards) {
    if (!identical(c, card) && serverOf(c.url) == server) {
      card.manageConfig = c.manageConfig;
      return;
    }
  }
}

/// manage_config belongs to a server: [card]'s applies to every card on it.
void shareManageConfig(List<ScheduleCard> cards, ScheduleCard card) {
  final server = serverOf(card.url);
  if (server.isEmpty) return;
  for (final c in cards) {
    if (serverOf(c.url) == server) c.manageConfig = card.manageConfig;
  }
}

/// A card per frame schedule (rotate_schedules), with its id and settings.
List<ScheduleCard> cardsFromSchedules(List<Map<String, dynamic>> schedules) {
  if (schedules.isEmpty) return [ScheduleCard(id: newScheduleId())];
  final cards = schedules.map((s) {
    final cron = (s['cron'] as List?)?.map((e) => e.toString()).toList();
    final card = cardFromRules(cron ?? const []);
    String str(String key) => s[key] is String ? s[key] as String : '';
    card
      ..id = str('id')
      ..source = s['source'] == 'url' ? 'url' : 'storage'
      ..order = s['order'] == 'sequential' ? 'sequential' : 'random'
      ..url = str('url')
      ..accessToken = str('access_token')
      ..headerKey = str('http_header_key')
      ..headerValue = str('http_header_value')
      ..saveDownloaded = s['save_downloaded_images'] == true
      ..manageConfig = s['manage_config'] == true
      ..extra = Map<String, dynamic>.of(s);
    return card;
  }).toList();
  // Shown as the frame decides it: on only if every URL schedule on the
  // server is (schedules_may_manage)
  for (final card in cards) {
    final server = serverOf(card.url);
    final fetching = cards.where(
      (c) => c.source == 'url' && serverOf(c.url) == server,
    );
    if (server.isNotEmpty && fetching.isNotEmpty) {
      card.manageConfig = fetching.every((c) => c.manageConfig);
    }
  }
  return cards;
}

/// rotate_schedules as the frame takes it.
List<Map<String, dynamic>> schedulesFromCards(List<ScheduleCard> cards) => [
  for (final c in cards)
    {
      ...c.extra,
      'id': c.id,
      'cron': compileCard(c),
      'source': c.source,
      'order': c.order,
      // A storage schedule keeps its URL for later, but the frame refuses a
      // bad one, out of sight here
      'url': c.source == 'url' || scheduleUrlValid(c.url) ? c.url.trim() : '',
      'access_token': c.accessToken,
      'http_header_key': c.headerKey,
      'http_header_value': c.headerValue,
      'save_downloaded_images': c.saveDownloaded,
      'manage_config': c.manageConfig,
    },
];

/// One line for a schedule's list tile: its rules and where it rotates from.
String describeSchedule(ScheduleCard c) {
  final from = c.source == 'url'
      ? 'URL: ${sourceName(c)}'
      : 'Frame storage, ${c.order == 'sequential' ? 'in order' : 'random'}';
  return '${describeCard(c)} \u2022 $from';
}

/// Where [c] takes its pictures from, in a word
String sourceName(ScheduleCard c) => c.source != 'url'
    ? 'Frame storage'
    : switch (Uri.tryParse(c.url.trim())?.host) {
        final host? when host.isNotEmpty => host,
        _ => c.url,
      };

String _daysLabel(ScheduleCard c) {
  switch (c.daysMode) {
    case 'weekdays':
      return 'weekdays';
    case 'weekends':
      return 'weekends';
    case 'custom':
      if (c.customDays.isEmpty || c.customDays.length == 7) return 'every day';
      final sorted = c.customDays.toList()..sort();
      return sorted.map((d) => dayLabels[d]).join(', ');
    default:
      return 'every day';
  }
}

String _hour12(int h) {
  final ampm = h < 12 ? 'AM' : 'PM';
  final hr = h % 12 == 0 ? 12 : h % 12;
  return '$hr $ampm';
}

String _timeLabel(String hhmm) {
  final parts = hhmm.split(':');
  final h = int.tryParse(parts[0]) ?? 0;
  final m = parts.length > 1 ? (int.tryParse(parts[1]) ?? 0) : 0;
  final ampm = h < 12 ? 'AM' : 'PM';
  final hr = h % 12 == 0 ? 12 : h % 12;
  return '$hr:${m.toString().padLeft(2, '0')} $ampm';
}

String describeCard(ScheduleCard c) {
  final raw = c.raw;
  if (raw != null && raw.trim().isNotEmpty) {
    return 'Custom: ${compileCard(c).join('; ')}';
  }
  final days = _daysLabel(c);
  if (c.mode == 'interval') {
    final unit = c.unit == 'hours' ? 'hours' : 'minutes';
    final every = c.every == 1
        ? 'every ${c.unit == 'hours' ? 'hour' : 'minute'}'
        : 'every ${c.every} $unit';
    final window = c.fromHour <= 0 && c.toHour >= 23
        ? ''
        : ', ${_hour12(c.fromHour)}–${_hour12(c.toHour)}';
    return 'Rotate $every$window, $days';
  }
  final times = c.times.map(_timeLabel).join(', ');
  return 'Rotate at $times, $days';
}

/// As [describeCard], for a chip: 'At 8:00 AM', 'Every 2 hours, weekdays'.
String shortCard(ScheduleCard c) {
  final text = describeCard(
    c,
  ).replaceFirst('Rotate ', '').replaceFirst(RegExp(r', every day$'), '');
  return text[0].toUpperCase() + text.substring(1);
}

/// Short one-line summary of a whole schedule (for list tiles).
String summarizeSchedule(List<String> exprs) {
  if (exprs.isEmpty) return 'No schedule';
  final first = describeCard(cardFromCron(exprs[0]));
  if (exprs.length == 1) return first;
  return '$first  (+${exprs.length - 1} more)';
}
