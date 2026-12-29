import 'package:flutter/material.dart';

import '../models/device.dart';

/// How full a frame's battery is, as an icon and in percent.
class BatteryLabel extends StatelessWidget {
  const BatteryLabel(this.battery, {super.key, this.iconSize = 14, this.style});

  final FrameBattery battery;
  final double iconSize;
  final TextStyle? style;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final color = battery.low ? scheme.error : scheme.onSurfaceVariant;
    return Semantics(
      label: 'Battery ${battery.level}%${battery.charging ? ', charging' : ''}',
      excludeSemantics: true,
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(
            batteryIcon(battery.level, charging: battery.charging),
            size: iconSize,
            color: color,
          ),
          const SizedBox(width: 5),
          Text(
            '${battery.level}%',
            style: (style ?? Theme.of(context).textTheme.bodySmall)?.copyWith(
              color: color,
            ),
          ),
        ],
      ),
    );
  }
}

IconData batteryIcon(int level, {required bool charging}) => charging
    ? Icons.battery_charging_full
    : level > 75
    ? Icons.battery_full
    : level > 50
    ? Icons.battery_5_bar
    : level > 25
    ? Icons.battery_3_bar
    : Icons.battery_1_bar;
