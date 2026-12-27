import 'package:esp32_photoframe_app/widgets/prompt_field.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  final oil = examplePrompts['Oil painting']!;
  final print = examplePrompts['Woodblock print']!;
  late List<String> told;

  Future<void> show(WidgetTester tester, {String initial = ''}) async {
    told = [];
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: PromptField(initial: initial, onChanged: told.add),
        ),
      ),
    );
  }

  String text(WidgetTester tester) =>
      tester.widget<TextField>(find.byType(TextField)).controller!.text;

  Future<void> take(WidgetTester tester, String name) async {
    final chip = find.widgetWithText(ActionChip, name);
    await tester.ensureVisible(chip);
    await tester.pumpAndSettle();
    // Its near end: with large text it can be wider than the screen
    await tester.tapAt(tester.getRect(chip).centerLeft + const Offset(20, 0));
    await tester.pumpAndSettle();
  }

  testWidgets('an example fills the prompt', (tester) async {
    await show(tester);
    await take(tester, 'Oil painting');
    expect(text(tester), oil);
    expect(told, [oil]);
    // Nothing was lost
    expect(find.byTooltip('Undo'), findsNothing);
  });

  testWidgets('every example can be reached', (tester) async {
    await show(tester);
    for (final MapEntry(:key, :value) in examplePrompts.entries) {
      await take(tester, key);
      expect(text(tester), value);
    }
  });

  testWidgets('own words come back after trying examples', (tester) async {
    await show(tester, initial: 'our dog on the moon');
    await take(tester, 'Oil painting');
    await take(tester, 'Woodblock print');
    expect(text(tester), print);
    await tester.tap(find.byTooltip('Undo'));
    await tester.pumpAndSettle();
    expect(text(tester), 'our dog on the moon');
    expect(told, [oil, print, 'our dog on the moon']);
    expect(find.byTooltip('Undo'), findsNothing);
  });

  testWidgets(
    'the way back is in sight after the last example, however little room '
    'there is',
    (tester) async {
      // What a dialog on a small phone has
      tester.view
        ..physicalSize = const Size(192, 900)
        ..devicePixelRatio = 1;
      tester.platformDispatcher.textScaleFactorTestValue = 3;
      addTearDown(tester.view.reset);
      addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
      await show(tester, initial: 'our dog');
      await take(tester, examplePrompts.keys.last);
      await tester.tap(find.byTooltip('Undo').hitTestable());
      await tester.pumpAndSettle();
      expect(text(tester), 'our dog');
    },
  );

  testWidgets('a changed example counts as own words', (tester) async {
    await show(tester);
    await take(tester, 'Oil painting');
    await tester.enterText(find.byType(TextField), '$oil, in winter');
    await take(tester, 'Woodblock print');
    await tester.tap(find.byTooltip('Undo'));
    await tester.pumpAndSettle();
    expect(text(tester), '$oil, in winter');
  });

  testWidgets('typing on ends the way back', (tester) async {
    await show(tester, initial: 'our dog');
    await take(tester, 'Oil painting');
    await tester.enterText(find.byType(TextField), 'our cat');
    await tester.pumpAndSettle();
    expect(find.byTooltip('Undo'), findsNothing);
    expect(told.last, 'our cat');
  });
}
