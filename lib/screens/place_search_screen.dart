import 'dart:async';

import 'package:flutter/material.dart';

import '../models/server.dart';
import '../services/server_client.dart';
import '../widgets/page_scaffold.dart';

/// Finds a place for the weather by name, or takes its coordinates. Pops with
/// it.
class PlaceSearchScreen extends StatefulWidget {
  const PlaceSearchScreen({
    super.key,
    required this.search,
    this.latitude,
    this.longitude,
  });

  /// Null if the server can't look for one
  final Future<List<WeatherPlace>?> Function(String name) search;

  /// The one set now
  final double? latitude;
  final double? longitude;

  @override
  State<PlaceSearchScreen> createState() => _PlaceSearchScreenState();
}

class _PlaceSearchScreenState extends State<PlaceSearchScreen> {
  late final _latitude = TextEditingController(
    text: widget.latitude?.toString() ?? '',
  );
  late final _longitude = TextEditingController(
    text: widget.longitude?.toString() ?? '',
  );
  Timer? _typing;
  String _name = '';
  List<WeatherPlace>? _found;
  String? _error;
  bool _busy = false;
  bool _byHand = false;

  @override
  void dispose() {
    _typing?.cancel();
    _latitude.dispose();
    _longitude.dispose();
    super.dispose();
  }

  void _typed(String name) {
    _typing?.cancel();
    _name = name.trim();
    if (_name.isEmpty) return setState(() => _busy = false);
    _typing = Timer(const Duration(milliseconds: 500), _look);
  }

  Future<void> _look() async {
    _typing?.cancel();
    final name = _name;
    if (name.isEmpty) return;
    setState(() {
      _busy = true;
      _error = null;
    });
    List<WeatherPlace>? found;
    String? error;
    var able = true;
    try {
      found = await widget.search(name);
      able = found != null;
    } catch (e) {
      error = e is ServerException ? e.message : '$e';
    }
    // Typed on meanwhile
    if (!mounted || name != _name) return;
    setState(() {
      _busy = false;
      _found = found;
      _error = able
          ? error
          : 'Your server is too old to look for places. Enter where it is, or '
                'update the server.';
      _byHand |= !able;
    });
  }

  /// A coordinate within [most] degrees of 0. Commas are common, too.
  static double? _degrees(String text, double most) {
    final v = double.tryParse(text.trim().replaceFirst(',', '.'));
    return v == null || v.abs() > most ? null : v;
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context), found = _found;
    final latitude = _degrees(_latitude.text, 90);
    final longitude = _degrees(_longitude.text, 180);
    return PageScaffold(
      appBar: AppBar(title: const Text('Weather for')),
      body: ListView(
        padding: const EdgeInsets.symmetric(vertical: 8),
        children: [
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16),
            child: TextField(
              autofocus: true,
              textInputAction: TextInputAction.search,
              textCapitalization: TextCapitalization.words,
              decoration: InputDecoration(
                hintText: 'City or town',
                prefixIcon: const Icon(Icons.search),
                suffixIcon: _busy
                    ? const Padding(
                        padding: EdgeInsets.all(14),
                        child: SizedBox.square(
                          dimension: 20,
                          child: CircularProgressIndicator(strokeWidth: 2),
                        ),
                      )
                    : null,
                border: const OutlineInputBorder(),
              ),
              onChanged: _typed,
              onSubmitted: (_) => _look(),
            ),
          ),
          if (_error case final error?)
            Padding(padding: const EdgeInsets.all(16), child: Text(error))
          else if (found != null && found.isEmpty)
            const Padding(
              padding: EdgeInsets.all(16),
              child: Text('No place found with this name.'),
            )
          else
            for (final place in found ?? const <WeatherPlace>[])
              ListTile(
                title: Text(place.name),
                subtitle: Text(
                  {
                    place.region,
                    place.country,
                  }.where((s) => s.isNotEmpty).join(', '),
                ),
                onTap: () => Navigator.pop(context, place),
              ),
          const SizedBox(height: 8),
          if (!_byHand)
            Center(
              child: TextButton(
                onPressed: () => setState(() => _byHand = true),
                child: const Text('Enter coordinates instead'),
              ),
            )
          else
            Padding(
              padding: const EdgeInsets.all(16),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                spacing: 12,
                children: [
                  for (final (label, text, value) in [
                    ('Latitude', _latitude, latitude),
                    ('Longitude', _longitude, longitude),
                  ])
                    TextField(
                      controller: text,
                      keyboardType: const TextInputType.numberWithOptions(
                        decimal: true,
                        signed: true,
                      ),
                      decoration: InputDecoration(
                        labelText: label,
                        errorText: text.text.isEmpty || value != null
                            ? null
                            : 'Between ${label == 'Latitude' ? '-90 and 90' : '-180 and 180'}',
                        border: const OutlineInputBorder(),
                      ),
                      onChanged: (_) => setState(() {}),
                    ),
                  FilledButton(
                    onPressed: latitude == null || longitude == null
                        ? null
                        : () => Navigator.pop<WeatherPlace>(context, (
                            name:
                                '${latitude.toStringAsFixed(2)}, '
                                '${longitude.toStringAsFixed(2)}',
                            region: '',
                            country: '',
                            latitude: latitude,
                            longitude: longitude,
                          )),
                    child: const Text('Use this place'),
                  ),
                ],
              ),
            ),
          if (found != null && found.isNotEmpty)
            Padding(
              padding: const EdgeInsets.all(16),
              child: Text(
                'Places and weather from Open-Meteo',
                textAlign: TextAlign.center,
                style: theme.textTheme.bodySmall?.copyWith(
                  color: theme.colorScheme.onSurfaceVariant,
                ),
              ),
            ),
        ],
      ),
    );
  }
}
