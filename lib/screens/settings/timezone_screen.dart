import 'package:flutter/material.dart';

import '../../data/timezones.dart';
import '../../services/phone_timezone.dart';
import '../../services/timezone_label.dart';
import '../../widgets/page_scaffold.dart';

typedef _City = ({String name, String region, String rule});

/// Every zone under the city it is named after, by name
final List<_City> _cities = [
  for (final MapEntry(key: name, value: rule) in {
    ...timezones,
    for (final alias in zoneAliases.entries) alias.key: timezones[alias.value]!,
  }.entries)
    (
      name: name.split('/').last.replaceAll('_', ' '),
      region: name.startsWith('Etc/') || !name.contains('/')
          ? ''
          : name.split('/').first,
      rule: rule,
    ),
]..sort((a, b) => a.name.compareTo(b.name));

/// Picks a time zone by city. Pops with the rule the frame stores for it.
class TimezoneScreen extends StatefulWidget {
  const TimezoneScreen({super.key, required this.current});

  /// The rule the frame has, which may be one that no city here goes by
  final String current;

  @override
  State<TimezoneScreen> createState() => _TimezoneScreenState();
}

class _TimezoneScreenState extends State<TimezoneScreen> {
  String _query = '';
  String? _phoneRule;

  @override
  void initState() {
    super.initState();
    phoneTimezoneRule().then((rule) {
      if (mounted) setState(() => _phoneRule = rule);
    });
  }

  @override
  Widget build(BuildContext context) {
    final quiet = Theme.of(context).textTheme.bodyMedium?.copyWith(
      color: Theme.of(context).colorScheme.onSurfaceVariant,
    );
    final query = _query.trim(), lower = query.toLowerCase();
    final found = [
      for (final c in _cities)
        if (c.name.toLowerCase().contains(lower)) c,
    ];
    // For who knows it: a rule itself, such as CST-8
    final typedRule = found.isEmpty ? timezoneLabel(query) : null;
    final phone = _phoneRule;
    String label(String rule) => timezoneLabel(rule) ?? rule;

    return PageScaffold(
      appBar: AppBar(title: const Text('Time zone')),
      body: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 8, 16, 8),
            child: TextField(
              autocorrect: false,
              decoration: const InputDecoration(
                hintText: 'Search for a city',
                prefixIcon: Icon(Icons.search),
                border: OutlineInputBorder(),
              ),
              onChanged: (v) => setState(() => _query = v),
            ),
          ),
          if (query.isEmpty) ...[
            if (widget.current.isNotEmpty)
              Padding(
                padding: const EdgeInsets.fromLTRB(20, 4, 20, 4),
                child: Text(
                  'The frame uses ${label(widget.current)}',
                  style: quiet,
                ),
              ),
            if (phone != null && phone != widget.current)
              ListTile(
                leading: const Icon(Icons.smartphone),
                title: const Text("Use this phone's time zone"),
                subtitle: Text(label(phone)),
                onTap: () => Navigator.pop(context, phone),
              ),
          ],
          Expanded(
            child: typedRule != null
                ? ListTile(
                    title: Text('Use "$query"'),
                    subtitle: Text(typedRule),
                    onTap: () => Navigator.pop(context, query),
                  )
                : found.isEmpty
                ? Padding(
                    padding: const EdgeInsets.all(20),
                    child: Text(
                      'No such city here. Try a larger one near it.',
                      style: quiet,
                    ),
                  )
                : ListView.builder(
                    itemCount: found.length,
                    itemBuilder: (context, i) {
                      final city = found[i];
                      return ListTile(
                        title: Text(city.name),
                        subtitle: Text(
                          [
                            if (city.region.isNotEmpty) city.region,
                            label(city.rule),
                          ].join(' \u2022 '),
                        ),
                        trailing: city.rule == widget.current
                            ? const Icon(Icons.check)
                            : null,
                        onTap: () => Navigator.pop(context, city.rule),
                      );
                    },
                  ),
          ),
        ],
      ),
    );
  }
}
