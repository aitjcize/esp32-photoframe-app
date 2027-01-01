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
      ],
    },
    {
      'id': 'core/date',
      'name': 'Date',
      'description': 'The day it is',
      'sizes': ['strip', 'overlay', 'card'],
      'color': 'red',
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

/// What a server draws of the page in [asked]: its items side by side.
Map<String, Object?> fakePreview(Map<dynamic, dynamic> asked) {
  final items = (asked['page'] as Map)['items'] as List;
  return {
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
        },
    ],
  };
}

http.Response jsonAnswer(Object? body, [int status = 200]) =>
    http.Response(jsonEncode(body), status);
