import 'dart:async';

import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../models/server.dart';
import '../providers/server_provider.dart';
import '../services/go_date.dart';
import '../services/server_client.dart';
import '../widgets/frame_picture.dart';
import '../widgets/page_scaffold.dart';
import '../widgets/settings_group.dart';
import '../widgets/style_preview.dart';
import 'place_search_screen.dart';

/// How the PhotoFrame server lays out the pictures of one frame: what it
/// writes on them, where, and whether it puts two together.
class PictureStyleScreen extends StatefulWidget {
  const PictureStyleScreen({super.key, required this.frame});

  final ServerFrame frame;

  @override
  State<PictureStyleScreen> createState() => _PictureStyleScreenState();
}

class _PictureStyleScreenState extends State<PictureStyleScreen> {
  late final ServerProvider _server = context.read<ServerProvider>();
  late final Uri? _address = _server.address;

  /// Null until the server has told
  ServerFrame? _frame;
  PictureStyle _style = const PictureStyle();

  /// As the server last took it
  PictureStyle _saved = const PictureStyle();
  List<ServerConnection> _accounts = const [];
  ImageProvider? _photo;
  String? _error;

  int _saves = 0;
  Future<void> _saving = Future.value();

  /// Those named here: the server keeps only where it is, and an ID
  String? _placeName;
  String? _calendarName;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    setState(() => _error = null);
    try {
      final (frame, accounts, photo) = await _server.use(at: _address, (
        c,
      ) async {
        final frames = c.frames(), accounts = c.connections();
        await Future.wait<Object?>([frames, accounts]);
        final frame = (await frames)
            .where((f) => f.id == widget.frame.id)
            .firstOrNull;
        // Until the frame has one
        ImageProvider photo = const AssetImage('assets/sample.jpg');
        if (frame != null && frame.photoAt.isNotEmpty) {
          photo = CachedNetworkImageProvider(
            c.framePhotoUrl(frame),
            headers: c.imageHeaders,
          );
        }
        return (frame, await accounts, photo);
      });
      if (!mounted) return;
      setState(() {
        _frame = frame;
        if (frame == null) {
          _error = 'This frame is no longer on your PhotoFrame server.';
          return;
        }
        _style = _saved = frame.style;
        _accounts = [
          for (final a in accounts)
            if (a.source == 'google_calendar') a,
        ];
        _photo = photo;
      });
      if (_style.events) unawaited(_nameCalendar());
    } catch (e) {
      if (mounted) setState(() => _error = _reason(e));
    }
  }

  static String _reason(Object error) =>
      error is ServerException ? error.message : '$error';

  void _say(String text) {
    if (!mounted) return;
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(text)));
  }

  /// Shows [changes] at once and saves them, one after another.
  void _change(Map<String, Object?> changes) {
    final messenger = ScaffoldMessenger.of(context);
    final style = _style.changed(changes);
    setState(() => _style = style);
    _saves++;
    _saving = _saving.then((_) async {
      var failed = false;
      try {
        await _server.use(
          at: _address,
          (c) => c.updateFrame(widget.frame, changes),
        );
        _saved = _saved.changed(changes);
      } catch (e) {
        failed = true;
        // Also once the page is closed: it showed the change
        messenger
          ..hideCurrentSnackBar()
          ..showSnackBar(SnackBar(content: Text('Not saved: ${_reason(e)}')));
      }
      _saves--;
      if (mounted && (failed || _saves == 0)) {
        setState(() {
          if (_saves > 0) return;
          final was = _style;
          _style = _saved;
          // The names are of what was chosen
          if (was.latitude != _saved.latitude ||
              was.longitude != _saved.longitude) {
            _placeName = null;
          }
          if (was.calendar != _saved.calendar ||
              was.calendarAccount != _saved.calendarAccount) {
            _calendarName = null;
            if (_saved.events) unawaited(_nameCalendar());
          }
        });
      }
    });
  }

  Future<T?> _choose<T>(String title, Map<T, String> choices, T current) =>
      showModalBottomSheet<T>(
        context: context,
        isScrollControlled: true,
        useSafeArea: true,
        builder: (context) => SafeArea(
          child: ListView(
            shrinkWrap: true,
            children: [
              ListTile(
                title: Text(
                  title,
                  style: Theme.of(context).textTheme.titleLarge,
                ),
              ),
              for (final MapEntry(:key, :value) in choices.entries)
                ListTile(
                  title: Text(value),
                  selected: key == current,
                  trailing: key == current ? const Icon(Icons.check) : null,
                  onTap: () => Navigator.pop(context, key),
                ),
            ],
          ),
        ),
      );

  /// Shows the weather of a place to be chosen.
  Future<void> _choosePlace() async {
    final place = await Navigator.push<WeatherPlace>(
      context,
      MaterialPageRoute(
        fullscreenDialog: true,
        builder: (_) => PlaceSearchScreen(
          search: (name) =>
              _server.use(at: _address, (client) => client.places(name)),
          latitude: _style.hasPlace ? _style.latitude : null,
          longitude: _style.hasPlace ? _style.longitude : null,
        ),
      ),
    );
    if (place == null || !mounted) return;
    // The server takes 0 for none
    double off(double v) => v == 0 ? 0.0001 : v;
    _placeName = place.name.isEmpty ? null : place.name;
    _change({
      'show_weather': true,
      'weather_lat': off(place.latitude),
      'weather_lon': off(place.longitude),
    });
  }

  /// The calendars of every account that tells, by account. Fails if none
  /// does.
  Future<List<(ServerConnection, ServerCalendar)>> _calendars() async {
    Object? problem;
    final all = <(ServerConnection, ServerCalendar)>[];
    await Future.wait([
      for (final account in _accounts)
        _server
            .use(at: _address, (c) => c.calendars(account.id))
            .then((found) => all.addAll(found.map((c) => (account, c))))
            .catchError((Object e) => problem = e),
    ]);
    if (all.isEmpty && problem != null) throw problem!;
    return all;
  }

  /// The account a frame's calendar is of, if it doesn't say: as the server
  /// takes it.
  int get _usualAccount =>
      (_accounts.where((a) => a.enabled && a.connected).firstOrNull ??
              _accounts.first)
          .id;

  bool _isShown(ServerConnection account, ServerCalendar calendar) =>
      calendar.id == _style.calendar &&
      account.id == (_style.calendarAccount ?? _usualAccount);

  Future<void> _nameCalendar() async {
    try {
      final shown = (await _calendars())
          .where((c) => _isShown(c.$1, c.$2))
          .firstOrNull;
      if (mounted) setState(() => _calendarName = shown?.$2.name);
    } catch (e) {
      debugPrint('Calendars: $e');
    }
  }

  bool _asking = false;

  /// Shows the events of a calendar: the one [last] chosen or, of several, one
  /// to be chosen.
  Future<void> _chooseCalendar() async {
    setState(() => _asking = true);
    try {
      final all = await _calendars();
      if (!mounted) return;
      if (all.isEmpty) return _say('This Google account has no calendars.');
      final several = _accounts.length > 1;
      final chosen = all.length == 1
          ? 0
          : await _choose<int>('Calendar', {
              for (final (i, (account, calendar)) in all.indexed)
                i: several
                    ? '${calendar.name} · ${account.name}'
                    : calendar.name,
            }, all.indexWhere((c) => _isShown(c.$1, c.$2)));
      if (chosen == null || !mounted) return;
      final (account, calendar) = all[chosen];
      _calendarName = calendar.name;
      _change({
        'show_calendar': true,
        'calendar_connection_id': account.id,
        'calendar_id': calendar.id,
      });
    } catch (e) {
      _say(_reason(e));
    } finally {
      if (mounted) setState(() => _asking = false);
    }
  }

  @override
  Widget build(BuildContext context) => PageScaffold(
    appBar: AppBar(title: const Text('Picture style')),
    body: switch (_frame) {
      _ when _error != null => Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            spacing: 8,
            children: [
              Text(_error!, textAlign: TextAlign.center),
              FilledButton(onPressed: _load, child: const Text('Try again')),
            ],
          ),
        ),
      ),
      null => const Center(child: CircularProgressIndicator()),
      final frame => _settings(frame),
    },
  );

  Widget _settings(ServerFrame frame) {
    final theme = Theme.of(context), style = _style;
    final layouts = {
      PictureStyle.overlay: 'Overlay',
      if (frame.portrait || style.layout == PictureStyle.infoStrip)
        PictureStyle.infoStrip: 'Info strip',
      if (!frame.portrait || style.layout == PictureStyle.sidePanel)
        PictureStyle.sidePanel: 'Side panel',
    };
    final now = DateTime.now();
    return Column(
      children: [
        // Stays in sight while the settings scroll
        Container(
          height: 232,
          width: double.infinity,
          padding: const EdgeInsets.fromLTRB(24, 8, 24, 16),
          child: FramePicture(
            child: StylePreview(frame: frame, style: style, photo: _photo),
          ),
        ),
        Expanded(
          child: ListView(
            padding: const EdgeInsets.only(top: 4, bottom: 24),
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(20, 0, 20, 16),
                child: Text(
                  frame.showsPage
                      ? 'For photos from your server that are not on a page, '
                            'from the next one on. A page has a look of its '
                            'own.'
                      : 'For every picture from your server, from the next one '
                            'on. Weather and events here are examples.',
                  textAlign: TextAlign.center,
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: theme.colorScheme.onSurfaceVariant,
                  ),
                ),
              ),
              SettingsGroup(
                title: 'Overlay',
                children: [
                  SwitchListTile(
                    title: const Text("Today's date"),
                    value: style.date,
                    onChanged: (on) => _change({'show_date': on}),
                  ),
                  SwitchListTile(
                    title: const Text('When the photo was taken'),
                    value: style.photoDate,
                    onChanged: (on) => _change({'show_photo_date': on}),
                  ),
                  if (style.date || style.photoDate)
                    ListTile(
                      title: const Text('Date format'),
                      subtitle: Text(
                        style.date
                            ? todayIn(style.dateFormat, now)
                            : photoDateIn(style.dateFormat, now),
                      ),
                      trailing: const Icon(Icons.chevron_right),
                      onTap: () async {
                        final format = await _choose('Date format', {
                          for (final f in {...dateFormats, style.dateFormat})
                            f: todayIn(f, now),
                        }, style.dateFormat);
                        if (format != null) _change({'date_format': format});
                      },
                    ),
                  SwitchListTile(
                    title: const Text('Weather'),
                    value: style.weather,
                    onChanged: (on) => on && !style.hasPlace
                        ? _choosePlace()
                        : _change({'show_weather': on}),
                  ),
                  if (style.weather)
                    ListTile(
                      title: const Text('Weather for'),
                      subtitle: Text(
                        !style.hasPlace
                            ? 'Not chosen'
                            : _placeName ??
                                  '${style.latitude.toStringAsFixed(2)}, '
                                      '${style.longitude.toStringAsFixed(2)}',
                      ),
                      trailing: const Icon(Icons.chevron_right),
                      onTap: _choosePlace,
                    ),
                  SwitchListTile(
                    title: const Text('Calendar events'),
                    subtitle: _accounts.isEmpty
                        ? const Text(
                            'Sign in to Google Calendar on the web page of '
                            'your server first',
                          )
                        : null,
                    value: style.events,
                    onChanged: _asking || (_accounts.isEmpty && !style.events)
                        ? null
                        : (on) => on && style.calendar.isEmpty
                              ? _chooseCalendar()
                              : _change({'show_calendar': on}),
                  ),
                  if (style.events && _accounts.isNotEmpty) ...[
                    ListTile(
                      title: const Text('Calendar'),
                      subtitle: Text(
                        style.calendar.isEmpty
                            ? 'Not chosen'
                            : _calendarName ?? style.calendar,
                      ),
                      trailing: const Icon(Icons.chevron_right),
                      onTap: _asking ? null : _chooseCalendar,
                    ),
                    ListTile(
                      title: const Text('Events to show'),
                      subtitle: Text(
                        style.maxEvents == 0
                            ? 'Automatic'
                            : '${style.maxEvents}',
                      ),
                      trailing: const Icon(Icons.chevron_right),
                      onTap: () async {
                        final most = await _choose('Events to show', {
                          0: 'Automatic',
                          for (var i = 1; i <= 10; i++) i: '$i',
                        }, style.maxEvents);
                        if (most != null) {
                          _change({'max_calendar_events': most});
                        }
                      },
                    ),
                  ],
                ],
              ),
              if (style.hasInfo)
                SettingsGroup(
                  title: 'Layout',
                  children: [
                    Padding(
                      padding: const EdgeInsets.all(12),
                      child: SizedBox(
                        width: double.infinity,
                        child: SegmentedButton<String>(
                          showSelectedIcon: false,
                          segments: [
                            for (final MapEntry(:key, :value)
                                in layouts.entries)
                              ButtonSegment(value: key, label: Text(value)),
                          ],
                          selected: {
                            layouts.containsKey(style.layout)
                                ? style.layout
                                : PictureStyle.overlay,
                          },
                          onSelectionChanged: (v) =>
                              _change({'layout': v.single}),
                        ),
                      ),
                    ),
                  ],
                ),
              // Newer servers have it with each photo source, but the frame's
              // own is not chosen in the app
              if (frame.hasCollage)
                SettingsGroup(
                  title: 'Photos',
                  children: [
                    SwitchListTile(
                      title: const Text('Collage'),
                      subtitle: Text(
                        '${frame.hasPages ? "For the frame's usual photos: p" : 'P'}uts '
                        'two ${frame.portrait ? 'landscape' : 'portrait'} '
                        'photos together so that they fill the frame.',
                      ),
                      value: style.collage,
                      onChanged: (on) => _change({'enable_collage': on}),
                    ),
                  ],
                ),
            ],
          ),
        ),
      ],
    );
  }
}
