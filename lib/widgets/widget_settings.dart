import 'dart:async';

import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../models/page.dart';
import '../models/server.dart';
import '../providers/server_provider.dart';
import '../screens/entity_screen.dart';
import '../screens/place_search_screen.dart';
import '../screens/widget_photos_screen.dart';
import '../services/go_date.dart';
import '../services/pages.dart';
import '../services/server_sources.dart';
import 'dialogs.dart';
import 'sheets.dart';

/// The settings of a widget, a field for each as the server has them. Give it
/// a key of the widget it is for.
class WidgetSettingsFields extends StatefulWidget {
  const WidgetSettingsFields({
    super.key,
    required this.settings,
    required this.values,
    required this.onChanged,
    this.missing = const {},
  });

  final List<WidgetSetting> settings;
  final WidgetSettings values;
  final ValueChanged<WidgetSettings> onChanged;

  /// The keys of those to point out as missing
  final Set<String> missing;

  @override
  State<WidgetSettingsFields> createState() => _WidgetSettingsFieldsState();
}

class _WidgetSettingsFieldsState extends State<WidgetSettingsFields> {
  late final ServerProvider _server = context.read<ServerProvider>();

  /// What IDs and coordinates stand for, where the server told
  final _names = <String, String>{};
  bool _asking = false;

  @override
  void initState() {
    super.initState();
    for (final s in widget.settings) {
      if (s.type == 'ha_entity' && _entities(s).isNotEmpty) {
        unawaited(_nameEntities(s));
      }
      if (s.type == 'calendar') unawaited(_nameCalendar(s));
    }
  }

  void _set(WidgetSetting s, Object? value) =>
      widget.onChanged({...widget.values, s.key: value});

  List<String> _entities(WidgetSetting s) => switch (widget.values[s.key]) {
    final List<dynamic> all => [...all.whereType<String>()],
    final String one when one.isNotEmpty => [one],
    _ => const [],
  };

  Future<void> _nameEntities(WidgetSetting s) async {
    try {
      final (connected: _, :entities) = await _server.use(
        (c) => c.homeEntities(s.domain),
      );
      if (!mounted) return;
      setState(() => _names.addAll({for (final e in entities) e.id: e.name}));
    } catch (e) {
      debugPrint('Entities: $e');
    }
  }

  Map<dynamic, dynamic> _calendar(WidgetSetting s) =>
      widget.values[s.key] is Map ? widget.values[s.key] as Map : const {};

  Future<void> _nameCalendar(WidgetSetting s) async {
    final id = _calendar(s)['id'], account = _calendar(s)['connection_id'];
    if (id is! String || id.isEmpty || account is! num) return;
    try {
      final all = await _server.use((c) => c.calendars(account.toInt()));
      if (!mounted) return;
      setState(() => _names.addAll({for (final c in all) c.id: c.name}));
    } catch (e) {
      debugPrint('Calendars: $e');
    }
  }

  Future<void> _choosePlace(WidgetSetting s) async {
    final now = widget.values[s.key];
    final place = await Navigator.push<WeatherPlace>(
      context,
      MaterialPageRoute(
        fullscreenDialog: true,
        builder: (_) => PlaceSearchScreen(
          search: (name) => _server.use((c) => c.places(name)),
          latitude: now is Map ? (now['lat'] as num?)?.toDouble() : null,
          longitude: now is Map ? (now['lon'] as num?)?.toDouble() : null,
        ),
      ),
    );
    if (place == null || !mounted) return;
    _set(s, {
      'lat': place.latitude,
      'lon': place.longitude,
      if (place.name.isNotEmpty) 'name': place.name,
    });
  }

  Future<void> _chooseCalendar(WidgetSetting s) async {
    setState(() => _asking = true);
    try {
      final accounts = [
        for (final a in await _server.use((c) => c.connections()))
          if (a.source == 'google_calendar' && a.connected) a,
      ];
      if (!mounted) return;
      if (accounts.isEmpty) {
        return say(
          context,
          'Add a Google account in the settings of your server first.',
        );
      }
      Object? problem;
      final found = <int, List<ServerCalendar>>{};
      await Future.wait([
        for (final a in accounts)
          _server
              .use((c) => c.calendars(a.id))
              .then<void>((all) => found[a.id] = all)
              .catchError((Object e) => problem = e),
      ]);
      if (!mounted) return;
      if (found.isEmpty && problem != null) throw problem!;
      String called(ServerConnection a, String name) =>
          accounts.length > 1 ? '$name · ${a.name}' : name;
      final choices = <(int, String), String>{
        for (final a in accounts) ...{
          (a.id, ''): called(a, 'Main calendar'),
          for (final c in found[a.id] ?? const <ServerCalendar>[])
            (a.id, c.id): called(a, c.name),
        },
      };
      final now = _calendar(s);
      final picked = await pickOne<(int, String)>(context, s.label, choices, (
        (now['connection_id'] as num?)?.toInt() ?? accounts.first.id,
        now['id'] as String? ?? '',
      ));
      if (picked == null || !mounted) return;
      _names[picked.$2] = choices[picked]!;
      _set(s, {'id': picked.$2, 'connection_id': picked.$1});
    } catch (e) {
      if (mounted) say(context, reasonOf(e));
    } finally {
      if (mounted) setState(() => _asking = false);
    }
  }

  Future<void> _chooseEntities(WidgetSetting s) async {
    final picked = await Navigator.push<List<HomeEntity>>(
      context,
      MaterialPageRoute(
        fullscreenDialog: true,
        builder: (_) => EntityScreen(setting: s, picked: _entities(s)),
      ),
    );
    if (picked == null || !mounted) return;
    _names.addAll({for (final e in picked) e.id: e.name});
    final ids = [for (final e in picked) e.id];
    _set(s, s.multiple ? ids : ids.firstOrNull);
  }

  Future<void> _choosePhotos(WidgetSetting s) async {
    final now = widget.values[s.key];
    final picked = await Navigator.push<Map<String, dynamic>>(
      context,
      MaterialPageRoute(
        fullscreenDialog: true,
        builder: (_) => WidgetPhotosScreen(
          title: s.label,
          photos: now is Map ? now.cast<String, dynamic>() : null,
        ),
      ),
    );
    if (picked != null && mounted) _set(s, picked);
  }

  Future<void> _chooseFormat(WidgetSetting s) async {
    final now = _valueOf(s) as String? ?? '', today = DateTime.now();
    final picked = await pickOne(context, s.label, {
      for (final f in {...dateFormats, now}) f: todayIn(f, today),
    }, now);
    if (picked != null && mounted) _set(s, picked);
  }

  Future<void> _chooseOption(WidgetSetting s) async {
    final picked = await pickOne(context, s.label, {
      if (!s.required && s.initial == null) '': 'None',
      for (final option in s.options) option: option,
    }, _valueOf(s) as String? ?? '');
    if (picked != null && mounted) _set(s, picked.isEmpty ? null : picked);
  }

  Future<void> _chooseNumber(WidgetSetting s) async {
    final picked = await pickOne(context, s.label, {
      for (var n = 0; n <= (s.max ?? 0); n++) n: _number(n),
    }, (_valueOf(s) as num? ?? 0).toInt());
    if (picked != null && mounted) _set(s, picked);
  }

  String _number(num n) => n == 0 ? 'Automatic' : '$n';

  /// One that was never set has its default, one that was emptied has none
  Object? _valueOf(WidgetSetting s) =>
      widget.values.containsKey(s.key) ? widget.values[s.key] : s.initial;

  /// Whether the switch it goes with, if any, is on
  bool _matters(WidgetSetting s) {
    final on = widget.settings.where((one) => one.key == s.goesWith);
    return on.isEmpty || _valueOf(on.first) == true;
  }

  String? _problem(WidgetSetting s) {
    if (widget.missing.contains(s.key)) return 'Needed for this widget';
    final wrong = s.type == 'number'
        ? numberProblem(s, widget.values[s.key])
        : '';
    return wrong.isEmpty ? null : wrong;
  }

  /// Opens something to choose [s] with, and says what was.
  Widget _tile(
    WidgetSetting s,
    String? now,
    Future<void> Function(WidgetSetting) choose,
  ) {
    final problem = _problem(s), colors = Theme.of(context).colorScheme;
    return ListTile(
      title: Text(s.label),
      subtitle: Text(
        problem ?? now ?? (s.hint.isEmpty ? 'Not chosen' : s.hint),
        maxLines: 2,
        overflow: TextOverflow.ellipsis,
        style: problem == null ? null : TextStyle(color: colors.error),
      ),
      trailing: const Icon(Icons.chevron_right),
      onTap: _asking ? null : () => choose(s),
    );
  }

  Widget _field(WidgetSetting s) {
    final value = _valueOf(s);
    switch (s.type) {
      case 'number' when s.auto:
        return _tile(s, _number(value as num? ?? 0), _chooseNumber);
      case 'switch':
        return SwitchListTile(
          title: Text(s.label),
          subtitle: s.hint.isEmpty ? null : Text(s.hint),
          value: value == true,
          onChanged: (on) => _set(s, on),
        );
      case 'choice':
        return _tile(s, value is String ? value : null, _chooseOption);
      case 'date_format':
        return _tile(
          s,
          todayIn(value as String? ?? '', DateTime.now()),
          _chooseFormat,
        );
      case 'place':
        final place = value is Map ? value : null;
        final lat = place?['lat'], lon = place?['lon'];
        final name = place?['name'];
        return _tile(
          s,
          lat is num && lon is num
              ? name is String && name.isNotEmpty
                    ? name
                    : '${lat.toStringAsFixed(2)}, ${lon.toStringAsFixed(2)}'
              : null,
          _choosePlace,
        );
      case 'calendar':
        final id = value is Map ? '${value['id'] ?? ''}' : null;
        return _tile(s, switch (id) {
          null => null,
          '' => 'Main calendar',
          _ => _names[id] ?? id,
        }, _chooseCalendar);
      case 'ha_entity':
        final ids = _entities(s);
        return _tile(
          s,
          ids.isEmpty ? null : ids.map((id) => _names[id] ?? id).join(', '),
          _chooseEntities,
        );
      case 'photos':
        return _tile(
          s,
          value is Map && value['source'] is String
              ? ServerSources.kindOf(value['source'] as String)
              : null,
          _choosePhotos,
        );
    }
    final number = s.type == 'number';
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 12, 16, 12),
      child: TextFormField(
        initialValue: value == null ? '' : '$value',
        keyboardType: number
            ? const TextInputType.numberWithOptions(signed: true, decimal: true)
            : null,
        decoration: InputDecoration(
          labelText: s.label,
          helperText: s.hint.isEmpty ? null : s.hint,
          helperMaxLines: 3,
          errorText: _problem(s),
          border: const OutlineInputBorder(),
        ),
        onChanged: (text) => _set(s, number ? num.tryParse(text.trim()) : text),
      ),
    );
  }

  @override
  Widget build(BuildContext context) => Card(
    margin: EdgeInsets.zero,
    clipBehavior: Clip.antiAlias,
    child: Column(
      children: [
        for (final (index, s) in widget.settings.where(_matters).indexed) ...[
          if (index > 0) const Divider(height: 1, indent: 16),
          KeyedSubtree(key: ValueKey(s.key), child: _field(s)),
        ],
      ],
    ),
  );
}
