import 'package:flutter/material.dart';

/// Asks to pick one of [choices], which are given with what they are called.
/// Null if none was.
Future<T?> pickOne<T>(
  BuildContext context,
  String title,
  Map<T, String> choices,
  T current, {
  Map<T, String> about = const {},
  Map<T, IconData> icons = const {},
}) => showModalBottomSheet<T>(
  context: context,
  isScrollControlled: true,
  useSafeArea: true,
  builder: (context) => SafeArea(
    child: ListView(
      shrinkWrap: true,
      children: [
        ListTile(
          title: Text(title, style: Theme.of(context).textTheme.titleLarge),
        ),
        for (final MapEntry(:key, :value) in choices.entries)
          ListTile(
            leading: icons[key] == null ? null : Icon(icons[key]),
            title: Text(value),
            subtitle: about[key] == null ? null : Text(about[key]!),
            selected: key == current,
            trailing: key == current ? const Icon(Icons.check) : null,
            onTap: () => Navigator.pop(context, key),
          ),
      ],
    ),
  ),
);

/// Asks for any color, [initial] at first. Null if none was picked.
Future<Color?> pickColor(
  BuildContext context,
  Color initial, {
  bool gray = false,
}) => showModalBottomSheet<Color>(
  context: context,
  isScrollControlled: true,
  useSafeArea: true,
  builder: (_) => _ColorSheet(initial, gray: gray),
);

class _ColorSheet extends StatefulWidget {
  const _ColorSheet(this.initial, {required this.gray});

  final Color initial;

  /// Only how light it is, of a color without hue
  final bool gray;

  @override
  State<_ColorSheet> createState() => _ColorSheetState();
}

class _ColorSheetState extends State<_ColorSheet> {
  late var _color = HSVColor.fromColor(widget.initial);
  late final _code = TextEditingController(text: _written);

  String get _written => (_color.toColor().toARGB32() & 0xFFFFFF)
      .toRadixString(16)
      .padLeft(6, '0')
      .toUpperCase();

  @override
  void dispose() {
    _code.dispose();
    super.dispose();
  }

  void _slide(HSVColor color) => setState(() {
    _color = color;
    _code.text = _written;
  });

  /// White, black and grays have no hue to see
  HSVColor get _tinted {
    final c = _color;
    if (c.saturation > 0 && c.value > 0) return c;
    return c.withSaturation(0.5).withValue(c.value > 0 ? c.value : 0.8);
  }

  void _typed(String text) {
    final code = text.trim().replaceFirst('#', '');
    if (!RegExp(r'^[0-9a-fA-F]{6}$').hasMatch(code)) return;
    setState(
      () => _color = HSVColor.fromColor(
        Color(0xFF000000 | int.parse(code, radix: 16)),
      ),
    );
  }

  Widget _slider(
    String label,
    double value,
    double max,
    List<Color> track,
    ValueChanged<double> onChanged,
  ) => Row(
    children: [
      SizedBox(width: 88, child: Text(label)),
      Expanded(
        child: Stack(
          alignment: Alignment.center,
          children: [
            Container(
              height: 12,
              margin: const EdgeInsets.symmetric(horizontal: 24),
              decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(6),
                gradient: LinearGradient(colors: track),
              ),
            ),
            SliderTheme(
              data: SliderTheme.of(context).copyWith(
                activeTrackColor: Colors.transparent,
                inactiveTrackColor: Colors.transparent,
                trackHeight: 12,
              ),
              child: Slider(
                value: value,
                max: max,
                label: label,
                semanticFormatterCallback: (v) =>
                    '$label ${(100 * v / max).round()}%',
                onChanged: onChanged,
              ),
            ),
          ],
        ),
      ),
    ],
  );

  @override
  Widget build(BuildContext context) {
    final c = _color;
    return SingleChildScrollView(
      padding: EdgeInsets.fromLTRB(
        24,
        24,
        24,
        24 + MediaQuery.viewInsetsOf(context).bottom,
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(
            widget.gray ? 'Another gray' : 'Another color',
            style: Theme.of(context).textTheme.titleLarge,
          ),
          const SizedBox(height: 16),
          Container(
            height: 56,
            decoration: BoxDecoration(
              color: c.toColor(),
              borderRadius: BorderRadius.circular(12),
              border: Border.all(
                color: Theme.of(context).colorScheme.outlineVariant,
              ),
            ),
          ),
          const SizedBox(height: 12),
          if (!widget.gray) ...[
            _slider('Hue', c.hue, 360, [
              for (var hue = 0.0; hue <= 360; hue += 60)
                HSVColor.fromAHSV(1, hue, 1, 1).toColor(),
            ], (v) => _slide(_tinted.withHue(v))),
            _slider('Saturation', c.saturation, 1, [
              c.withSaturation(0).toColor(),
              c.withSaturation(1).toColor(),
            ], (v) => _slide(c.withSaturation(v))),
          ],
          _slider('Brightness', c.value, 1, [
            Colors.black,
            c.withValue(1).toColor(),
          ], (v) => _slide(c.withValue(v))),
          if (!widget.gray) ...[
            const SizedBox(height: 8),
            TextField(
              controller: _code,
              autocorrect: false,
              decoration: const InputDecoration(
                labelText: 'Color code',
                prefixText: '#',
                border: OutlineInputBorder(),
              ),
              onChanged: _typed,
            ),
          ],
          const SizedBox(height: 16),
          FilledButton(
            onPressed: () => Navigator.pop(context, c.toColor()),
            child: Text(widget.gray ? 'Use this gray' : 'Use this color'),
          ),
        ],
      ),
    );
  }
}
