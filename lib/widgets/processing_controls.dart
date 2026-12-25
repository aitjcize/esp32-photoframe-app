import 'package:flutter/material.dart';

import '../services/epaper/processing_settings.dart';
import '../services/epaper/presets.dart';

const _about = {
  'balanced': 'For most photos',
  'dynamic': 'More contrast and color',
  'vivid': 'Strong colors',
  'soft': 'Gentle, with smooth gradients',
  'grayscale': 'For black and white',
};

/// What a preset is called.
String presetName(String? preset) =>
    preset == null ? 'Custom' : preset[0].toUpperCase() + preset.substring(1);

/// Chooses how a picture is made to suit the panel: a preset, or each part.
class ProcessingControls extends StatelessWidget {
  const ProcessingControls({
    super.key,
    required this.params,
    required this.grayscale,
    required this.onChanged,
  });

  final ProcessingParams params;

  /// Whether the panel is, for which saturation does nothing
  final bool grayscale;

  /// Called while a slider moves, too
  final ValueChanged<ProcessingParams> onChanged;

  @override
  Widget build(BuildContext context) {
    final p = params, preset = presetOf(p);
    final theme = Theme.of(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text('Processing preset', style: theme.textTheme.titleSmall),
        const SizedBox(height: 8),
        Wrap(
          spacing: 8,
          children: [
            // All on any panel: they differ in contrast and exposure too
            for (final MapEntry(key: name, value: values) in presets.entries)
              FilterChip(
                label: Text(presetName(name)),
                selected: preset == name,
                onSelected: (_) => onChanged(values),
              ),
            FilterChip(
              label: const Text('Custom'),
              selected: preset == null,
              onSelected: null,
            ),
          ],
        ),
        Text(
          _about[preset] ?? 'Changed by you',
          style: theme.textTheme.bodySmall?.copyWith(
            color: theme.colorScheme.onSurfaceVariant,
          ),
        ),
        const SizedBox(height: 16),
        _slider(
          context,
          'Exposure',
          p.exposure,
          0.5,
          2,
          (v) => p.copyWith(exposure: v),
        ),
        if (!grayscale)
          _slider(
            context,
            'Saturation',
            p.saturation,
            0,
            2,
            (v) => p.copyWith(saturation: v),
          ),
        _choice(context, 'Tone mapping', p.toneMode, const {
          ToneMode.contrast: 'Contrast',
          ToneMode.scurve: 'S-curve',
        }, (v) => p.copyWith(toneMode: v)),
        const SizedBox(height: 8),
        if (p.toneMode == ToneMode.contrast)
          _slider(
            context,
            'Contrast',
            p.contrast,
            0.5,
            2,
            (v) => p.copyWith(contrast: v),
          )
        else ...[
          _slider(
            context,
            'Strength',
            p.strength,
            0,
            1,
            (v) => p.copyWith(strength: v),
          ),
          _slider(
            context,
            'Shadow boost',
            p.shadowBoost,
            -1,
            1,
            (v) => p.copyWith(shadowBoost: v),
          ),
          _slider(
            context,
            'Highlight compress',
            p.highlightCompress,
            0, // None, as some frames have
            5,
            (v) => p.copyWith(highlightCompress: v),
          ),
          _slider(
            context,
            'Midpoint',
            p.midpoint,
            0.3,
            0.7,
            (v) => p.copyWith(midpoint: v),
          ),
        ],
        SwitchListTile(
          title: const Text('Compress dynamic range'),
          subtitle: const Text('Fit the brightness to what the panel can show'),
          value: p.compressDynamicRange,
          contentPadding: EdgeInsets.zero,
          onChanged: (v) => onChanged(p.copyWith(compressDynamicRange: v)),
        ),
        _choice(context, 'Dithering algorithm', p.ditherAlgorithm, const {
          DitherAlgorithm.floydSteinberg: 'Floyd-Steinberg',
          DitherAlgorithm.stucki: 'Stucki',
          DitherAlgorithm.burkes: 'Burkes',
          DitherAlgorithm.sierra: 'Sierra',
        }, (v) => p.copyWith(ditherAlgorithm: v)),
        const SizedBox(height: 8),
        _choice(context, 'Color matching', p.colorMethod, const {
          ColorMethod.rgb: 'RGB',
          ColorMethod.lab: 'LAB',
        }, (v) => p.copyWith(colorMethod: v)),
      ],
    );
  }

  Widget _slider(
    BuildContext context,
    String label,
    double value,
    double min,
    double max,
    ProcessingParams Function(double) changed,
  ) {
    final theme = Theme.of(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          children: [
            Text(label, style: theme.textTheme.bodyMedium),
            Text(value.toStringAsFixed(2), style: theme.textTheme.bodySmall),
          ],
        ),
        Slider(
          // The web page or a server may have set more
          value: value.clamp(min, max),
          min: min,
          max: max,
          label: label,
          onChanged: (v) => onChanged(changed(v)),
        ),
      ],
    );
  }

  Widget _choice<T>(
    BuildContext context,
    String label,
    T value,
    Map<T, String> options,
    ProcessingParams Function(T) changed,
  ) => Row(
    mainAxisAlignment: MainAxisAlignment.spaceBetween,
    children: [
      Flexible(
        child: Text(label, style: Theme.of(context).textTheme.bodyMedium),
      ),
      DropdownButton<T>(
        value: value,
        underline: const SizedBox(),
        items: [
          for (final MapEntry(:key, :value) in options.entries)
            DropdownMenuItem(value: key, child: Text(value)),
        ],
        onChanged: (v) {
          if (v != null) onChanged(changed(v));
        },
      ),
    ],
  );
}
