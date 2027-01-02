import 'dart:convert';

import 'package:http/http.dart' as http;

/// Some of the widgets and layouts a server has, as it lists them.
const fakeWidgets = {
  'widgets': [
    {
      'id': 'core/photo',
      'name': 'Photo',
      'description': 'Your photos',
      'sizes': ['photo', 'card'],
      'edge': true,
      'settings': [
        {
          'key': 'photos',
          'type': 'photos',
          'label': 'Photos',
          'required': true,
        },
        {
          'key': 'taken',
          'type': 'switch',
          'label': 'When the photo was taken',
          'sizes': ['card'],
        },
        {
          'key': 'format',
          'type': 'date_format',
          'label': 'Date format',
          'default': 'Jan 02, 2006',
          'sizes': ['card'],
          'with': 'taken',
        },
      ],
    },
    {
      'id': 'core/date',
      'name': 'Date',
      'description': 'The day it is',
      'sizes': ['strip', 'overlay', 'card'],
      'color': 'red',
      'accent': 'Weekday',
      'settings': [
        {'key': 'format', 'type': 'date_format', 'label': 'Format'},
      ],
    },
    {
      'id': 'core/weather',
      'name': 'Weather',
      'description': 'The weather today',
      'sizes': ['strip', 'overlay', 'card'],
      'settings': [
        {'key': 'place', 'type': 'place', 'label': 'Place', 'required': true},
        {
          'key': 'unit',
          'type': 'choice',
          'label': 'Unit',
          'options': ['Celsius', 'Fahrenheit'],
          'default': 'Celsius',
        },
      ],
    },
    {
      'id': 'core/calendar',
      'name': 'Calendar',
      'description': 'What is on today',
      'sizes': ['panel', 'card'],
      'settings': [
        {
          'key': 'calendar',
          'type': 'calendar',
          'label': 'Calendar',
          'required': true,
        },
        {
          'key': 'max',
          'type': 'number',
          'label': 'Events to show',
          'auto': true,
          'min': 0,
          'max': 10,
          'default': 5,
        },
      ],
    },
    {
      'id': 'core/ha-values',
      'name': 'Values',
      'description': 'Sensors of Home Assistant',
      'sizes': ['card'],
      'settings': [
        {'key': 'title', 'type': 'text', 'label': 'Title', 'required': true},
        {
          'key': 'hours',
          'type': 'number',
          'label': 'Hours',
          'min': 1,
          'max': 48,
        },
        {'key': 'large', 'type': 'switch', 'label': 'Large numbers'},
        {
          'key': 'entities',
          'type': 'ha_entity',
          'label': 'Sensors',
          'domain': ['sensor'],
          'multiple': true,
          'required': true,
        },
      ],
    },
  ],
  'layouts': [
    {
      'id': 'dashboard',
      'zones': ['cards'],
      'sizes': {'cards': 'card'},
    },
    {
      'id': 'side_panel',
      'zones': ['photo', 'start', 'body'],
      'sizes': {'photo': 'photo', 'start': 'strip', 'body': 'panel'},
    },
    {
      'id': 'photo_overlay',
      'zones': ['photo', 'start', 'end'],
      'sizes': {'photo': 'photo', 'start': 'overlay', 'end': 'overlay'},
      'settings': [
        {
          'key': 'backdrop',
          'type': 'choice',
          'label': 'Backdrop',
          'options': ['None', 'Medium', 'Strong'],
          'default': 'Medium',
        },
      ],
    },
    {
      'id': 'html',
      'zones': ['cards', 'strip'],
      'sizes': {'cards': 'card', 'strip': 'strip'},
    },
  ],
};

/// A page with one of each of [widgets], in the zone given.
Map<String, Object?> fakePage(
  int id,
  String name, {
  String layout = 'dashboard',
  List<(String id, String zone, String widget)> items = const [],
  List<Map<String, Object?>> devices = const [],
}) => {
  'id': id,
  'name': name,
  'layout': layout,
  'items': [
    for (final (id, zone, widget) in items)
      {
        'id': id,
        'zone': zone,
        'widget': widget,
        'settings': <String, Object?>{},
      },
  ],
  'devices': devices,
};

/// A picture of one pixel
final _pixel = base64Encode(
  base64Decode(
    'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNk+M9QDwADhgGAWjR9awAAAABJRU5ErkJggg==',
  ),
);

/// What is in a page of HTML, each with an ID there.
List<Map<String, Object?>> itemsIn(String html) => [
  for (final tag in RegExp('<(widget|placeholder) ([^>]*)>').allMatches(html))
    if ({
          for (final a in RegExp('(\\w+)="([^"]*)"').allMatches(tag[2]!))
            a[1]!: a[2]!,
        }
        case final has)
      {
        'id': has['id'],
        'zone': 'cards',
        'widget': has['type'] ?? '',
        'open': tag[1] == 'placeholder',
        'label': has['label'],
        'settings': <String, Object?>{},
      },
];

/// What a widget looks like with made-up data
final fakeWidgetPictures = [
  {'size': 'card', 'image': _pixel},
  {
    'size': 'strip',
    'image': _pixel,
    'problems': ['Its text is cut off'],
  },
];

/// What a server draws of the page in [asked]: its items side by side.
Map<String, Object?> fakePreview(Map<dynamic, dynamic> asked) {
  final page = asked['page'] as Map;
  final items = page['items'] as List? ?? itemsIn(page['html'] as String);
  return {
    if (page['html'] != null) 'items': items,
    'image': _pixel,
    'width': 800,
    'height': 480,
    'old': false,
    'boxes': [
      for (final (i, item) in items.indexed)
        {
          'item': i,
          'x': i * 800 / items.length,
          'y': 0,
          'width': 800 / items.length,
          'height': 480,
          'text': '${(item as Map)['widget']}',
          if (items.length > 4) 'cut': true,
        },
    ],
  };
}

http.Response jsonAnswer(Object? body, [int status = 200]) =>
    http.Response(jsonEncode(body), status);

/// The page a photo sent to a frame would be shown on.
Map<String, Object?> fakePushPreview(Map<dynamic, dynamic> asked) => {
  'page': 'Morning',
  'image': _pixel,
  'old': asked['fresh'] != true,
};
