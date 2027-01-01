import 'package:flutter/material.dart';

import '../services/cron.dart';
import '../services/server_sources.dart';
import 'picture_maker_fields.dart';
import 'web_addresses.dart';

/// Which of a source's photos [pick] shows: the albums and their order, or
/// what to make or where to fetch it. Changes [pick] itself.
class ServerSourceFields extends StatelessWidget {
  const ServerSourceFields({
    super.key,
    required this.sources,
    required this.makers,
    required this.pick,
    required this.onChanged,
  });

  final ServerSources sources;

  /// The services the server can make pictures with
  final Set<String> makers;
  final ServerPick pick;
  final VoidCallback onChanged;

  void _change(VoidCallback change) {
    change();
    onChanged();
  }

  @override
  Widget build(BuildContext context) {
    final albums = sources.albumsFor(pick);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (ServerSources.usesAi(pick)) ...[
          const SizedBox(height: 12),
          FramePromptFields(
            makers: makers,
            prompt: pick.prompt,
            onChanged: (prompt) => _change(() => pick.prompt = prompt),
          ),
        ],
        if (ServerSources.usesWeb(pick)) ...[
          const SizedBox(height: 12),
          if (pick.addresses case final addresses?)
            WebAddressesField(
              text: addresses,
              onChanged: (text) => _change(() => pick.addresses = text),
            )
          else
            const Text(oldServerAddresses),
        ],
        if (sources.ordered(pick)) ...[
          if (albums.isNotEmpty) ...[
            const SizedBox(height: 8),
            Wrap(
              spacing: 6,
              children: [
                FilterChip(
                  label: const Text('All photos'),
                  selected: sources.showsAll(pick),
                  onSelected: (_) => _change(() => sources.showAll(pick)),
                ),
                for (final album in albums)
                  FilterChip(
                    label: Text(
                      pick.source.startsWith('any:') &&
                              album.connection.isNotEmpty
                          ? '${album.connection} · ${album.name}'
                          : album.name,
                    ),
                    selected: pick.albums.contains(album.id),
                    onSelected: (on) => _change(
                      () => on
                          ? pick.albums.add(album.id)
                          : pick.albums.remove(album.id),
                    ),
                  ),
              ],
            ),
          ],
          const SizedBox(height: 12),
          DropdownButtonFormField<String>(
            initialValue: pick.order,
            isExpanded: true,
            decoration: const InputDecoration(
              labelText: 'Order',
              border: OutlineInputBorder(),
            ),
            items: const [
              DropdownMenuItem(value: 'random', child: Text('Random')),
              DropdownMenuItem(
                value: 'oldest_first',
                child: Text('Oldest first'),
              ),
              DropdownMenuItem(
                value: 'newest_first',
                child: Text('Newest first'),
              ),
            ],
            onChanged: (order) => _change(() => pick.order = order!),
          ),
          if (pick.collage case final collage?)
            SwitchListTile(
              contentPadding: EdgeInsets.zero,
              title: const Text('Collage'),
              subtitle: const Text(
                'Two portrait photos share a wide space, and two landscape '
                'photos a tall one',
              ),
              value: collage,
              onChanged: (on) => _change(() => pick.collage = on),
            ),
        ],
      ],
    );
  }
}
