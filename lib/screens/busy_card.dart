import 'package:flutter/material.dart';

/// A spinner with what it is waiting for, for a dialog.
class BusyCard extends StatelessWidget {
  const BusyCard({super.key, required this.text, this.action});

  final String text;

  /// A button below the text.
  final Widget? action;

  @override
  Widget build(BuildContext context) => Center(
    child: Card(
      child: Padding(
        padding: const EdgeInsets.all(32),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const CircularProgressIndicator(),
            const SizedBox(height: 16),
            Text(text, textAlign: TextAlign.center),
            if (action case final action?) ...[
              const SizedBox(height: 8),
              action,
            ],
          ],
        ),
      ),
    ),
  );
}
