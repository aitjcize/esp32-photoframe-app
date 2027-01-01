import 'dart:convert';

import 'package:flutter/material.dart';

import '../models/page.dart';
import '../models/server.dart';
import 'cron.dart';
import 'epaper/panel.dart' show grayLevelsOf;
import 'picture_services.dart';
import 'server_client.dart';
import 'server_sources.dart';

/// The server's limits on widgets, and on photos, on a page
const maxPageItems = 12, maxPagePhotos = 4;

const pageLayouts = {
  'dashboard': 'Cards',
  // The same page either way: the panel is beside the photo on a landscape
  // frame and below it on a portrait one
  'side_panel': 'Photo and panel',
  'photo_info': 'Photo and panel',
  'photo_overlay': 'Photo and overlay',
  ServerPage.ownHtml: 'Your own HTML',
};

const cardSizes = {
  'short': 'Short',
  '': 'Small',
  'wide': 'Wide',
  'tall': 'Tall',
  'large': 'Large',
};

const cardColors = {
  'white': ('White', Color(0xFFFFFFFF)),
  'black': ('Black', Color(0xFF000000)),
  'red': ('Red', Color(0xFFB3260E)),
  'orange': ('Orange', Color(0xFFE8954A)),
  'yellow': ('Yellow', Color(0xFFFFEC30)),
  'blue': ('Blue', Color(0xFF2A4DB0)),
  'green': ('Green', Color(0xFF3D8A4A)),
};

String zoneTitle(String layout, String zone) => switch ((layout, zone)) {
  (_, 'photo') => 'Photo',
  (_, 'cards') => 'Cards',
  (_, 'body') => 'Panel, below',
  ('side_panel', _) => 'Panel',
  ('photo_overlay', 'start') => 'Bottom left',
  ('photo_overlay', _) => 'Bottom right',
  ('dashboard', 'start') => 'Above the cards, left',
  ('dashboard', _) => 'Above the cards, right',
  (_, 'start') => 'Panel',
  _ => 'Panel, right on a portrait frame',
};

/// By the names the server lets a widget pick from.
IconData widgetIcon(PageWidget? widget) => switch (widget?.icon) {
  'bolt' => Icons.bolt_outlined,
  'calendar' => Icons.event_outlined,
  'camera' => Icons.photo_camera_outlined,
  'car' => Icons.directions_car_outlined,
  'chart' => Icons.show_chart,
  'checklist' => Icons.checklist,
  'clock' => Icons.schedule,
  'day' => Icons.today_outlined,
  'gauge' => Icons.speed_outlined,
  'home' => Icons.home_outlined,
  'list' => Icons.format_list_bulleted,
  'mail' => Icons.mail_outlined,
  'money' => Icons.payments_outlined,
  'music' => Icons.music_note_outlined,
  'news' => Icons.newspaper_outlined,
  'person' => Icons.person_outlined,
  'picture' => Icons.image_outlined,
  'plant' => Icons.local_florist_outlined,
  'quote' => Icons.format_quote_outlined,
  'sport' => Icons.sports_soccer_outlined,
  'star' => Icons.star_outline,
  'train' => Icons.train_outlined,
  'video' => Icons.videocam_outlined,
  'water' => Icons.water_drop_outlined,
  'weather' => Icons.wb_cloudy_outlined,
  _ => Icons.widgets_outlined,
};

int _photosOn(Iterable<PageItem> items) =>
    items.where((i) => i.widget == PageWidget.photo).length;

bool _missing(WidgetSetting s, Object? value) => switch (value) {
  null || '' => true,
  final List<dynamic> all => all.isEmpty,
  // Photos that are made or fetched need to know what, or from where
  final Map<dynamic, dynamic> choice when s.type == 'photos' =>
    switch (choice['source']) {
      null || '' => true,
      ServerSources.ai => '${choice['ai_prompt'] ?? ''}'.trim().isEmpty,
      ServerSources.web =>
        addressProblem(
              (choice['image_urls'] as List? ?? const []).join('\n'),
            ) !=
            null,
      _ => false,
    },
  _ => false,
};

/// Those of [settings] a widget can't do without that [values] lacks.
List<WidgetSetting> missingOf(
  List<WidgetSetting> settings,
  WidgetSettings values,
) => [
  for (final s in settings)
    if (s.required && _missing(s, values[s.key])) s,
];

/// What is wrong with a number entered, '' if nothing.
String numberProblem(WidgetSetting s, Object? value) => switch (value) {
  final num n when s.min != null && n < s.min! => 'At least ${s.min}',
  final num n when s.max != null && n > s.max! => 'At most ${s.max}',
  _ => '',
};

/// What an item shows, in a word or two; '' if it says nothing.
String itemAbout(PageItem item) {
  final s = item.settings;
  for (final what in [s['title'], s['entity'], s['entities']]) {
    final text = what is List ? what.join(', ') : '${what ?? ''}';
    if (text.isNotEmpty) return text;
  }
  final photos = s['photos'];
  return photos is Map && photos['source'] is String
      ? ServerSources.kindOf(photos['source'] as String)
      : '';
}

Color? _hex(String color) => RegExp(r'^#[0-9a-f]{6}$').hasMatch(color)
    ? Color(0xFF000000 | int.parse(color.substring(1), radix: 16))
    : null;

Map<String, (String, Color)> _named(List<String> names) => {
  for (final name in names) name: cardColors[name]!,
};

Color grayAt(int level) => Color.fromARGB(255, level, level, level);

Map<String, (String, Color)> _grays(List<int> levels) => {
  ..._named(['white']),
  for (final level in levels)
    hexOf(grayAt(level)): ('Gray ${(level / 2.55).round()}%', grayAt(level)),
  ..._named(['black']),
};

/// The converter makes each of these of one shade or ink alone there.
final _gray16 = _grays([219, 173, 134, 99, 56]), _gray4 = _grays([134, 56]);
final _blackWhite = _grays([]);
final _inks = _named(['white', 'black', 'red', 'yellow']);

/// The colors to offer for what is seen on a panel.
Map<String, (String, Color)> colorsFor(String displayType) =>
    switch (grayLevelsOf(displayType)) {
      2 => _blackWhite,
      4 => _gray4,
      null => displayType == 'bwry' ? _inks : cardColors,
      _ => _gray16,
    };

/// How light a color is in gray, as previews show it.
int grayOf(Color c) =>
    (255 * (0.2126 * c.r + 0.7152 * c.g + 0.0722 * c.b)).round();

/// Whether a panel makes a color of dots.
bool isMixed(String color, [String displayType = '']) {
  final clean = colorsFor(displayType);
  if (clean == _gray16) return false; // All its grays are as good
  return color == 'orange' || !clean.containsKey(color);
}

/// What a card's color looks like: one of [cardColors], or any as #rrggbb.
Color cardPaint(String color) =>
    cardColors[color]?.$2 ?? _hex(color) ?? const Color(0xFFFFFFFF);

/// Whether text in [text] can hardly be read on [paint].
bool isFaint(Color text, Color paint) {
  final a = text.computeLuminance() + 0.05;
  final b = paint.computeLuminance() + 0.05;
  return (a > b ? a / b : b / a) < 2.5;
}

/// [color] as the server takes it
String hexOf(Color color) =>
    '#${(color.toARGB32() & 0xFFFFFF).toRadixString(16).padLeft(6, '0')}';

/// Something each frame can choose for a page of HTML, whose CSS goes by it
const settingTag =
    '<setting id="heading" type="choice" label="Heading" '
    'options="Small, Large"></setting>\n';

/// The text that puts [widget], or else a placeholder, on a page of HTML.
String tagFor([PageWidget? widget]) {
  if (widget == null) return '<placeholder label="Any widget"></placeholder>';
  final form = widget.sizes.isEmpty || widget.sizes.contains('card')
      ? ''
      : ' form="${widget.sizes.first}"';
  return '<widget type="${widget.id}"$form></widget>';
}

final _unseen = [
  RegExp('<!--[^]*?-->'),
  RegExp('<style[^]*?</style>', caseSensitive: false),
];
final _tag = RegExp(
  '''<(widget|placeholder)\\b(?:"[^"]*"|'[^']*'|[^>"'])*>''',
  caseSensitive: false,
);

/// Where the [n]th of those is in [html], null if there are fewer.
(int, int)? tagAt(String html, int n) {
  for (final unseen in _unseen) {
    html = html.replaceAllMapped(unseen, (m) => ' ' * m[0]!.length);
  }
  final tag = n < 0 ? null : _tag.allMatches(html).elementAtOrNull(n);
  return tag == null ? null : (tag.start, tag.end);
}

/// Moves the item at [index] one place up or down among those of its zone.
List<T> moveItem<T>(
  List<T> items,
  int index,
  int by, {
  required String Function(T) zoneOf,
}) {
  var to = index + by;
  while (to >= 0 &&
      to < items.length &&
      zoneOf(items[to]) != zoneOf(items[index])) {
    to += by;
  }
  if (to < 0 || to >= items.length) return items;
  final next = [...items];
  next[index] = items[to];
  next[to] = items[index];
  return next;
}

/// Moves the item at [index] to where the one at [to] is, which makes room.
List<T> moveTo<T>(List<T> items, int index, int to) => [...items]
  ..removeAt(index)
  ..insert(to, items[index]);

/// What is known of a frame, for a page it hasn't shown yet: settings as a
/// widget has them, null where there is none.
typedef FrameData = ({
  Map<String, dynamic>? photos,
  Map<String, dynamic>? place,
  Map<String, dynamic>? calendar,
});

Object? _known(WidgetSetting s, FrameData data) => switch (s.type) {
  'photos' => data.photos ?? const {'source': ServerSources.gallery},
  'place' => data.place,
  'calendar' => data.calendar,
  _ => null,
};

/// The settings of [widget] put on a page for a frame. Without the defaults:
/// the server has them, and the page may get others.
WidgetSettings settingsFor(PageWidget widget, FrameData data) => {
  for (final s in widget.settings) s.key: ?_known(s, data),
};

/// What a frame has for a page. The [place] and [calendar] it is likely to
/// want are its own from before there were pages, or on a page already, of
/// this frame or else of another.
FrameData frameDataOf(ServerFrame frame, List<ServerFrame> all) {
  Map<String, dynamic>? place, calendar;
  for (final f in [frame, ...all.where((f) => f.id != frame.id)]) {
    if (place == null && f.style.hasPlace) {
      place = {'lat': f.style.latitude, 'lon': f.style.longitude};
    }
    for (final setup in f.pageSetups) {
      for (final spot in setup.spots.values) {
        if (spot.settings['place'] case final Map<String, dynamic> at
            when at['lat'] is num && at['lon'] is num) {
          place ??= at;
        }
      }
    }
  }
  if (frame.style.events && frame.style.calendar.isNotEmpty) {
    calendar = {
      'id': frame.style.calendar,
      'connection_id': frame.style.calendarAccount ?? 0,
    };
  }
  return (photos: null, place: place, calendar: calendar);
}

/// Photos as a page has them, from those [pick]ed.
Map<String, dynamic> photosFrom(ServerSources sources, ServerPick pick) => {
  'source': sources.sourceOf(pick.source),
  if (sources.ordered(pick)) ...{
    'connection_id': sources.connectionOf(pick.source),
    // Without those kept of another source, which the server would refuse
    'album_ids': [...sources.chosen(pick)],
    'rotation_order': pick.order,
    if (pick.collage == true) 'collage': true,
  },
  if (ServerSources.usesAi(pick)) ...{
    'ai_provider': pick.prompt.maker,
    'ai_model': pick.prompt.model,
    'ai_prompt': pick.prompt.text,
  },
  if (ServerSources.usesWeb(pick))
    'image_urls': addressesIn(pick.addresses ?? ''),
};

/// The other way around, to pick others. [makers] can make pictures.
ServerPick pickFrom(
  ServerSources sources,
  Map<String, dynamic>? photos,
  Set<String> makers,
) => ServerPick(
  switch (photos?['source']) {
    final String source when source.isNotEmpty => sources.keyOf(
      source,
      (photos!['connection_id'] as num?)?.toInt(),
    ),
    _ => ServerSources.gallery,
  },
  order: switch (photos?['rotation_order']) {
    final String order when order.isNotEmpty => order,
    _ => 'random',
  },
  collage: photos?['collage'] == true,
  albums: [
    for (final id in photos?['album_ids'] as List? ?? const [])
      (id as num).toInt(),
  ],
  prompt: usablePrompt((
    maker: photos?['ai_provider'] as String? ?? '',
    model: photos?['ai_model'] as String? ?? '',
    text: photos?['ai_prompt'] as String? ?? '',
  ), makers),
  addresses: (photos?['image_urls'] as List? ?? const []).join('\n'),
);

/// All there is to show and change pages with.
class PagesData {
  PagesData({required this.pages, required this.kit, required this.frames});

  final List<ServerPage> pages;

  /// Another once the server is connected to Home Assistant
  PageKit kit;
  final List<ServerFrame> frames;

  ServerPage? page(int? id) => pages.where((p) => p.id == id).firstOrNull;

  /// The page that puts widgets on a photo. Null if it was deleted.
  ServerPage? get onPhoto {
    final those = pages.where(
      (p) =>
          p.html == null &&
          p.layout == _onPhoto.layout &&
          p.items.length > 1 &&
          p.items.any((i) => i.widget == PageWidget.photo),
    );
    return those.where((p) => p.name == _onPhoto.name).firstOrNull ??
        those.firstOrNull;
  }

  /// To add it again
  ServerPage get newOnPhoto => templatesWith(
    kit,
  ).map((t) => t.$1).firstWhere((p) => p.name == _onPhoto.name);

  /// Null if the server is too old for pages.
  static Future<PagesData?> load(ServerClient client) async {
    final pages = await client.pages();
    if (pages == null) return null;
    final kit = PageKit.load(client), frames = client.frames();
    await Future.wait<Object?>([kit, frames]);
    return PagesData(pages: pages, kit: await kit, frames: await frames);
  }
}

/// The widgets and layouts the server has, and what they make of a page.
class PageKit {
  const PageKit({
    required this.widgets,
    required this.layouts,
    this.homeAssistant = true,
  });

  static Future<PageKit> load(ServerClient client) async {
    final (:widgets, :layouts, :homeAssistant) = await client.widgets();
    return PageKit(
      widgets: widgets,
      layouts: layouts,
      homeAssistant: homeAssistant,
    );
  }

  /// Whether the server has one, for the widgets that need it. Older servers
  /// don't tell.
  final bool homeAssistant;
  bool offers(PageWidget widget) =>
      homeAssistant || !widget.settings.any((s) => s.ofHome);

  /// [page] as a frame could have it: without what needs a Home Assistant
  /// there isn't.
  ServerPage offeredOn(ServerPage page) => page.html != null
      ? page
      : page.copyWith(
          items: [
            for (final item in page.items)
              if (widget(item.widget) case final w when w == null || offers(w))
                item,
          ],
        );

  /// Whether the server takes pages of one's own HTML: older ones don't.
  bool get ownHtml => layouts.any((l) => l.id == ServerPage.ownHtml);

  final List<PageWidget> widgets;
  final List<PageLayout> layouts;

  PageWidget? widget(String id) => widgets.where((w) => w.id == id).firstOrNull;
  String nameOf(String id) => widget(id)?.name ?? id;

  PageLayout layout(String id) =>
      layouts.where((l) => l.id == id).firstOrNull ?? layouts.first;

  /// What there is to set for [page] as a whole.
  List<WidgetSetting> formOf(ServerPage page) =>
      page.html != null ? page.form : layout(page.layout).settings;

  /// What is chosen for that: by a frame, or else by the page. Its HTML can have
  /// changed since.
  WidgetSettings pageSettings(ServerPage page, [Spots spots = const {}]) => {
    for (final s in formOf(page))
      s.key: [
        spots[wholePage]?.settings[s.key],
        page.settings[s.key],
      ].firstWhere(s.takes, orElse: () => s.initial),
  };

  /// [spots] with other [settings] of the page, as far as they differ from it.
  Spots withPageSettings(
    ServerPage page,
    Spots spots,
    WidgetSettings settings,
  ) {
    final own = pageSettings(page);
    final changed = {
      for (final MapEntry(:key, :value) in settings.entries)
        if (value != own[key]) key: value,
    };
    return {
      for (final MapEntry(:key, :value) in spots.entries)
        if (key != wholePage) key: value,
      if (changed.isNotEmpty) wholePage: (widget: null, settings: changed),
    };
  }

  /// What to set of [item] on a page: how it looks there.
  List<WidgetSetting> lookOf(PageItem item, String layout) =>
      widget(item.widget)?.look(_sizeOf(item, layout)) ?? const [];

  /// What to set of [item] for a frame: all that does something there.
  List<WidgetSetting> settingsOf(PageItem item, String layout) =>
      widget(item.widget)?.sized(_sizeOf(item, layout)) ?? const [];

  String _sizeOf(PageItem item, String layout) =>
      this.layout(layout).sizes[item.zone] ?? '';

  bool _suits(PageWidget widget, PageLayout layout, String zone) =>
      layout.zones.contains(zone) && widget.sizes.contains(layout.sizes[zone]);

  /// Where on the page [item] can be.
  List<String> zonesFor(PageItem item, String layout) {
    final on = this.layout(layout), widget = this.widget(item.widget);
    return [
      for (final zone in on.zones)
        if (widget != null && _suits(widget, on, zone)) zone,
    ];
  }

  /// The widgets that can still be added, each with the zone it goes to: the
  /// largest it is made for.
  List<(PageWidget, String)> addable(String layout, List<PageItem> items) {
    if (items.length >= maxPageItems) return const [];
    final on = this.layout(layout);
    return [
      for (final widget in widgets)
        if (widget.id != PageWidget.photo || _photosOn(items) < maxPagePhotos)
          if (const [
                'cards',
                'body',
                'end',
                'start',
              ].where((zone) => _suits(widget, on, zone)).firstOrNull
              case final zone?)
            (widget, zone),
    ];
  }

  /// What a placeholder can have on a frame that [shows] these, with no more
  /// photos than there can be.
  List<PageWidget> choicesFor(
    ServerPage page,
    PageItem item,
    List<PageItem> shows,
  ) {
    final full =
        _photosOn(shows.where((i) => i.id != item.id)) >= maxPagePhotos;
    return [
      for (final w in widgets)
        if (_suits(w, layout(page.layout), item.zone) &&
            (w.id != PageWidget.photo || !full))
          w,
    ];
  }

  /// An item as a frame has it, null where it left the place empty. Like the
  /// server, it has the page's own where the other widget doesn't suit.
  PageItem? onSpot(ServerPage page, PageItem item, Spot? spot) {
    final other = spot?.widget;
    if (other != null && other != item.widget && item.zone != 'photo') {
      if (other == noWidget) return null;
      final widget = this.widget(other);
      if (widget == null || !_suits(widget, layout(page.layout), item.zone)) {
        return item;
      }
      return item.copyWith(widget: other, settings: {...spot!.settings});
    }
    return item.copyWith(settings: {...item.settings, ...?spot?.settings});
  }

  /// [page] as a frame with [spots] shows it, with placeholders still empty,
  /// but without the widgets the server no longer has: it would refuse those.
  ServerPage onPage(ServerPage page, Spots spots) => page.copyWith(
    settings: pageSettings(page, spots),
    items: [
      for (final item in page.items)
        if (onSpot(page, item, spots[item.id]) case final now?
            when widget(now.widget) != null || now.open && now.widget.isEmpty)
          now,
    ],
  );

  /// A first setup. Weather and events are left out as long as there is no
  /// place or calendar for them, and what is of Home Assistant without one;
  /// what to show of it is up to the owner.
  Spots firstSpots(ServerPage page, FrameData data) {
    final spots = <String, Spot>{};
    for (final item in page.items) {
      final widget = this.widget(item.widget);
      if (widget == null || item.id.isEmpty) continue;
      if (!offers(widget) ||
          widget.settings.any(
            (s) =>
                const {'place', 'calendar'}.contains(s.type) &&
                _known(s, data) == null,
          )) {
        spots[item.id] = (widget: noWidget, settings: const {});
        continue;
      }
      final own = settingsFor(widget, data);
      if (own.isNotEmpty) spots[item.id] = (widget: null, settings: own);
    }
    return spots;
  }

  /// A first setup on [page] for photos shown without one so far: as [style]
  /// had them, if there was anything on them.
  Spots spotsFor(ServerPage page, FrameData data, PictureStyle style) {
    final spots = firstSpots(page, data);
    if (!style.hasInfo) return spots;
    final had = {
      'core/date': style.date,
      'core/photo-date': style.photoDate,
      'core/weather': style.weather,
      'core/calendar': style.events,
    };
    return {
      ...spots,
      for (final item in page.items)
        if (item.id.isNotEmpty && had[item.widget] == false)
          item.id: (widget: noWidget, settings: const {}),
    };
  }

  /// What the items as a frame has them still lack.
  List<PageItem> unfinished(ServerPage page, Spots spots) => [
    for (final item in onPage(page, spots).items)
      if (missingOf(
        widget(item.widget)?.settings ?? const [],
        item.settings,
      ).isNotEmpty)
        item,
  ];
}

/// The spot for an item that is to have these settings: only what differs from
/// the page, so a change of the page still reaches the frame.
Spot spotWith(PageItem item, String widget, WidgetSettings settings) =>
    widget != item.widget
    ? (widget: widget, settings: settings)
    : (
        widget: null,
        settings: {
          for (final MapEntry(:key, :value) in settings.entries)
            if (jsonEncode(value ?? '') != jsonEncode(item.settings[key] ?? ''))
              key: value,
        },
      );

/// What a page can be looked at on, by name: the frames, or else a common one,
/// landscape and portrait.
Map<String, PagePanel> panelsOf(List<ServerFrame> frames) {
  PagePanel common(String orientation) => (
    width: 800,
    height: 480,
    orientation: orientation,
    displayType: 'spectra6',
  );
  return {
    for (final f in frames)
      if (panelOf(f) case final panel?) '${f.id}': panel,
    'landscape': common('landscape'),
    'portrait': common('portrait'),
  };
}

/// Null while the size of its panel isn't known.
PagePanel? panelOf(ServerFrame f) => f.width <= 0 || f.height <= 0
    ? null
    : (
        width: f.width,
        height: f.height,
        orientation: f.orientation,
        displayType: f.displayType,
      );

/// The key in [panels] of the one to look at a page on first: a frame that
/// shows it, or else the first.
String panelFor(Map<String, PagePanel> panels, List<PageFrame> shownOn) =>
    shownOn.map((f) => '${f.id}').where(panels.containsKey).firstOrNull ??
    panels.keys.first;

/// Width over height, as it hangs.
double shapeOf(PagePanel p) {
  final long = p.width > p.height ? p.width : p.height;
  final short = p.width > p.height ? p.height : p.width;
  return switch (p.orientation) {
    'portrait' => short / long,
    'landscape' => long / short,
    _ => p.width / p.height,
  };
}

PageItem _item(
  String zone,
  String id, {
  String size = '',
  String color = '',
  String accent = '',
  WidgetSettings settings = const {},
}) => PageItem(
  settings: settings,
  zone: zone,
  widget: 'core/$id',
  size: size,
  color: color,
  accentColor: accent,
);

/// Those to start from with the widgets [kit] has.
List<(ServerPage, String)> templatesWith(PageKit kit) => [
  for (final (page, about) in pageTemplates)
    if (page.html == null)
      (
        page.copyWith(
          items: [
            for (final item in page.items)
              if (kit.widget(item.widget) case final w? when kit.offers(w))
                item,
          ],
        ),
        about,
      )
    else if (kit.ownHtml)
      (page, about),
];

final _onPhoto = pageTemplates
    .map((t) => t.$1)
    .firstWhere((p) => p.layout == 'photo_overlay');

/// What a new page can start from, with a word about each.
final pageTemplates = <(ServerPage, String)>[
  (
    ServerPage(
      name: 'Day at a glance',
      layout: 'dashboard',
      items: [
        _item('cards', 'photo', size: 'large'),
        _item('cards', 'date', size: 'short'),
        _item(
          'cards',
          'weather',
          size: 'short',
          color: '#cce4fb',
          accent: 'blue',
        ),
        _item(
          'cards',
          'calendar',
          size: 'short',
          color: '#fcdcd2',
          accent: 'red',
          settings: {'max': 3},
        ),
        const PageItem(
          zone: 'cards',
          widget: 'core/ha-chart',
          size: 'short',
          color: '#dbefda',
          accentColor: 'green',
          settings: {'hours': 24},
        ),
      ],
    ),
    'A large photo, with what matters today on cards',
  ),
  (
    ServerPage(
      name: 'Photo with info panel',
      layout: 'side_panel',
      items: [
        _item('photo', 'photo'),
        _item('start', 'date'),
        _item('start', 'photo-date'),
        _item('start', 'weather'),
        _item('body', 'calendar'),
      ],
    ),
    'The date and what is on today, next to a photo',
  ),
  (
    ServerPage(
      name: 'Photo with info overlay',
      layout: 'photo_overlay',
      items: [
        _item('photo', 'photo'),
        _item('start', 'date'),
        _item('start', 'photo-date'),
        _item('start', 'calendar', settings: {'max': 3}),
        _item('end', 'weather'),
      ],
    ),
    'The date, the weather and what is on today in its corners',
  ),
  (
    ServerPage(
      name: 'Four photos',
      layout: 'dashboard',
      items: [for (var i = 0; i < 4; i++) _item('cards', 'photo')],
    ),
    'Four at a time, also from different sources',
  ),
  (
    const ServerPage(name: 'Empty page', layout: 'dashboard'),
    'Add the widgets you want',
  ),
  (
    const ServerPage(
      name: 'Your own HTML',
      layout: ServerPage.ownHtml,
      html: '''
<style>
  main {
    height: 100vh;
    padding: var(--padding);
    display: grid;
    gap: var(--padding);
    grid-template: auto minmax(0, 1fr) / 3fr 2fr;
  }
  h1 {
    grid-column: 1 / -1;
    font-size: var(--heading-size);
    color: var(--blue);
  }
  @media (orientation: portrait) {
    main {
      grid-template: auto 3fr 2fr / minmax(0, 1fr);
    }
  }
</style>
<main>
  <h1>Hello</h1>
  <widget id="photo" type="core/photo"></widget>
  <placeholder id="side" label="Beside the photo"></placeholder>
</main>
''',
    ),
    'Write how it looks, with placeholders each frame fills',
  ),
];

/// What a frame has on a page that was changed: without what it had for widgets
/// that others took the place of, as the server does too. What it has in a
/// placeholder itself stays.
Spots stillThere(Spots spots, List<PageItem> was, List<PageItem> now) => {
  for (final MapEntry(key: id, value: spot) in spots.entries)
    if (_stays(
      spot,
      was.where((i) => i.id == id).firstOrNull,
      now.where((i) => i.id == id).firstOrNull,
    ))
      id: spot,
};

bool _stays(Spot spot, PageItem? was, PageItem? now) =>
    was == null ||
    now == null ||
    was.widget == now.widget ||
    spot.widget != null && (now.open || spot.widget != noWidget);
