import 'dart:convert';
import 'dart:typed_data';

import 'page.dart';

/// Where a widget that somebody added to the server is from.
class WidgetOrigin {
  const WidgetOrigin({
    this.from = '',
    this.repo = '',
    this.ref = '',
    this.folder = '',
    this.commit = '',
  });

  /// github, zip, copy or folder
  final String from;
  final String repo, ref, folder, commit;

  bool get onGitHub => from == 'github';

  /// In words. Nobody has looked at those of others.
  String get label => switch (from) {
    'github' => 'From GitHub, not reviewed',
    'zip' => 'From a zip, not reviewed',
    'copy' => 'Yours',
    'agent' => 'Made by your AI agent, not reviewed',
    _ => 'From a folder on the server, not reviewed',
  };

  Uri _on(List<String> path) => Uri(
    scheme: 'https',
    host: 'github.com',
    pathSegments: [
      ...repo.split('/'),
      ...path,
      if (folder.isNotEmpty) ...folder.split('/'),
    ],
  );

  /// The code that was installed
  Uri get code => _on(['tree', commit]);

  /// What it was installed from, for a newer one
  Uri get address => _on([
    if (ref.isNotEmpty) ...['tree', ...ref.split('/')],
  ]);

  factory WidgetOrigin.fromJson(Map<String, dynamic> json) => WidgetOrigin(
    from: json['from'] as String? ?? '',
    repo: json['repo'] as String? ?? '',
    ref: json['ref'] as String? ?? '',
    folder: json['folder'] as String? ?? '',
    commit: json['commit'] as String? ?? '',
  );
}

List<String> _strings(Object? json) => [
  ...?(json as List?)?.whereType<String>(),
];

/// A widget that comes from somebody else, on the server or to be added.
class AddedWidget {
  const AddedWidget({
    required this.widget,
    this.version = '',
    required this.origin,
    this.reads = const [],
    this.pages = const [],
  });

  final PageWidget widget;
  final String version;
  final WidgetOrigin origin;

  /// What it gets to see, in words
  final List<String> reads;

  /// The names of the pages it is on
  final List<String> pages;

  String get title => '${widget.name} $version'.trim();

  factory AddedWidget.fromJson(Map<String, dynamic> json) => AddedWidget(
    widget: PageWidget.fromJson(json),
    version: json['version'] as String? ?? '',
    origin: WidgetOrigin.fromJson(
      (json['origin'] as Map?)?.cast<String, dynamic>() ?? const {},
    ),
    reads: _strings(json['reads']),
    pages: _strings(json['pages']),
  );
}

/// One that was looked at before it is installed.
typedef LookedAtWidget = ({
  AddedWidget widget,

  /// The one it would replace
  AddedWidget? installed,

  /// There is one that can't be used
  bool broken,
});

LookedAtWidget lookedAtWidgetFrom(Map<String, dynamic> json) => (
  widget: AddedWidget.fromJson({
    ...(json['widget'] as Map).cast<String, dynamic>(),
    'origin': json['origin'],
    'reads': json['reads'],
  }),
  installed: json['installed'] is Map
      ? AddedWidget.fromJson((json['installed'] as Map).cast())
      : null,
  broken: json['broken'] == true,
);

/// A widget with made-up data in one kind of space.
typedef WidgetPicture = ({String size, Uint8List image, List<String> problems});

List<WidgetPicture> widgetPicturesFrom(Object? json) => [
  for (final p in json as List? ?? const [])
    (
      size: (p as Map)['size'] as String? ?? '',
      image: base64Decode(p['image'] as String? ?? ''),
      problems: _strings(p['problems']),
    ),
];
