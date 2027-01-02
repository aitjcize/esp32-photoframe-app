import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';

/// The HTML of a page with the numbers of its lines, the one at [wrong] marked.
/// A long line goes on below, without a number.
class HtmlField extends StatefulWidget {
  const HtmlField({
    super.key,
    required this.controller,
    required this.focusNode,
    required this.onChanged,
    this.wrong = 0,
  });

  final TextEditingController controller;
  final FocusNode focusNode;
  final ValueChanged<String> onChanged;

  /// The line that is wrong, from 1, or 0
  final int wrong;

  @override
  State<HtmlField> createState() => _HtmlFieldState();
}

class _HtmlFieldState extends State<HtmlField> {
  static const _style = TextStyle(
    fontFamily: 'monospace',
    fontFamilyFallback: ['Menlo'], // iOS has none by that name
    fontSize: 13,
  );
  final _field = GlobalKey();
  late String _text = widget.controller.text;

  /// Kept, as each key pressed paints all of them again
  final _numbers = <(int, bool), TextPainter>{};
  TextStyle? _numberStyle;

  @override
  void initState() {
    super.initState();
    widget.controller.addListener(_written);
  }

  @override
  void didUpdateWidget(HtmlField old) {
    super.didUpdateWidget(old);
    if (old.controller == widget.controller) return;
    old.controller.removeListener(_written);
    widget.controller.addListener(_written);
    _text = widget.controller.text;
  }

  @override
  void dispose() {
    widget.controller.removeListener(_written);
    _forget();
    super.dispose();
  }

  // Not when only the cursor moved
  void _written() {
    if (widget.controller.text == _text) return;
    setState(() => _text = widget.controller.text);
  }

  void _forget() {
    for (final number in _numbers.values) {
      number.dispose();
    }
    _numbers.clear();
  }

  TextPainter _number(int line, bool bad) =>
      _numbers[(line, bad)] ??= TextPainter(
        textDirection: TextDirection.ltr,
        text: TextSpan(
          text: '$line',
          style: bad
              ? _numberStyle!.copyWith(
                  color: Theme.of(context).colorScheme.error,
                  fontWeight: FontWeight.bold,
                )
              : _numberStyle,
        ),
      )..layout();

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final scaler = MediaQuery.textScalerOf(context);
    final style = _style.copyWith(
      fontSize: scaler.scale(11),
      color: colors.onSurfaceVariant,
    );
    if (style != _numberStyle) {
      _forget();
      _numberStyle = style;
    }
    final lines = '\n'.allMatches(_text).length + 1;
    final gutter = scaler.scale(13) * 0.62 * '$lines'.length.clamp(2, 5) + 10;
    final bad = widget.wrong > 0 && widget.wrong <= lines;
    OutlineInputBorder border(Color color, [double width = 1]) =>
        OutlineInputBorder(
          borderSide: BorderSide(
            color: bad ? colors.error : color,
            width: width,
          ),
        );
    return CustomPaint(
      painter: _Lines(
        field: _field,
        text: _text,
        wrong: widget.wrong,
        right: gutter,
        style: style,
        error: colors.error,
        numberOf: _number,
      ),
      child: TextField(
        key: _field,
        controller: widget.controller,
        focusNode: widget.focusNode,
        minLines: 8,
        maxLines: null,
        keyboardType: TextInputType.multiline,
        // A phone would put “ for " and — for --
        smartQuotesType: SmartQuotesType.disabled,
        smartDashesType: SmartDashesType.disabled,
        autocorrect: false,
        enableSuggestions: false,
        style: _style,
        decoration: InputDecoration(
          labelText: 'HTML',
          alignLabelWithHint: true,
          floatingLabelBehavior: FloatingLabelBehavior.always,
          contentPadding: EdgeInsets.fromLTRB(gutter + 8, 16, 12, 16),
          enabledBorder: border(colors.outline),
          focusedBorder: border(colors.primary, 2),
        ),
        onChanged: widget.onChanged,
      ),
    );
  }
}

/// Where each line of [text] is as it is laid out in the field at [field].
class _Lines extends CustomPainter {
  _Lines({
    required this.field,
    required this.text,
    required this.wrong,
    required this.right,
    required this.style,
    required this.error,
    required this.numberOf,
  });

  final GlobalKey field;
  final String text;
  final int wrong;
  final double right;
  final TextStyle style;
  final Color error;
  final TextPainter Function(int line, bool bad) numberOf;

  @override
  void paint(Canvas canvas, Size size) {
    final box = field.currentContext?.findRenderObject();
    final written = box == null ? null : _editable(box);
    if (written == null) return;
    final down = written.localToGlobal(Offset.zero, ancestor: box).dy;
    Rect caret(int offset) => written
        .getLocalRectForCaret(TextPosition(offset: offset))
        .translate(0, down);
    var at = 0;
    for (final (n, line) in text.split('\n').indexed) {
      final first = caret(at), bad = n + 1 == wrong;
      if (bad) {
        canvas.drawRect(
          Rect.fromLTRB(
            1,
            first.top,
            size.width - 1,
            caret(at + line.length).bottom,
          ),
          Paint()..color = error.withValues(alpha: 0.14),
        );
      }
      final number = numberOf(n + 1, bad);
      number.paint(
        canvas,
        Offset(right - number.width, first.center.dy - number.height / 2),
      );
      at += line.length + 1;
    }
  }

  static RenderEditable? _editable(RenderObject from) {
    if (from is RenderEditable) return from;
    RenderEditable? found;
    from.visitChildren((child) => found ??= _editable(child));
    return found;
  }

  @override
  bool shouldRepaint(_Lines old) =>
      text != old.text ||
      wrong != old.wrong ||
      right != old.right ||
      style != old.style ||
      error != old.error;
}
