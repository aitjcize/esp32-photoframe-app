import 'package:esp32_photoframe_app/widgets/html_field.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  const html =
      '<p>\n<widget type="core/date" format="Monday, January 2" '
      'color="blue" scale="1.5"></widget>\n\n</p>';

  Future<TextEditingController> open(
    WidgetTester tester, {
    int wrong = 0,
  }) async {
    final text = TextEditingController(text: html);
    final focus = FocusNode();
    addTearDown(text.dispose);
    addTearDown(focus.dispose);
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SizedBox(
            width: 360,
            child: HtmlField(
              controller: text,
              focusNode: focus,
              wrong: wrong,
              onChanged: (_) {},
            ),
          ),
        ),
      ),
    );
    return text;
  }

  final painted = find
      .descendant(
        of: find.byType(HtmlField),
        matching: find.byType(CustomPaint),
      )
      .first;

  // Where the letter at an offset is, as painted
  Rect at(WidgetTester tester, int offset) {
    final written = tester.allRenderObjects.whereType<RenderEditable>().single;
    return written
        .getLocalRectForCaret(TextPosition(offset: offset))
        .shift(
          written.localToGlobal(
            Offset.zero,
            ancestor: tester.renderObject(painted),
          ),
        );
  }

  // What is painted behind the text: numbers by their top left corner, and bands
  (List<Offset>, List<Rect>) behind(WidgetTester tester) {
    final canvas = TestRecordingCanvas();
    final box = tester.renderObject<RenderCustomPaint>(painted);
    box.painter!.paint(canvas, box.size);
    List<T> all<T>(Symbol name) => [
      for (final call in canvas.invocations)
        if (call.invocation.memberName == name)
          call.invocation.positionalArguments.whereType<T>().single,
    ];
    return (all<Offset>(#drawParagraph), all<Rect>(#drawRect));
  }

  testWidgets('numbers the lines where they are, a long one once', (
    tester,
  ) async {
    final text = await open(tester);
    final starts = [0, 4, html.indexOf('\n\n') + 1, html.indexOf('\n\n') + 2];
    expect(at(tester, starts[2]).top - at(tester, 4).top, greaterThan(20));
    final (numbers, bands) = behind(tester);
    expect(bands, isEmpty);
    expect(numbers, hasLength(4));
    for (final (n, start) in starts.indexed) {
      final line = at(tester, start);
      expect(numbers[n].dy, inInclusiveRange(line.top - 1, line.bottom));
      expect(numbers[n].dx, inInclusiveRange(0, line.left));
    }
    text.text = '$html\n';
    await tester.pump();
    expect(behind(tester).$1, hasLength(5));
  });

  testWidgets('marks all of the line that is wrong', (tester) async {
    await open(tester, wrong: 2);
    final band = behind(tester).$2.single;
    expect(band.top, at(tester, 4).top);
    expect(band.bottom, at(tester, html.indexOf('\n\n')).bottom);
    expect(band.height, greaterThan(20), reason: 'it goes on below');
  });

  testWidgets('marks none when that line is gone', (tester) async {
    await open(tester, wrong: 9);
    expect(behind(tester).$2, isEmpty);
  });

  testWidgets('has a red border while written in too', (tester) async {
    await open(tester, wrong: 2);
    final context = tester.element(find.byType(HtmlField));
    final error = Theme.of(context).colorScheme.error;
    final look = tester.widget<TextField>(find.byType(TextField)).decoration!;
    expect(look.enabledBorder!.borderSide.color, error);
    expect(look.focusedBorder!.borderSide.color, error);
  });

  testWidgets('is not painted again when only the cursor moves', (
    tester,
  ) async {
    final text = await open(tester);
    CustomPainter painter() =>
        tester.renderObject<RenderCustomPaint>(painted).painter!;
    final before = painter();
    text.selection = const TextSelection.collapsed(offset: 3);
    await tester.pump();
    expect(identical(painter(), before), isTrue);
    text.text = 'x$html';
    await tester.pump();
    expect(painter().shouldRepaint(before), isTrue);
  });
}
