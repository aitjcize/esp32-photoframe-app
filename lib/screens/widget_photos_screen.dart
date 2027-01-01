import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../models/server.dart';
import '../providers/server_provider.dart';
import '../services/cron.dart';
import '../services/pages.dart';
import '../services/server_sources.dart';
import '../widgets/dialogs.dart';
import '../widgets/page_scaffold.dart';
import '../widgets/server_source_fields.dart';

/// Chooses where the [photos] in one place of a page come from, as for a
/// schedule. Pops with them.
class WidgetPhotosScreen extends StatefulWidget {
  const WidgetPhotosScreen({super.key, required this.title, this.photos});

  final String title;
  final Map<String, dynamic>? photos;

  @override
  State<WidgetPhotosScreen> createState() => _WidgetPhotosScreenState();
}

class _WidgetPhotosScreenState extends State<WidgetPhotosScreen> {
  ServerSources? _sources;
  Set<String> _makers = const {};
  late ServerPick _pick;
  String? _error;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    setState(() => _error = null);
    try {
      final (sources, makers) = await context.read<ServerProvider>().use((
        c,
      ) async {
        final accounts = c.connections(), albums = c.allAlbums();
        final makers = c.pictureMakers();
        await Future.wait<Object?>([accounts, albums, makers]);
        return (
          ServerSources(connections: await accounts, albums: await albums),
          await makers,
        );
      });
      if (!mounted) return;
      setState(() {
        _sources = sources;
        _makers = makers;
        _pick = pickFrom(sources, widget.photos, makers);
      });
    } catch (e) {
      if (mounted) setState(() => _error = reasonOf(e));
    }
  }

  String? get _problem {
    if (ServerSources.usesWeb(_pick)) {
      return addressProblem(_pick.addresses ?? '');
    }
    return ServerSources.usesAi(_pick) && _pick.prompt.text.trim().isEmpty
        ? 'Describe the pictures'
        : null;
  }

  @override
  Widget build(BuildContext context) {
    final sources = _sources;
    return PageScaffold(
      appBar: AppBar(
        title: Text(widget.title),
        actions: [
          TextButton(
            onPressed: sources == null || _problem != null
                ? null
                : () => Navigator.pop(context, photosFrom(sources, _pick)),
            child: const Text('Done'),
          ),
        ],
      ),
      body: _error != null
          ? LoadProblem(_error!, onRetry: _load)
          : sources == null
          ? const Center(child: CircularProgressIndicator())
          : ListView(
              padding: const EdgeInsets.all(16),
              children: [
                DropdownButtonFormField<String>(
                  initialValue: _pick.source,
                  isExpanded: true,
                  decoration: const InputDecoration(
                    labelText: 'Source',
                    border: OutlineInputBorder(),
                  ),
                  items: [
                    for (final MapEntry(:key, :value)
                        in sources.sources(_pick.source).entries)
                      DropdownMenuItem(value: key, child: Text(value)),
                  ],
                  onChanged: (source) => setState(() => _pick.source = source!),
                ),
                ServerSourceFields(
                  key: ValueKey(_pick.source),
                  sources: sources,
                  makers: _makers,
                  pick: _pick,
                  onChanged: () => setState(() {}),
                ),
              ],
            ),
    );
  }
}
