import 'package:flutter/material.dart';

import '../services/epaper/panel.dart' show grayLevelsOf;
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
    this.none = false,
    this.displayType = '',
    this.note,
  });

  final String label;

  /// One of [cardColors], any as #rrggbb, or '' where it can be [automatic] or
  /// [none]
  final String value;
  final bool automatic;
  final bool none;

  /// Of the panel it is seen on, which can have only some colors
  final String displayType;
  final ValueChanged<String> onChanged;
  final String? note;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context), colors = theme.colorScheme;
    final offered = colorsFor(displayType);
    final gray = grayLevelsOf(displayType) != null;
    final own = value.isNotEmpty && !offered.containsKey(value);
    final paint = gray ? grayAt(grayOf(cardPaint(value))) : cardPaint(value);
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
              if (automatic || none)
                swatch(
                  none ? 'None' : 'Automatic',
                  colors.surface,
                  value.isEmpty,
                  () => onChanged(''),
                  none
                      ? const Icon(Icons.block, size: 18)
                      : const Text('A', textScaler: TextScaler.noScaling),
                ),
              for (final MapEntry(:key, value: (name, paint))
                  in offered.entries)
                swatch(name, paint, value == key, () => onChanged(key)),
              swatch(
                gray ? 'Another gray' : 'Another color',
                own ? paint : colors.surface,
                own,
                () async {
                  final picked = await pickColor(context, paint, gray: gray);
                  if (picked != null && context.mounted) {
                    // The ends of the grays are White and Black themselves
                    final same = offered.entries
                        .where((one) => gray && one.value.$2 == picked)
                        .firstOrNull;
                    onChanged(same?.key ?? hexOf(picked));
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
