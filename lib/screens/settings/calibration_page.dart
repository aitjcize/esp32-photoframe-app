import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../providers/device_provider.dart';
import '../../services/stored_settings.dart';
import '../../services/epaper/calibration.dart';
import '../../services/epaper/panel.dart';
import '../../widgets/dialogs.dart';
import '../../widgets/page_scaffold.dart';
import '../../widgets/settings_group.dart';
import 'processing_page.dart' show sayIfSaved;

/// Changes what the open frame's colors, or grays, were measured to look like:
/// its pictures are made by that.
class CalibrationPage extends StatefulWidget {
  const CalibrationPage({super.key});

  @override
  State<CalibrationPage> createState() => _CalibrationPageState();
}

class _CalibrationPageState extends State<CalibrationPage> {
  late final DeviceProvider _provider = context.read<DeviceProvider>();
  late final String _type = _provider.displayType;
  late final bool _gray = grayLevelsOf(_type) != null;

  /// As the frame has it, null until it told
  Calibration? _saved;
  final _fields = <String, TextEditingController>{};
  String? _error;
  bool _saving = false;

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void dispose() {
    for (final field in _fields.values) {
      field.dispose();
    }
    super.dispose();
  }

  Future<void> _load() async {
    setState(() => _error = null);
    if (_provider.paletteSettings == null && _provider.stored == null) {
      await _provider.refreshSettings();
      if (!mounted) return;
    }
    // A server that has none yet may not know the panel either
    if (_provider.paletteSettings == null &&
        (_provider.stored == null || _type.isEmpty)) {
      return setState(
        () => _error = _provider.stored == null
            ? 'The frame did not say what its colors look like.'
            : 'Your server does not know this frame\'s colors yet. Wake the '
                  'frame to change them.',
      );
    }
    final saved = calibrationFrom(_provider.paletteSettings, _type);
    setState(() {
      _saved = saved;
      for (final MapEntry(:key, :value) in saved.entries) {
        _fields[key] = TextEditingController(text: _written(value));
      }
    });
  }

  /// The frame keeps them less exactly than it sends them: 0.65 comes back as
  /// 0.649999976
  static String _written(num value) =>
      value is int ? '$value' : '${double.parse(value.toStringAsFixed(4))}';

  /// What is entered for [key], null if that can't be.
  num? _entered(String key) {
    final text = _fields[key]!.text.trim();
    if (!_gray) {
      final value = int.tryParse(text);
      return value != null && value >= 0 && value <= 255 ? value : null;
    }
    // A comma is what many keyboards have for it
    final value = double.tryParse(text.replaceFirst(',', '.'));
    final (:min, :max) = grayLimits[key]!;
    return value != null && value >= min && value <= max ? value : null;
  }

  /// All that is entered, null while some of it can't be.
  Calibration? get _all {
    final all = <String, num>{};
    for (final key in _fields.keys) {
      final value = _entered(key);
      if (value == null) return null;
      all[key] = value;
    }
    return _gray && all['black_y']! >= all['white_y']! ? null : all;
  }

  bool get _changed =>
      _fields.entries.any((e) => e.value.text != _written(_saved![e.key]!));

  void _reset() => setState(() {
    for (final MapEntry(:key, :value) in usualCalibration(_type).entries) {
      _fields[key]!.text = _written(value);
    }
  });

  Future<void> _save(Calibration all) async {
    setState(() => _saving = true);
    final problem = await _provider.updateCalibration(
      calibrationJson(all, _type),
    );
    if (!mounted) return;
    setState(() {
      _saving = false;
      if (problem != null && problem is! KeptOnServerException) return;
      _saved = all;
      for (final MapEntry(:key, :value) in all.entries) {
        _fields[key]!.text = _written(value);
      }
    });
    sayIfSaved(context, _provider, problem);
  }

  Future<void> _leave() async {
    final leave = await confirm(
      context,
      title: 'Discard your changes?',
      text: 'What you changed here has not been saved.',
      yes: 'Discard',
    );
    if (leave && mounted) Navigator.pop(context);
  }

  @override
  Widget build(BuildContext context) {
    final known = _saved != null;
    final changed = known && _changed, all = known ? _all : null;
    return PopScope(
      canPop: !changed && !_saving,
      onPopInvokedWithResult: (popped, _) {
        if (!popped && !_saving) _leave();
      },
      child: PageScaffold(
        appBar: AppBar(
          title: const Text('Calibration'),
          actions: [
            if (known)
              TextButton(
                onPressed: _saving ? null : _reset,
                child: const Text('Reset'),
              ),
          ],
        ),
        body: _error != null
            ? LoadProblem(_error!, onRetry: _load)
            : !known
            ? const Center(child: CircularProgressIndicator())
            : AbsorbPointer(
                absorbing: _saving,
                child: ListView(
                  padding: const EdgeInsets.symmetric(vertical: 8),
                  children: [
                    Padding(
                      padding: const EdgeInsets.fromLTRB(20, 0, 20, 16),
                      child: Text(
                        _gray
                            ? 'How bright black and white look on your panel, '
                                  'from 0 to 1. Pictures are made to suit that.'
                            : 'What each color looks like on your panel. '
                                  'Pictures are made to suit that.',
                      ),
                    ),
                    SettingsGroup(
                      children: _gray
                          ? [
                              _number('black_y', 'Black luminance (Y)'),
                              _number('white_y', 'White luminance (Y)'),
                              _number('gamma', 'Mid-tone gamma'),
                            ]
                          : [for (final ink in inksOf(_type)) _color(ink)],
                    ),
                  ],
                ),
              ),
        bottomNavigationBar: !known
            ? null
            : SafeArea(
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(16, 8, 16, 8),
                  child: FilledButton(
                    onPressed: changed && all != null && !_saving
                        ? () => _save(all)
                        : null,
                    child: Text(_saving ? 'Saving…' : 'Save'),
                  ),
                ),
              ),
      ),
    );
  }

  Widget _field(String key, String label, {String? name, String? problem}) =>
      TextField(
        key: ValueKey(key),
        controller: _fields[key],
        keyboardType: TextInputType.numberWithOptions(decimal: _gray),
        decoration: InputDecoration(
          label: Text(label, semanticsLabel: name),
          isDense: true,
          border: const OutlineInputBorder(),
          errorText: problem,
        ),
        onChanged: (_) => setState(() {}),
      );

  Widget _number(String key, String label) {
    final (:min, :max) = grayLimits[key]!;
    String short(double v) => v == v.roundToDouble() ? '${v.round()}' : '$v';
    final black = _entered('black_y'), white = _entered('white_y');
    return Padding(
      padding: const EdgeInsets.all(16),
      child: _field(
        key,
        label,
        problem: _entered(key) == null
            ? 'Between ${short(min)} and ${short(max)}'
            : key == 'white_y' && black != null && black >= white!
            ? 'White has to be brighter than black'
            : null,
      ),
    );
  }

  Widget _color(String ink) {
    final name = ink[0].toUpperCase() + ink.substring(1);
    final parts = [
      for (final part in ['r', 'g', 'b']) _entered('$ink.$part'),
    ];
    final [r, g, b] = parts;
    return Padding(
      padding: const EdgeInsets.all(16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        spacing: 12,
        children: [
          Row(
            spacing: 12,
            children: [
              Container(
                width: 28,
                height: 28,
                decoration: BoxDecoration(
                  color: r == null || g == null || b == null
                      ? null
                      : Color.fromARGB(255, r.toInt(), g.toInt(), b.toInt()),
                  borderRadius: BorderRadius.circular(6),
                  border: Border.all(
                    color: Theme.of(context).colorScheme.outlineVariant,
                  ),
                ),
              ),
              Text(name, style: Theme.of(context).textTheme.titleSmall),
            ],
          ),
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            spacing: 12,
            children: [
              for (final (i, (part, label)) in const [
                ('r', 'Red'),
                ('g', 'Green'),
                ('b', 'Blue'),
              ].indexed)
                Expanded(
                  child: _field(
                    '$ink.$part',
                    label,
                    name: '$label of $ink',
                    problem: parts[i] == null ? '0 to 255' : null,
                  ),
                ),
            ],
          ),
        ],
      ),
    );
  }
}
