import 'package:flutter/material.dart';

/// The steps of setting up a frame as a list: finished ones on top with their
/// answers, the [current] one opened up as [child], the rest waiting below.
class SetupChecklist extends StatelessWidget {
  const SetupChecklist({
    super.key,
    required this.current,
    required this.answers,
    required this.child,
    this.onRename,
  });

  static const _todo = ['Find your frame', 'Name it', 'Connect it'];
  static const _finished = ['Frame', 'Name', 'Connection'];

  /// 0 to 3, which is all done
  final int current;

  /// What each finished step ended with; empty shows only its label
  final List<String> answers;
  final Widget child;
  final VoidCallback? onRename;

  @override
  Widget build(BuildContext context) {
    // The keyboard leaves no room for what comes later
    final typing = MediaQuery.viewInsetsOf(context).bottom > 0;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        for (var i = 0; i < current; i++) _done(context, i),
        if (current < _todo.length) _open(context),
        const SizedBox(height: 12),
        Expanded(child: child),
        if (!typing)
          for (var i = current + 1; i < _todo.length; i++) _later(context, i),
      ],
    );
  }

  Widget _row(IconData icon, Color color, Widget text, {Widget? trailing}) =>
      Padding(
        padding: const EdgeInsets.symmetric(vertical: 6),
        child: Row(
          children: [
            Icon(icon, color: color, size: 22),
            const SizedBox(width: 12),
            Expanded(child: text),
            ?trailing,
          ],
        ),
      );

  Widget _done(BuildContext context, int i) {
    final colors = Theme.of(context).colorScheme;
    final answer = answers[i];
    final edit = i == 1 ? onRename : null;
    final row = _row(
      Icons.check_circle,
      colors.primary,
      Text(
        answer.isEmpty ? _finished[i] : '${_finished[i]}: $answer',
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
      ),
      trailing: edit == null
          ? null
          : Icon(Icons.edit, size: 18, color: colors.outline),
    );
    return edit == null
        ? row
        : Tooltip(
            message: 'Rename',
            child: InkWell(onTap: edit, child: row),
          );
  }

  Widget _open(BuildContext context) => _row(
    Icons.radio_button_checked,
    Theme.of(context).colorScheme.primary,
    Text(_todo[current], style: Theme.of(context).textTheme.titleLarge),
  );

  Widget _later(BuildContext context, int i) {
    final color = Theme.of(context).colorScheme.outline;
    return _row(
      Icons.radio_button_unchecked,
      color,
      Text(_todo[i], style: TextStyle(color: color)),
    );
  }
}
