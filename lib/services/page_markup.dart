import '../models/page.dart';
import 'pages.dart';

/// What can be changed of a page of HTML without writing any: the attributes
/// of its widgets, placeholders and settings. All else stays as it is, to the
/// letter: the HTML is the page. The server's web page has the same.
typedef _Attr = ({
  String name,
  String value,

  /// The space before it, and where it is in the HTML with that
  String lead,
  int from,
  int to,
});
typedef _Tag = ({String name, int from, int to, List<_Attr> attrs});

const _places = {'widget', 'placeholder'}, _settings = {'setting'};

/// A comment, or the start of a tag.
final _start = RegExp(
  r'<!--(?:-?>|[^]*?(?:--!?>|$))|<([a-z][^\s/>]*)',
  caseSensitive: false,
);
final _attr = RegExp(
  r'''([\s/]*)([^\s/>=][^\s/>=]*)(?:\s*=\s*("[^"]*"|'[^']*'|[^\s>"'][^\s>]*|))?''',
);

/// What looks like a tag in these is text, for the server also after a
/// `<title/>`.
const _textOnly = {'style', 'title', 'textarea'};

/// The letters by name that are likely in a title. Others stay as written.
const _entities = {
  'amp': '&',
  'AMP': '&',
  'quot': '"',
  'apos': "'",
  'lt': '<',
  'gt': '>',
  'nbsp': '\u00a0',
  'deg': '°',
  'middot': '·',
  'bull': '•',
  'hellip': '…',
  'ndash': '–',
  'mdash': '—',
  'lsquo': '‘',
  'rsquo': '’',
  'ldquo': '“',
  'rdquo': '”',
  'times': '×',
  'euro': '€',
  'pound': '£',
  'copy': '©',
};
final _entity = RegExp(
  r'&(?:#([0-9]{1,7})|#[xX]([0-9a-fA-F]{1,6})|([a-zA-Z][a-zA-Z0-9]*));',
);

String _decoded(String text) => text.replaceAllMapped(_entity, (m) {
  if (m[3] case final name?) return _entities[name] ?? m[0]!;
  final code = m[1] == null ? int.parse(m[2]!, radix: 16) : int.parse(m[1]!);
  return code > 0 && code <= 0x10ffff ? String.fromCharCode(code) : m[0]!;
});

/// Letters by a name not known here go back as they came.
String _encoded(String text) => text
    .replaceAllMapped(
      RegExp('&(?:([a-zA-Z][a-zA-Z0-9]*);)?'),
      (m) => m[1] == null || _entities.containsKey(m[1])
          ? '&amp;${m[0]!.substring(1)}'
          : m[0]!,
    )
    .replaceAll('"', '&quot;');

String _unquoted(String text) => text.startsWith('"') || text.startsWith("'")
    ? text.substring(1, text.length - 1)
    : text;

List<_Tag> _tagsIn(String html, Set<String> names) {
  final tags = <_Tag>[];
  var from = 0;
  while (true) {
    final start = _start.allMatches(html, from).firstOrNull;
    if (start == null) return tags;
    from = start.end;
    final name = start[1]?.toLowerCase();
    if (name == null) continue;
    final attrs = <_Attr>[];
    var at = start.end;
    while (true) {
      final a = _attr.matchAsPrefix(html, at);
      if (a == null) break;
      attrs.add((
        name: a[2]!.toLowerCase(),
        value: _decoded(_unquoted(a[3] ?? '')),
        lead: a[1]!,
        from: at,
        to: a.end,
      ));
      at = a.end;
    }
    final end = html.indexOf('>', at);
    if (end < 0) return tags;
    from = end + 1;
    if (names.contains(name)) {
      tags.add((name: name, from: start.start, to: from, attrs: attrs));
    }
    if (_textOnly.contains(name)) {
      from = html.indexOf(RegExp('</$name[\\s/>]', caseSensitive: false), from);
      if (from < 0) return tags;
    }
  }
}

Map<String, String> _has(_Tag tag) => {
  for (final a in tag.attrs) a.name: a.value,
};

/// Where the [n]th widget or placeholder is in [html], null if there are fewer.
(int, int)? tagAt(String html, int n) {
  final tag = n < 0 ? null : _tagsIn(html, _places).elementAtOrNull(n);
  return tag == null ? null : (tag.from, tag.to);
}

/// [html] with other attributes in its [n]th tag of those, without the ones
/// that are null. A new one goes on a line of its own if the last one has that.
String _withAttrs(
  String html,
  Set<String> names,
  int n,
  Map<String, String?> to,
) {
  for (final MapEntry(key: name, :value) in to.entries) {
    final tag = _tagsIn(html, names)[n];
    // The last counts if there are several
    final now = tag.attrs.where((a) => a.name == name);
    if (value == null) {
      for (final a in now.toList().reversed) {
        // What comes next can be without a space of its own
        final space = html.startsWith(RegExp(r'[\s/>]'), a.to) ? '' : ' ';
        html = html.replaceRange(a.from, a.to, space);
      }
      continue;
    }
    final last = tag.attrs.lastOrNull;
    final end = last?.to ?? tag.from + 1 + tag.name.length;
    final space = (now.lastOrNull ?? last)?.lead.replaceAll('/', '') ?? '';
    html = html.replaceRange(
      now.lastOrNull?.from ?? end,
      now.lastOrNull?.to ?? end,
      '${space.isEmpty ? ' ' : space}$name="${_encoded(value)}"',
    );
  }
  return html;
}

Object? _value(WidgetSetting s, String text) => switch (s.type) {
  'number' => num.tryParse(text.trim()),
  'switch' => text != 'false',
  _ => text,
};

/// The widgets and placeholders in [html], as the server reads them.
List<PageItem> placesIn(String html, PageKit kit) => [
  for (final tag in _tagsIn(html, _places))
    if (_has(tag) case final has)
      PageItem(
        id: has['id'] ?? '',
        zone: switch (has['form']) {
          final form? when const {'strip', 'panel', 'overlay'}.contains(form) =>
            form,
          _ => 'cards',
        },
        widget: has['type'] ?? '',
        color: (has['color'] ?? '').toLowerCase(),
        textColor: (has['text-color'] ?? '').toLowerCase(),
        accentColor: (has['accent-color'] ?? '').toLowerCase(),
        scale: num.tryParse(has['scale'] ?? '') ?? 1,
        settings: {
          for (final s
              in kit.widget(has['type'] ?? '')?.settings ??
                  const <WidgetSetting>[])
            if (has[s.key] case final text?) s.key: _value(s, text),
        },
        open: tag.name == 'placeholder',
        label: has['label'] ?? '',
      ),
];

/// [html] with its [n]th widget or placeholder like [item].
String withPlace(String html, int n, PageItem item, PageKit kit) {
  final was = placesIn(html, kit).elementAtOrNull(n);
  if (was == null) return html;
  final to = <String, String?>{};
  void put(String name, String now, String before) {
    if (now != before) to[name] = now.isEmpty ? null : now;
  }

  put('type', item.widget, was.widget);
  put('label', item.label, was.label);
  put('color', item.color, was.color);
  put('text-color', item.textColor, was.textColor);
  put('accent-color', item.accentColor, was.accentColor);
  if (item.scale != was.scale) {
    to['scale'] = item.scale == 1 ? null : '${item.scale}';
  }
  if (item.widget != was.widget) {
    // Another one starts without the settings of the one before
    for (final key in was.settings.keys) {
      to[key] = null;
    }
  } else {
    for (final s in kit.widget(item.widget)?.settings ?? const []) {
      final now = item.settings[s.key], before = was.settings[s.key];
      if (s.ofFrame || (now ?? '') == (before ?? '')) continue;
      final none =
          now == null || now == '' || now == false && s.initial != true;
      to[s.key] = none ? null : '$now';
    }
  }
  return _withAttrs(html, _places, n, to);
}

/// The settings of the page itself in [html], each with what frames start with.
List<WidgetSetting> settingsIn(String html) => [
  for (final tag in _tagsIn(html, _settings)) ?_settingOf(_has(tag)),
];

/// Null while it is still being written.
WidgetSetting? _settingOf(Map<String, String> has) {
  String of(String name) => (has[name] ?? '').trim();
  final type = of('type'),
      options = [
        for (final one in of('options').split(','))
          if (one.trim().isNotEmpty) one.trim(),
      ];
  if (of('id').isEmpty || of('label').isEmpty) return null;
  if (type != 'switch' && (type != 'choice' || options.isEmpty)) return null;
  return WidgetSetting(
    key: of('id'),
    type: type,
    label: of('label'),
    hint: of('hint'),
    options: type == 'choice' ? options : const [],
    initial: type == 'switch'
        ? of('default') == 'true'
        : of('default').isEmpty
        ? options.first
        : of('default'),
  );
}

/// [html] with these for frames to start with.
String withDefaults(String html, WidgetSettings values) {
  for (final s in settingsIn(html)) {
    final value = values[s.key];
    if (value == null || value == s.initial) continue;
    final n = _tagsIn(
      html,
      _settings,
    ).indexWhere((tag) => _has(tag)['id']?.trim() == s.key);
    html = _withAttrs(html, _settings, n, {'default': '$value'});
  }
  return html;
}

final _line = RegExp(r'^line (\d+):', caseSensitive: false);

/// The line that something wrong with the HTML is in, as the server says it,
/// or 0.
int lineIn(String problem) =>
    int.parse(_line.firstMatch(problem)?.group(1) ?? '0');
