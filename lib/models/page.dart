import 'dart:convert';
import 'dart:typed_data';

/// An item's settings, by the names its widget has for them.
typedef WidgetSettings = Map<String, dynamic>;

/// What a frame has in one place of a page: another widget ([noWidget] for an
/// empty place), and settings in place of the page's.
typedef Spot = ({String? widget, WidgetSettings settings});

/// By the ID of the item
typedef Spots = Map<String, Spot>;

/// Where a frame has the settings of the page itself, among its [Spots]
const wholePage = '*';

/// The widget of a place left empty
const noWidget = 'none';

Map<String, dynamic> _map(Object? json) =>
    json is Map ? json.cast<String, dynamic>() : {};

Spots spotsFrom(Object? json) => {
  for (final MapEntry(:key, :value) in _map(json).entries)
    key: (
      widget: switch (_map(value)['widget']) {
        final String widget when widget.isNotEmpty => widget,
        _ => null,
      },
      settings: _map(_map(value)['settings']),
    ),
};

Map<String, Object?> spotsJson(Spots spots) => {
  for (final MapEntry(:key, value: spot) in spots.entries)
    key: {
      'widget': ?spot.widget,
      if (spot.settings.isNotEmpty) 'settings': spot.settings,
    },
};

bool sameSpots(Spots? a, Spots? b) =>
    (a == null) == (b == null) &&
    (a == null || _sorted(spotsJson(a)) == _sorted(spotsJson(b!)));

String _sorted(Object? json) => jsonEncode(_inOrder(json));
Object? _inOrder(Object? json) => switch (json) {
  final Map<dynamic, dynamic> map => {
    for (final key in map.keys.map((k) => '$k').toList()..sort())
      key: _inOrder(map[key]),
  },
  final List<dynamic> list => [for (final one in list) _inOrder(one)],
  _ => json,
};

/// A widget on a page.
class PageItem {
  const PageItem({
    this.id = '',
    required this.zone,
    required this.widget,
    this.size = '',
    this.color = '',
    this.textColor = '',
    this.accentColor = '',
    this.scale = 1,
    this.settings = const {},
    this.open = false,
    this.label = '',
  });

  /// For a frame's setup to refer to; the server gives new items theirs
  final String id;
  final String zone;
  final String widget;

  /// Of a card: '', 'short', 'wide', 'tall' or 'large', and its color, '' for
  /// the widget's own
  final String size;
  final String color;

  /// Of a card's text and what stands out there, '' for what suits its color
  final String textColor;
  final String accentColor;

  /// Of its text in HTML
  final num scale;
  final WidgetSettings settings;

  /// A placeholder in HTML, called [label]: each frame has the widget it likes
  /// there, and [widget] is '' if the page has none to start with
  final bool open;
  final String label;

  factory PageItem.fromJson(Map<String, dynamic> json) => PageItem(
    id: json['id'] as String? ?? '',
    zone: json['zone'] as String? ?? '',
    widget: json['widget'] as String? ?? '',
    size: json['size'] as String? ?? '',
    color: json['color'] as String? ?? '',
    textColor: json['text_color'] as String? ?? '',
    accentColor: json['accent_color'] as String? ?? '',
    scale: json['scale'] as num? ?? 1,
    settings: _map(json['settings']),
    open: json['open'] == true,
    label: json['label'] as String? ?? '',
  );

  Map<String, Object?> toJson() => {
    if (id.isNotEmpty) 'id': id,
    'zone': zone,
    'widget': widget,
    'size': size,
    'color': color,
    if (textColor.isNotEmpty) 'text_color': textColor,
    if (accentColor.isNotEmpty) 'accent_color': accentColor,
    if (scale != 1) 'scale': scale,
    'settings': settings,
  };

  PageItem copyWith({
    String? id,
    String? zone,
    String? widget,
    String? size,
    String? color,
    String? textColor,
    String? accentColor,
    num? scale,
    WidgetSettings? settings,
    String? label,
  }) => PageItem(
    id: id ?? this.id,
    zone: zone ?? this.zone,
    widget: widget ?? this.widget,
    size: size ?? this.size,
    color: color ?? this.color,
    textColor: textColor ?? this.textColor,
    accentColor: accentColor ?? this.accentColor,
    scale: scale ?? this.scale,
    settings: settings ?? this.settings,
    open: open,
    label: label ?? this.label,
  );

  /// Without what only a card has
  PageItem get offCard =>
      copyWith(size: '', color: '', textColor: '', accentColor: '');
}

/// A frame that shows a page; [unfinished] if it lacks something there.
typedef PageFrame = ({int id, String name, bool unfinished});

/// What a frame can show: widgets, photos among them, and where they go. Any
/// number of frames can share one.
class ServerPage {
  const ServerPage({
    this.id = 0,
    this.name = '',
    required this.layout,
    List<PageItem>? items,
    this.html,
    this.form = const [],
    this.settings = const {},
    this.frames = const [],
  }) : items = items ?? const [],
       asWritten = html != null && items == null;

  /// The layout of a page of its owner's own HTML
  static const ownHtml = 'html';

  /// 0: not saved yet
  final int id;
  final String name;
  final String layout;
  final List<PageItem> items;

  /// Of [ownHtml]. The items are in it; those here are what a frame has there,
  /// unless the page is to be taken [asWritten].
  final String? html;
  final bool asWritten;

  /// The settings a page of [ownHtml] has as a whole, and what is chosen for
  /// those of any page
  final List<WidgetSetting> form;
  final WidgetSettings settings;
  final List<PageFrame> frames;

  /// The page alone, not what a frame has on it
  ServerPage get itself => html == null
      ? this
      : ServerPage(
          id: id,
          name: name,
          layout: layout,
          html: html,
          form: form,
          frames: frames,
        );

  factory ServerPage.fromJson(Map<String, dynamic> json) => ServerPage(
    id: (json['id'] as num?)?.toInt() ?? 0,
    name: json['name'] as String? ?? '',
    layout: json['layout'] as String? ?? '',
    items: [
      for (final item in json['items'] as List? ?? const [])
        PageItem.fromJson(_map(item)),
    ],
    html: json['html'] as String?,
    form: [
      for (final s in json['form'] as List? ?? const [])
        WidgetSetting.fromJson(_map(s)),
    ],
    settings: _map(json['settings']),
    frames: [
      for (final f in json['devices'] as List? ?? const [])
        (
          id: (f['id'] as num).toInt(),
          name: f['name'] as String? ?? '',
          unfinished: f['unfinished'] == true,
        ),
    ],
  );

  ServerPage copyWith({
    String? name,
    String? layout,
    List<PageItem>? items,
    String? html,
    WidgetSettings? settings,
  }) => ServerPage(
    id: id,
    name: name ?? this.name,
    layout: layout ?? this.layout,
    items: items ?? (asWritten ? null : this.items),
    html: html ?? this.html,
    form: form,
    settings: settings ?? this.settings,
    frames: frames,
  );
}

/// What a frame ('') or one of its schedules has on a page it showed so far.
typedef PageSetup = ({String schedule, int page, Spots spots});

PageSetup pageSetupFrom(Map<String, dynamic> json) => (
  schedule: json['schedule_id'] as String? ?? '',
  page: (json['page_id'] as num).toInt(),
  spots: spotsFrom(json['spots']),
);

/// A photo on a page, as a frame (without a [schedule]) or a schedule has that.
typedef PhotoPlace = ({int page, String schedule, String item});

/// One thing to enter for a widget; [type] decides the field.
class WidgetSetting {
  const WidgetSetting({
    required this.key,
    required this.type,
    required this.label,
    this.hint = '',
    this.required = false,
    this.initial,
    this.options = const [],
    this.min,
    this.max,
    this.auto = false,
    this.sizes = const [],
    this.goesWith = '',
    this.domain = const [],
    this.multiple = false,
  });

  final String key;
  final String type;
  final String label;
  final String hint;
  final bool required;
  final Object? initial;
  final List<String> options;
  final num? min;
  final num? max;

  /// Of a number: picked from a list, with 0 called Automatic
  final bool auto;

  /// The kinds of space it is for, all without any, and the switch it goes
  /// with
  final List<String> sizes;
  final String goesWith;

  /// Of something in Home Assistant: the kinds to pick from, and whether
  /// several
  final List<String> domain;
  final bool multiple;

  bool get ofHome => type == 'ha_entity';

  /// Of a choice or a switch: whether it can have this [value]
  bool takes(Object? value) =>
      type == 'choice' ? options.contains(value) : value is bool;

  /// Whether each frame has its own: a page has only how it looks
  bool get ofFrame =>
      const {'photos', 'place', 'calendar', 'ha_entity'}.contains(type);

  factory WidgetSetting.fromJson(Map<String, dynamic> json) => WidgetSetting(
    key: json['key'] as String? ?? '',
    type: json['type'] as String? ?? '',
    label: json['label'] as String? ?? '',
    hint: json['hint'] as String? ?? '',
    required: json['required'] == true,
    initial: json['default'],
    options: [...?(json['options'] as List?)?.whereType<String>()],
    min: json['min'] as num?,
    max: json['max'] as num?,
    auto: json['auto'] == true,
    sizes: [...?(json['sizes'] as List?)?.whereType<String>()],
    goesWith: json['with'] as String? ?? '',
    domain: [...?(json['domain'] as List?)?.whereType<String>()],
    multiple: json['multiple'] == true,
  );
}

/// A kind of widget the server has.
class PageWidget {
  const PageWidget({
    required this.id,
    required this.name,
    this.description = '',
    this.icon = '',
    this.sizes = const [],
    this.color = '',
    this.accent = '',
    this.edge = false,
    this.settings = const [],
  });

  static const photo = 'core/photo';

  final String id;
  final String name;
  final String description;

  /// What its picture in lists is of, such as chart
  final String icon;

  /// The kinds of space it is made for
  final List<String> sizes;

  /// Of its card, '' for white
  final String color;

  /// What its accent color is that of, such as Chart, '' without one
  final String accent;

  /// It covers its card, leaving nothing to color
  final bool edge;
  final List<WidgetSetting> settings;

  /// What a page has of it in a space of this size: how it looks
  List<WidgetSetting> look(String size) => [
    for (final s in sized(size))
      if (!s.ofFrame) s,
  ];

  /// The settings that do something in a space of this size.
  List<WidgetSetting> sized(String size) => [
    for (final s in settings)
      if (s.sizes.isEmpty || s.sizes.contains(size)) s,
  ];

  /// What a new one starts with
  WidgetSettings get defaults => {
    for (final s in settings)
      if (s.initial != null) s.key: s.initial,
  };

  factory PageWidget.fromJson(Map<String, dynamic> json) => PageWidget(
    id: json['id'] as String? ?? '',
    name: json['name'] as String? ?? '',
    description: json['description'] as String? ?? '',
    icon: json['icon'] as String? ?? '',
    sizes: [...?(json['sizes'] as List?)?.whereType<String>()],
    color: json['color'] as String? ?? '',
    accent: json['accent'] as String? ?? '',
    edge: json['edge'] == true,
    settings: [
      for (final s in json['settings'] as List? ?? const [])
        WidgetSetting.fromJson(_map(s)),
    ],
  );
}

/// How a page is divided: its zones, and the kind of space each is. Settings
/// are those of the page as a whole.
typedef PageLayout = ({
  String id,
  List<String> zones,
  Map<String, String> sizes,
  List<WidgetSetting> settings,
});

PageLayout pageLayoutFrom(Map<String, dynamic> json) => (
  id: json['id'] as String? ?? '',
  zones: [...?(json['zones'] as List?)?.whereType<String>()],
  sizes: _map(json['sizes']).cast<String, String>(),
  settings: [
    for (final s in json['settings'] as List? ?? const [])
      WidgetSetting.fromJson(_map(s)),
  ],
);

/// Where an item is on a page, in the frame's pixels, and what it says.
typedef PageBox = ({
  int item,
  double x,
  double y,
  double width,
  double height,
  String text,

  /// It doesn't fit there
  bool cut,
});

/// A page drawn: [old] if that was a while ago.
typedef PagePicture = ({
  Uint8List jpeg,
  double width,
  double height,
  List<PageBox> boxes,

  /// What the boxes are of, on a page of HTML, and the IDs of those that take
  /// no space there
  List<PageItem>? items,
  Set<String> unseen,
  bool old,
});

/// What a page is looked at on.
typedef PagePanel = ({
  int width,
  int height,
  String orientation,
  String displayType,
});

/// Something in Home Assistant to show.
typedef HomeEntity = ({String id, String name});
