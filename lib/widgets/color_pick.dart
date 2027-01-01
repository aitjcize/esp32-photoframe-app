import 'package:flutter/material.dart';

import '../services/pages.dart';
import 'sheets.dart';

/// A row of the colors something on a card can have, and any other.
class ColorPick extends StatelessWidget {
  const ColorPick({
    super.key,
    required this.label,
    required this.value,
    required this.onChanged,
    this.automatic = false,
    this.note,
  });

  final String label;

  /// One of [cardColors], any as #rrggbb, or '' where it can be [automatic]
  final String value;
  final bool automatic;
  final ValueChanged<String> onChanged;
  final String? note;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context), colors = theme.colorScheme;
    final paint = cardPaint(value), own = value.startsWith('#');
    Widget swatch(
      String name,
      Color paint,
      bool on,
      VoidCallback onTap, [
      Widget? child,
    ]) => Semantics(
      button: true,
      selected: on,
      label: '$label: $name',
      excludeSemantics: true,
      child: Tooltip(
        message: name,
        child: InkResponse(
          onTap: onTap,
          radius: 24,
          // All nine beside each other on a phone, and tall enough to hit
          child: SizedBox(
            width: 38,
            height: 48,
            child: Center(
              child: Container(
                width: 32,
                height: 32,
                alignment: Alignment.center,
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  color: paint,
                  border: Border.all(
                    color: on ? colors.primary : colors.outline,
                    width: on ? 4 : 1,
                  ),
                ),
                child: child,
              ),
            ),
          ),
        ),
      ),
    );
    return Container(
      width: double.infinity, // Else a list centers it
      padding: const EdgeInsets.fromLTRB(16, 12, 8, 8),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(label),
          Wrap(
            children: [
              if (automatic)
                swatch(
                  'Automatic',
                  colors.surface,
                  value.isEmpty,
                  () => onChanged(''),
                  const Text('A', textScaler: TextScaler.noScaling),
                ),
              for (final MapEntry(:key, value: (name, paint))
                  in cardColors.entries)
                swatch(name, paint, value == key, () => onChanged(key)),
              swatch(
                'Another color',
                own ? paint : colors.surface,
                own,
                () async {
                  final picked = await pickColor(context, paint);
                  if (picked != null && context.mounted) {
                    onChanged(hexOf(picked));
                  }
                },
                Icon(
                  Icons.colorize,
                  size: 16,
                  color: !own
                      ? colors.onSurface
                      : ThemeData.estimateBrightnessForColor(paint) ==
                            Brightness.dark
                      ? Colors.white
                      : Colors.black,
                ),
              ),
            ],
          ),
          if (note != null)
            Text(
              note!,
              style: theme.textTheme.bodySmall?.copyWith(
                color: colors.onSurfaceVariant,
              ),
            ),
        ],
      ),
    );
  }
}
