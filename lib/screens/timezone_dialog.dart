import 'package:flutter/material.dart';

import '../services/phone_timezone.dart';

/// Picks a time zone by name; pops with it, or null when cancelled.
class TimezoneDialog extends StatefulWidget {
  const TimezoneDialog({super.key, required this.selected});

  final String selected;

  @override
  State<TimezoneDialog> createState() => _TimezoneDialogState();
}

class _TimezoneDialogState extends State<TimezoneDialog> {
  String _query = '';

  @override
  Widget build(BuildContext context) {
    final zones = searchZones(_query);
    return AlertDialog(
      title: const Text('Time zone'),
      content: SizedBox(
        width: double.maxFinite,
        child: Column(
          children: [
            TextField(
              decoration: const InputDecoration(
                hintText: 'Search for a city',
                prefixIcon: Icon(Icons.search),
              ),
              onChanged: (v) => setState(() => _query = v),
            ),
            const SizedBox(height: 8),
            Expanded(
              child: ListView.builder(
                itemCount: zones.length,
                itemBuilder: (context, i) => ListTile(
                  title: Text(zones[i].replaceAll('_', ' ')),
                  selected: zones[i] == widget.selected,
                  onTap: () => Navigator.pop(context, zones[i]),
                ),
              ),
            ),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('Cancel'),
        ),
      ],
    );
  }
}
